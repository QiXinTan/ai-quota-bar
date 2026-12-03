import Darwin
import Foundation

public actor CodexQuotaClient {
    private let codexURL: URL?
    private let timeout: Duration
    private let preferAccountAPI: Bool

    public init(executableURL: URL? = nil, timeout: Duration = .seconds(30), preferAccountAPI: Bool = false) throws {
        self.timeout = timeout
        self.preferAccountAPI = preferAccountAPI
        codexURL = executableURL ?? Self.findCodex()
        if codexURL == nil && !preferAccountAPI {
            throw QuotaError.codexNotFound
        }
    }

    public func fetch() async throws -> QuotaSnapshot {
        try Task.checkCancellation()
        let auth = Self.readAuth()
        let accountIdentifier = auth?.tokens?.accountIdentifier
        var accountAPIError: Error?

        if preferAccountAPI, let accountIdentifier,
           let token = auth?.tokens?.accessToken, !token.isEmpty {
            do {
                let timeoutSeconds = max(12, TimeInterval(timeout.components.seconds))
                let (data, status) = try await Self.fetchAccountUsageDirect(
                    accountIdentifier: accountIdentifier,
                    bearerToken: token,
                    timeoutSeconds: timeoutSeconds
                )
                guard status == 200 else { throw QuotaError.server("Codex 账户额度查询 HTTP \(status)") }
                guard Self.readAuth()?.tokens?.accountIdentifier == accountIdentifier else {
                    throw QuotaError.server("Codex 账号已切换")
                }
                return try QuotaSnapshot.decodeAccountUsage(from: data, accountIdentifier: accountIdentifier)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Keep the account-switch guard strict; fall back to app-server for transient network/auth issues.
                if let quotaError = error as? QuotaError,
                   case .server(let message) = quotaError, message == "Codex 账号已切换" {
                    throw error
                }
                accountAPIError = error
            }
        }

        guard let codexURL else {
            throw accountAPIError ?? QuotaError.codexNotFound
        }
        return try await fetchViaAppServer(codexURL: codexURL, accountIdentifier: accountIdentifier)
    }

    private func fetchViaAppServer(codexURL: URL, accountIdentifier: String?) async throws -> QuotaSnapshot {
        let storage = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/com.aiquotabar.app/codex-worker")
        try FileManager.default.createDirectory(
            at: storage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        // Separate the logs without rebuilding the existing session index.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let storagePath = String(decoding: try encoder.encode(storage.path), as: UTF8.self)
        let arguments = ["app-server", "-c", "log_dir=\(storagePath)", "-c", "features.plugins=false"]

        var environment = ProcessInfo.processInfo.environment
        let codexBinDirectory = codexURL.deletingLastPathComponent().path
        let existingPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if !existingPath.split(separator: ":").contains(Substring(codexBinDirectory)) {
            environment["PATH"] = "\(codexBinDirectory):\(existingPath)"
        }
        let requests: [[String: Any]] = [
            [
                "method": "initialize",
                "id": 1,
                "params": [
                    "clientInfo": [
                        "name": "codex_quota_bar",
                        "title": "Codex Quota Bar",
                        "version": "2.0.0",
                    ],
                ],
            ],
            ["method": "initialized", "params": [:]],
            ["method": "account/rateLimits/read", "id": 2],
        ]
        var input = Data()
        for request in requests {
            input.append(try JSONSerialization.data(withJSONObject: request))
            input.append(0x0A)
        }

        return try await QuotaSubprocess.read(
            executable: codexURL, arguments: arguments, directory: storage, environment: environment,
            input: input, timeout: timeout
        ) { data in
            guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  message["method"] == nil, (message["id"] as? NSNumber)?.intValue == 2 else { return nil }
            if let error = message["error"] as? [String: Any] {
                throw QuotaError.server(error["message"] as? String ?? "读取额度失败")
            }
            return try QuotaSnapshot.decode(from: data, accountIdentifier: accountIdentifier)
        }
    }

    /// Instant, zero-network fallback and baseline reader using `~/.codex/sessions/YYYY/MM/DD/*.jsonl`.
    /// Inspects only the newest session files' tails (up to 256 KB each).
    public static func readLocalSessionSnapshot(codexHome: URL? = nil, maxAge: TimeInterval = 7 * 24 * 60 * 60) -> QuotaSnapshot? {
        let home = codexHome ?? defaultCodexHome()
        let sessionsRoot = home.appendingPathComponent("sessions", isDirectory: true)
        let recentFiles = newestSessionFiles(in: sessionsRoot, limit: 5, maxAge: maxAge)
        guard !recentFiles.isEmpty else { return nil }
        let accountIdentifier = readAuth(codexHome: home)?.tokens?.accountIdentifier

        var best: QuotaSnapshot?
        for file in recentFiles {
            if let snapshot = parseLatestRateLimits(from: file, accountIdentifier: accountIdentifier) {
                if best == nil || snapshot.observedAt > best!.observedAt {
                    best = snapshot
                }
            }
        }
        return best
    }

    public static func currentAccountIdentifier(codexHome: URL? = nil) -> String? {
        readAuth(codexHome: codexHome)?.tokens?.accountIdentifier
    }

    private static func defaultCodexHome() -> URL {
        if let configured = ProcessInfo.processInfo.environment["CODEX_HOME"], !configured.isEmpty {
            return URL(fileURLWithPath: configured, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    private static func newestSessionFiles(in root: URL, limit: Int, maxAge: TimeInterval) -> [URL] {
        // Sessions are organized as YYYY/MM/DD/*.jsonl; walk the most recent day folders first.
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-maxAge).timeIntervalSince1970
        var candidates: [(url: URL, mtime: TimeInterval)] = []

        func sortedSubdirs(_ dir: URL) -> [URL] {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return [] }
            return items
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
        }

        // Fast path: check top 14 calendar-day buckets (reverse chronological).
        var inspectedDays = 0
        for yearDir in sortedSubdirs(root).prefix(2) {
            for monthDir in sortedSubdirs(yearDir) {
                for dayDir in sortedSubdirs(monthDir) {
                    inspectedDays += 1
                    collectRecentJSONL(in: dayDir, cutoff: cutoff, into: &candidates)
                    if inspectedDays >= 14 && candidates.count >= limit { break }
                }
                if inspectedDays >= 14 && candidates.count >= limit { break }
            }
            if inspectedDays >= 14 && candidates.count >= limit { break }
        }

        // Also check flat JSONL files directly under sessionsRoot if any exist (e.g. unit tests).
        collectRecentJSONL(in: root, cutoff: cutoff, into: &candidates)

        return candidates
            .sorted { $0.mtime > $1.mtime }
            .prefix(limit)
            .map(\.url)
    }

    private static func collectRecentJSONL(
        in directory: URL,
        cutoff: TimeInterval,
        into results: inout [(url: URL, mtime: TimeInterval)]
    ) {
        guard let dir = opendir(directory.path) else { return }
        defer { closedir(dir) }
        let basePath = directory.path
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { String(cString: $0) }
            }
            guard name.hasSuffix(".jsonl") else { continue }
            let fullPath = basePath + "/" + name
            var st = stat()
            guard stat(fullPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000
            if mtime >= cutoff {
                results.append((URL(fileURLWithPath: fullPath), mtime))
            }
        }
    }

    private static func parseLatestRateLimits(from fileURL: URL, accountIdentifier: String?) -> QuotaSnapshot? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        let tailBytes: UInt64 = 262_144
        let size = (try? handle.seekToEnd()) ?? 0
        guard size > 0 else { return nil }
        let offset = size > tailBytes ? size - tailBytes : 0
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }

        let needle = Data("\"rate_limits\"".utf8)
        guard data.range(of: needle) != nil else { return nil }

        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if offset > 0, !lines.isEmpty {
            lines.removeFirst()
        }
        for line in lines.reversed() {
            guard line.range(of: needle) != nil,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let payload = object["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let rateLimits = payload["rate_limits"] as? [String: Any] else { continue }
            let observedAt = (object["timestamp"] as? String).flatMap(QuotaFormatters.parseISO8601)
                ?? (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? Date()
            if let snapshot = try? QuotaSnapshot.decodeLocalRateLimits(
                rateLimits, observedAt: observedAt, accountIdentifier: accountIdentifier
            ) {
                return snapshot
            }
        }
        return nil
    }

    private static func findCodex() -> URL? {
        let fileManager = FileManager.default
        if let configuredPath = ProcessInfo.processInfo.environment["CODEX_CLI_PATH"] {
            return fileManager.isExecutableFile(atPath: configuredPath)
                ? URL(fileURLWithPath: configuredPath) : nil
        }
        let candidates = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "/usr/bin/codex",
        ]
        return candidates
            .first(where: fileManager.isExecutableFile(atPath:))
            .map(URL.init(fileURLWithPath:))
    }

    private static func fetchAccountUsageDirect(
        accountIdentifier: String,
        bearerToken: String,
        timeoutSeconds: TimeInterval
    ) async throws -> (Data, Int) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds + 5
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        request.setValue(accountIdentifier, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, data.count <= 524_288 else {
            throw QuotaError.invalidResponse
        }
        return (data, http.statusCode)
    }

    private static func readAuth(codexHome: URL? = nil) -> AuthFile? {
        let home = codexHome ?? defaultCodexHome()
        let authURL = home.appendingPathComponent("auth.json")
        guard let data = try? Data(contentsOf: authURL) else { return nil }
        return try? JSONDecoder().decode(AuthFile.self, from: data)
    }
}

private struct AuthFile: Decodable {
    let tokens: Tokens?

    struct Tokens: Decodable {
        let accountId: String?
        let accessToken: String?

        var accountIdentifier: String? {
            guard let identifier = accountId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !identifier.isEmpty else { return nil }
            return identifier
        }

        enum CodingKeys: String, CodingKey {
            case accountId = "account_id"
            case accessToken = "access_token"
        }
    }
}
