import Darwin
import Foundation

public struct APIEquivalentCostSnapshot: Equatable, Sendable {
    public let totalUSD: Double
    public let totalWithoutLongContextUSD: Double?
    public let billableTokens: Int64
    public let pricedTokens: Int64
    public let unpricedTokens: Int64
    public let pricingCoverage: Double
    public let pricingVersion: String?

    public var totalDisplayValue: String {
        Self.decimal(totalUSD, maximumFractionDigits: 6)
    }

    public var coverageDisplayValue: String {
        Self.decimal(pricingCoverage * 100, maximumFractionDigits: 1)
    }

    public var billableTokensDisplayValue: String {
        Self.integer(billableTokens)
    }

    public var pricedTokensDisplayValue: String {
        Self.integer(pricedTokens)
    }

    public var unpricedTokensDisplayValue: String {
        Self.integer(unpricedTokens)
    }

    public static func decode(from data: Data) throws -> APIEquivalentCostSnapshot {
        let response = try JSONDecoder().decode(UsageResponse.self, from: data)
        let cost = response.summary.cost
        guard cost.available, cost.usdAvailable != false else {
            throw CodexUsageError.costUnavailable
        }
        return APIEquivalentCostSnapshot(
            totalUSD: cost.total,
            totalWithoutLongContextUSD: cost.totalWithoutLongContext,
            billableTokens: cost.billableTokens,
            pricedTokens: cost.pricedTokens,
            unpricedTokens: cost.unpricedTokens,
            pricingCoverage: cost.pricingCoverage,
            pricingVersion: cost.pricingVersion
        )
    }

    private static func decimal(_ value: Double, maximumFractionDigits: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = maximumFractionDigits
        return formatter.string(from: NSNumber(value: value)) ?? "0"
    }

    private static func integer(_ value: Int64) -> String {
        QuotaFormatters.groupedInteger(value)
    }
}

public actor CodexUsageClient {
    private let registryURL: URL
    private let session: URLSession
    private var dashboardStartupTask: Task<Void, Error>?

    public init() {
        registryURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex-usage/services.json")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 12
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    public func fetchToday() async throws -> APIEquivalentCostSnapshot {
        let queryItems = [URLQueryItem(name: "preset", value: "today")]
        return try await fetchSnapshot(queryItems: queryItems)
    }

    public func fetchCurrentCycle(
        startingAt: Date,
        endingAt: Date = Date(),
        accountIdentifier: String
    ) async throws -> APIEquivalentCostSnapshot {
        let filters = [
            "preset": "meter",
            "bucket": "hour",
            "startTime": QuotaFormatters.formatISO8601(startingAt),
            "endTime": QuotaFormatters.formatISO8601(endingAt),
            "accountId": accountIdentifier,
        ]
        let queryItems = filters.map { URLQueryItem(name: $0.key, value: $0.value) }
        return try await fetchSnapshot(queryItems: queryItems)
    }

    private func fetchSnapshot(queryItems: [URLQueryItem]) async throws -> APIEquivalentCostSnapshot {
        do {
            return try await fetchFromRunningService(queryItems: queryItems)
        } catch CodexUsageError.costUnavailable {
            throw CodexUsageError.costUnavailable
        } catch {
            try Task.checkCancellation()
            // Recover the same local service, not a second index writer whose
            // subprocess/pipe can remain stuck after a network or sleep error.
            try await ensureDashboardService()
            return try await fetchFromRunningService(queryItems: queryItems)
        }
    }

    public func dashboardURL() async throws -> URL {
        let probe = await probeDashboardService()
        if let url = probe.healthyURL { return url }
        do {
            try await ensureDashboardService(forceRestart: probe.hungPID != nil)
        } catch {
            // If a deadlocked codex-usage node server ignored SIGTERM during restart, force-kill that verified PID and relaunch.
            if let hungPID = probe.hungPID, hungPID > 1 {
                kill(hungPID, SIGKILL)
                try? await Task.sleep(for: .milliseconds(300))
                try await ensureDashboardService(forceRestart: false)
            } else {
                throw error
            }
        }
        let after = await probeDashboardService()
        guard let url = after.healthyURL else {
            throw CodexUsageError.serviceUnavailable
        }
        return url
    }

    private func probeDashboardService() async -> (healthyURL: URL?, hungPID: pid_t?) {
        var candidates = (try? runningServiceURLs()) ?? []
        if let defaultURL = URL(string: "http://127.0.0.1:3765"), !candidates.contains(defaultURL) {
            candidates.append(defaultURL)
        }
        var hungPID: pid_t?
        for serviceURL in candidates {
            do {
                let statusURL = serviceURL.appendingPathComponent("api/health")
                var request = URLRequest(url: statusURL)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.timeoutInterval = 3
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let health = try? JSONDecoder().decode(ServiceHealth.self, from: data),
                      health.service == "codex-usage" else {
                    continue
                }
                // Verify static HTML serving (libuv FS threadpool) actually responds, not only /api/health.
                var pageRequest = URLRequest(url: serviceURL.appendingPathComponent(""))
                pageRequest.cachePolicy = .reloadIgnoringLocalCacheData
                pageRequest.timeoutInterval = 3
                do {
                    let (pageData, pageResponse) = try await session.data(for: pageRequest)
                    guard let pageHTTP = pageResponse as? HTTPURLResponse,
                          pageHTTP.statusCode == 200, !pageData.isEmpty else {
                        hungPID = health.pid
                        continue
                    }
                } catch {
                    hungPID = health.pid
                    continue
                }
                var components = URLComponents(url: serviceURL, resolvingAgainstBaseURL: false)
                components?.path = "/"
                components?.queryItems = [URLQueryItem(name: "view", value: "app")]
                if let url = components?.url {
                    return (url, nil)
                }
            } catch {
                continue
            }
        }
        return (nil, hungPID)
    }

    private func ensureDashboardService(forceRestart: Bool = false) async throws {
        if let dashboardStartupTask {
            return try await dashboardStartupTask.value
        }
        let task = Task { try await Self.startDashboardService(forceRestart: forceRestart) }
        dashboardStartupTask = task
        defer { dashboardStartupTask = nil }
        try await task.value
    }

    private static func startDashboardService(forceRestart: Bool = false) async throws {
        let projectURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("codex-usage", isDirectory: true)
        let cliURL = projectURL.appendingPathComponent("src/cli.js")
        let nodeCandidates = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
        guard FileManager.default.fileExists(atPath: cliURL.path),
              let nodePath = nodeCandidates.first(where: FileManager.default.isExecutableFile(atPath:))
        else { throw CodexUsageError.serviceUnavailable }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: nodePath)
        if forceRestart {
            process.arguments = [
                cliURL.path, "restart", "--host", "127.0.0.1", "--port", "3765", "--memory-mb", "512",
            ]
        } else {
            process.arguments = [
                cliURL.path, "dashboard", "--no-open", "--host", "127.0.0.1", "--port", "3765", "--memory-mb", "512",
            ]
        }
        process.currentDirectoryURL = projectURL
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else { throw CodexUsageError.serviceUnavailable }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(15))
                    if process.isRunning { process.terminate() }
                    throw CodexUsageError.serviceUnavailable
                }
                do {
                    _ = try await group.next()
                    group.cancelAll()
                } catch {
                    if process.isRunning { process.terminate() }
                    group.cancelAll()
                    throw error
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private func fetchFromRunningService(queryItems: [URLQueryItem]) async throws -> APIEquivalentCostSnapshot {
        let serviceURLs = try runningServiceURLs()

        guard !serviceURLs.isEmpty else {
            throw CodexUsageError.serviceUnavailable
        }

        var receivedUnpricedSnapshot = false
        for serviceURL in serviceURLs {
            do {
                var components = URLComponents(
                    url: serviceURL.appendingPathComponent("api/usage"),
                    resolvingAgainstBaseURL: false
                )
                components?.queryItems = queryItems + [URLQueryItem(name: "costOnly", value: "1")]
                guard let url = components?.url else {
                    throw CodexUsageError.invalidResponse
                }

                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.timeoutInterval = 10
                let (responseData, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw CodexUsageError.serviceUnavailable
                }
                return try APIEquivalentCostSnapshot.decode(from: responseData)
            } catch CodexUsageError.costUnavailable {
                receivedUnpricedSnapshot = true
            } catch {
                try Task.checkCancellation()
                continue
            }
        }

        if receivedUnpricedSnapshot { throw CodexUsageError.costUnavailable }
        throw CodexUsageError.serviceUnavailable
    }

    private func runningServiceURLs() throws -> [URL] {
        let registryData = try Data(contentsOf: registryURL)
        let registry = try JSONDecoder().decode(ServiceRegistry.self, from: registryData)
        return registry.services.reversed().compactMap { service -> URL? in
            guard
                let url = URL(string: service.url),
                url.scheme == "http",
                url.host == "127.0.0.1" || url.host == "localhost"
            else {
                return nil
            }
            return url
        }
    }

}

private struct ServiceHealth: Decodable {
    let service: String
    let pid: pid_t?
}

private struct ServiceRegistry: Decodable {
    let services: [Service]

    struct Service: Decodable {
        let url: String
    }
}

private struct UsageResponse: Decodable {
    let summary: Summary

    struct Summary: Decodable {
        let cost: Cost
    }

    struct Cost: Decodable {
        let available: Bool
        let total: Double
        let usdAvailable: Bool?
        let totalWithoutLongContext: Double?
        let billableTokens: Int64
        let pricedTokens: Int64
        let unpricedTokens: Int64
        let pricingCoverage: Double
        let pricingVersion: String?
    }
}

public enum CodexUsageError: LocalizedError {
    case serviceUnavailable
    case invalidResponse
    case costUnavailable

    public var errorDescription: String? {
        switch self {
        case .serviceUnavailable:
            return "Codex Usage 本地服务不可用"
        case .invalidResponse:
            return "Codex Usage 返回了无法识别的数据"
        case .costUnavailable:
            return "最近24小时 API 等价费用不可用"
        }
    }
}
