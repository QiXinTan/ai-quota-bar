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
        let identity = auth?.tokens?.accountIdentity()
        let accountIdentifier = identity?.id ?? auth?.tokens?.accountIdentifier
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
                let latestAccountID = Self.readAuth()?.tokens?.accountIdentity()?.id
                guard latestAccountID == accountIdentifier else {
                    throw QuotaError.server("Codex 账号已切换")
                }
                return try QuotaSnapshot
                    .decodeAccountUsage(from: data, accountIdentifier: accountIdentifier)
                    .withAccountIdentity(identity)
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
        let snapshot = try await fetchViaAppServer(codexURL: codexURL, accountIdentifier: accountIdentifier)
        if let accountIdentifier,
           let latestAccountID = Self.readAuth()?.tokens?.accountIdentity()?.id,
           latestAccountID != accountIdentifier {
            throw QuotaError.server("Codex 账号已切换")
        }
        return snapshot.withAccountIdentity(identity)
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
    /// Inspects recent session files' headers (`session_meta.creator_account_id`) and tails (up to 256 KB each)
    /// so a switched Codex account never inherits the previous account's local quota reading.
    public static func readLocalSessionSnapshot(
        codexHome: URL? = nil,
        maxAge: TimeInterval = 7 * 24 * 60 * 60,
        expectedAccountID: String? = nil
    ) -> QuotaSnapshot? {
        let home = codexHome ?? defaultCodexHome()
        let sessionsRoot = home.appendingPathComponent("sessions", isDirectory: true)
        let authIdentity = readAuth(codexHome: home)?.tokens?.accountIdentity()
        let targetAccountID = expectedAccountID ?? authIdentity?.id
        let recentFiles = newestSessionFiles(in: sessionsRoot, limit: 18, maxAge: maxAge)
        guard !recentFiles.isEmpty else { return nil }

        var best: QuotaSnapshot?
        for file in recentFiles {
            let fileAccountID = readSessionCreatorAccountID(from: file)
            if let targetAccountID {
                if let fileAccountID {
                    if fileAccountID != targetAccountID { continue }
                } else if targetAccountID != authIdentity?.id {
                    // Never leak unattributed sessions (e.g. codex_exec without creator_account_id) into a non-active account.
                    continue
                }
            }
            let effectiveAccountID = fileAccountID ?? targetAccountID
            if let snapshot = parseLatestRateLimits(from: file, accountIdentifier: effectiveAccountID) {
                let decorated = (effectiveAccountID == authIdentity?.id)
                    ? snapshot.withAccountIdentity(authIdentity)
                    : snapshot
                if best == nil || decorated.observedAt > best!.observedAt {
                    best = decorated
                }
            }
        }
        return best
    }

    /// Reads the freshest local session rate-limit snapshot grouped by each session's `creator_account_id`.
    /// Never mixes quota snapshots across different Codex accounts.
    public static func readLatestLocalSnapshotsByAccount(
        codexHome: URL? = nil,
        maxAge: TimeInterval = 30 * 24 * 60 * 60,
        targetAccountIDs: Set<String> = []
    ) -> [String: QuotaSnapshot] {
        let home = codexHome ?? defaultCodexHome()
        let sessionsRoot = home.appendingPathComponent("sessions", isDirectory: true)
        let authIdentity = readAuth(codexHome: home)?.tokens?.accountIdentity()
        let maxDays = max(14, Int(ceil(maxAge / 86_400.0)))
        let recentFiles = newestSessionFiles(in: sessionsRoot, limit: 240, maxAge: maxAge, maxDays: maxDays)
        var byAccount: [String: QuotaSnapshot] = [:]
        var checkedFiles = 0
        for file in recentFiles {
            checkedFiles += 1
            guard let accountID = readSessionCreatorAccountID(from: file) ?? authIdentity?.id,
                  !accountID.isEmpty else { continue }
            // Files are newest-first; once we already have a valid snapshot for an account, skip older tails.
            if byAccount[accountID] != nil {
                if checkedFiles >= 36 && (targetAccountIDs.isEmpty || targetAccountIDs.isSubset(of: Set(byAccount.keys))) {
                    break
                }
                continue
            }
            guard let raw = parseLatestRateLimits(from: file, accountIdentifier: accountID) else { continue }
            let decorated = (accountID == authIdentity?.id) ? raw.withAccountIdentity(authIdentity) : raw
            byAccount[accountID] = decorated
            if checkedFiles >= 36 && !targetAccountIDs.isEmpty && targetAccountIDs.isSubset(of: Set(byAccount.keys)) {
                break
            }
        }
        return byAccount
    }

    public static func currentAccountIdentifier(codexHome: URL? = nil) -> String? {
        readAuth(codexHome: codexHome)?.tokens?.accountIdentifier
    }

    /// Reads non-secret Codex account identity (`account_id`, JWT `email`, `name`, `planType`) from `~/.codex/auth.json`.
    public static func currentAccountIdentity(codexHome: URL? = nil) -> AccountIdentity? {
        readAuth(codexHome: codexHome)?.tokens?.accountIdentity()
    }

    /// Reads `payload.creator_account_id` from the first line (`session_meta`) of a Codex session JSONL file.
    /// Real Codex Desktop `session_meta` lines are often 25–30 KB (due to `base_instructions`), while
    /// `creator_account_id` appears in the first few hundred bytes — scan the head directly first.
    public static func readSessionCreatorAccountID(from fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4096), !head.isEmpty else { return nil }
        let firstLineData: Data
        if let nl = head.firstIndex(of: 0x0A) {
            firstLineData = head[..<nl]
        } else {
            firstLineData = head
        }
        guard let headText = String(data: firstLineData, encoding: .utf8),
              headText.contains("\"session_meta\"") else {
            return nil
        }
        if let matchRange = headText.range(
            of: #""creator_account_id"\s*:\s*"([^"]+)""#,
            options: .regularExpression
        ) {
            let matched = String(headText[matchRange])
            if let colon = matched.firstIndex(of: ":") {
                let valuePart = matched[matched.index(after: colon)...]
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
                if !valuePart.isEmpty { return valuePart }
            }
        }
        // Fallback if creator_account_id sits beyond byte 4096.
        if firstLineData.count == 4096 {
            try? handle.seek(toOffset: 0)
            if let fullHead = try? handle.read(upToCount: 65_536) {
                let lineData = fullHead.firstIndex(of: 0x0A).map { fullHead[..<$0] } ?? fullHead
                if let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                   obj["type"] as? String == "session_meta",
                   let payload = obj["payload"] as? [String: Any],
                   let raw = (payload["creator_account_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !raw.isEmpty {
                    return raw
                }
            }
        }
        return nil
    }

    private static func defaultCodexHome() -> URL {
        if let configured = ProcessInfo.processInfo.environment["CODEX_HOME"], !configured.isEmpty {
            return URL(fileURLWithPath: configured, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    private static func newestSessionFiles(in root: URL, limit: Int, maxAge: TimeInterval, maxDays: Int = 14) -> [URL] {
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

        // Fast path: check top calendar-day buckets (reverse chronological).
        var inspectedDays = 0
        for yearDir in sortedSubdirs(root).prefix(2) {
            for monthDir in sortedSubdirs(yearDir) {
                for dayDir in sortedSubdirs(monthDir) {
                    inspectedDays += 1
                    collectRecentJSONL(in: dayDir, cutoff: cutoff, into: &candidates)
                    if inspectedDays >= maxDays && candidates.count >= limit { break }
                }
                if inspectedDays >= maxDays && candidates.count >= limit { break }
            }
            if inspectedDays >= maxDays && candidates.count >= limit { break }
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
        let idToken: String?

        var accountIdentifier: String? {
            guard let identifier = accountId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !identifier.isEmpty else { return nil }
            return identifier
        }

        func accountIdentity(observedAt: Date = Date()) -> AccountIdentity? {
            let idClaims = Self.decodeJWTPayload(idToken)
            let accessClaims = Self.decodeJWTPayload(accessToken)
            let idAuth = idClaims?["https://api.openai.com/auth"] as? [String: Any]
            let accessAuth = accessClaims?["https://api.openai.com/auth"] as? [String: Any]
            let idProfile = idClaims?["https://api.openai.com/profile"] as? [String: Any]
            let accessProfile = accessClaims?["https://api.openai.com/profile"] as? [String: Any]

            let resolvedID = accountIdentifier
                ?? (accessAuth?["chatgpt_account_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? (idAuth?["chatgpt_account_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = resolvedID, !id.isEmpty else { return nil }

            let email = (idClaims?["email"] as? String)
                ?? (idProfile?["email"] as? String)
                ?? (accessClaims?["email"] as? String)
                ?? (accessProfile?["email"] as? String)
            let name = (idClaims?["name"] as? String)
                ?? (idProfile?["name"] as? String)
                ?? (accessClaims?["name"] as? String)
                ?? (accessProfile?["name"] as? String)
            let plan = (accessAuth?["chatgpt_plan_type"] as? String)
                ?? (idAuth?["chatgpt_plan_type"] as? String)
            return AccountIdentity(
                id: id,
                email: email,
                displayName: name,
                planType: plan,
                observedAt: observedAt
            )
        }

        private static func decodeJWTPayload(_ jwt: String?) -> [String: Any]? {
            guard let jwt, !jwt.isEmpty else { return nil }
            let parts = jwt.split(separator: ".")
            guard parts.count >= 2 else { return nil }
            var b64 = String(parts[1])
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            let rem = b64.count % 4
            if rem > 0 { b64.append(String(repeating: "=", count: 4 - rem)) }
            guard let data = Data(base64Encoded: b64) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }

        enum CodingKeys: String, CodingKey {
            case accountId = "account_id"
            case accessToken = "access_token"
            case idToken = "id_token"
        }
    }
}
