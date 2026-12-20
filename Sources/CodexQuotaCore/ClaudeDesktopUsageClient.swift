import Foundation

public actor ClaudeDesktopUsageClient {
    private var authorizedSession: ClaudeSessionCredentials?

    public init() {}

    public static func currentAccountIdentity(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AccountIdentity? {
        ClaudeSessionReader.currentAccountIdentity(home: home)
    }

    public static func accountIdentity(
        forOrganization organization: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AccountIdentity {
        ClaudeSessionReader.accountIdentity(forOrganization: organization, home: home)
    }

    public static func resolveDesktopOrganizationUUID(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        ClaudeSessionReader.resolveDesktopOrganizationUUID(home: home)
    }

    public func fetch(
        preferCache: Bool = true,
        notOlderThan: Date? = nil,
        allowKeychainInteraction: Bool = false,
        cacheFreshness: TimeInterval = 5 * 60
    ) async throws -> ClaudeDesktopUsageSnapshot {
        if preferCache && !allowKeychainInteraction {
            let cached = await Task.detached(priority: .utility) {
                try? ClaudeSessionReader.readCachedUsage(
                    notOlderThan: notOlderThan,
                    freshness: cacheFreshness,
                    allowInactiveDesktop: true
                )
            }.value
            try Task.checkCancellation()
            if let cached { return cached }
        }
        let previous = authorizedSession
        let credentials = try await Task.detached(priority: .utility) {
            if let previous, !allowKeychainInteraction, (try? ClaudeSessionReader.confirmCurrent(previous)) != nil {
                return previous
            }
            return try ClaudeSessionReader.read(allowKeychainInteraction: allowKeychainInteraction)
        }.value
        try Task.checkCancellation()
        authorizedSession = credentials
        let endpoint = Self.usageEndpoint(for: credentials.organization)
        let resolvedIdentity = ClaudeSessionReader.accountIdentity(forOrganization: credentials.organization)
        if preferCache && !allowKeychainInteraction {
            let cached = await Task.detached(priority: .utility) {
                ClaudeDesktopUsageCache().read(
                    endpoint: endpoint,
                    accountSince: credentials.changedAt,
                    notOlderThan: notOlderThan,
                    freshness: cacheFreshness
                )
            }.value
            if let cached {
                try await Self.confirmSession(credentials)
                return cached.withAccountIdentity(resolvedIdentity)
            }
        }

        let request = UsageRequest(organization: credentials.organization, sessionKey: credentials.sessionKey)
        let url = URL(string: endpoint + "?via=plan")!
        let result: (Data, Int)
        do {
            let proxy = try? await Task.detached(priority: .utility) {
                try ClaudeSessionReader.desktopProxy(for: credentials.desktopPID)
            }.value
            result = try await Self.fetchUsingDesktopRoute(url, headers: request.headers, proxy: proxy)
        } catch {
            try Task.checkCancellation()
            if let error = error as? ClaudeDesktopUsageError { throw error }
            throw ClaudeDesktopUsageError.requestFailed
        }

        let (data, status) = result
        if status == 401 || status == 403 { authorizedSession = nil }
        guard status == 200 else { throw ClaudeDesktopUsageError.httpStatus(status) }
        let snapshot: ClaudeDesktopUsageSnapshot
        do {
            snapshot = try ClaudeDesktopUsageSnapshot.decode(from: data)
        } catch {
            throw ClaudeDesktopUsageError.invalidResponse
        }
        try await Self.confirmSession(credentials)
        return snapshot.withAccountIdentity(resolvedIdentity)
    }

    private static func confirmSession(_ credentials: ClaudeSessionCredentials) async throws {
        try Task.checkCancellation()
        try await Task.detached(priority: .utility) {
            try ClaudeSessionReader.confirmCurrent(credentials)
        }.value
        try Task.checkCancellation()
    }

    static func usageEndpoint(for organization: String) -> String {
        "https://claude.ai/api/organizations/\(organization)/usage"
    }

    private struct UsageRequest: Codable {
        let organization: String
        let sessionKey: String

        var headers: [String: String] {
            [
                "Cookie": "sessionKey=\(sessionKey); lastActiveOrg=\(organization)",
                "Accept": "application/json",
                "Cache-Control": "no-cache, no-store",
            ]
        }
    }

    private static func fetchUsingDesktopRoute(
        _ url: URL, headers: [String: String], proxy: (host: String, port: Int)?
    ) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        if let (host, port) = proxy {
            configuration.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": host, "HTTPPort": port,
                "HTTPSEnable": 1, "HTTPSProxy": host, "HTTPSPort": port,
            ]
        }
        let session = URLSession(configuration: configuration, delegate: ClaudeUsageRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, data.count <= 524_288 else {
            throw ClaudeDesktopUsageError.requestFailed
        }
        return (data, http.statusCode)
    }
}

private final class ClaudeUsageRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public enum ClaudeDesktopUsageError: LocalizedError {
    case sessionUnavailable
    case sessionChanged
    case keychainAccess
    case unsupportedEncryption
    case proxyUnavailable
    case requestFailed
    case httpStatus(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .sessionUnavailable: "Claude 当前登录会话不可用，请先在桌面版登录"
        case .sessionChanged: "Claude 登录会话已变更，请刷新"
        case .keychainAccess: "请从菜单选择「授权并刷新 Claude」"
        case .unsupportedEncryption: "Claude 登录会话加密格式无法读取"
        case .proxyUnavailable: "无法确认 Claude 当前代理"
        case .requestFailed: "Claude 额度请求失败"
        case .httpStatus(let status): "Claude 额度接口返回 HTTP \(status)"
        case .invalidResponse: "Claude 额度响应无法识别"
        }
    }
}
