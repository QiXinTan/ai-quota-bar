import Foundation

public struct AntigravityQuotaGroup: Codable, Equatable, Sendable {
    public let name: String
    public let buckets: [Bucket]

    public init(name: String, buckets: [Bucket]) {
        self.name = name
        self.buckets = buckets
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case buckets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        buckets = try container.decodeIfPresent([Bucket].self, forKey: .buckets) ?? []
    }

    public struct Bucket: Codable, Equatable, Sendable {
        public let name: String
        public let window: String
        public let remainingFraction: Double?
        public let resetTime: String?
        public let isDisabled: Bool?

        public init(
            name: String,
            window: String,
            remainingFraction: Double?,
            resetTime: String?,
            isDisabled: Bool? = nil
        ) {
            self.name = name
            self.window = window
            self.remainingFraction = remainingFraction
            self.resetTime = resetTime
            self.isDisabled = isDisabled
        }

        private enum CodingKeys: String, CodingKey {
            case name
            case window
            case remainingFraction
            case resetTime
            case isDisabled
            case disabled
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            window = try container.decode(String.self, forKey: .window)
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? window
            remainingFraction = try container.decodeIfPresent(Double.self, forKey: .remainingFraction)
            resetTime = try container.decodeIfPresent(String.self, forKey: .resetTime)
            let explicitIsDisabled = try container.decodeIfPresent(Bool.self, forKey: .isDisabled)
            let rawDisabled = try container.decodeIfPresent(Bool.self, forKey: .disabled)
            let disabledFlag = explicitIsDisabled ?? rawDisabled
            isDisabled = (disabledFlag == true) ? true : nil
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .name)
            try container.encode(window, forKey: .window)
            try container.encodeIfPresent(remainingFraction, forKey: .remainingFraction)
            try container.encodeIfPresent(resetTime, forKey: .resetTime)
            try container.encodeIfPresent(isDisabled, forKey: .isDisabled)
        }

        public var isActive: Bool {
            isDisabled != true
        }

        public var remainingPercent: Double? {
            guard let remainingFraction, (0...1).contains(remainingFraction) else { return nil }
            return remainingFraction * 100
        }

        public var resetsAt: Date? {
            guard let parsed = resetTime.flatMap(QuotaFormatters.parseISO8601),
                  parsed.timeIntervalSince1970 > 86_400 else { return nil }
            return parsed
        }
    }

    public var activeBuckets: [Bucket] {
        buckets.filter(\.isActive)
    }

    /// True when this quota group belongs to AGY's own native models (e.g. "Gemini Models"),
    /// excluding third-party routed model groups such as "Claude and GPT models" / Opus / Sonnet / GPT.
    public var isNativeAGYModelGroup: Bool {
        let lower = name.lowercased()
        if lower.contains("gemini") || lower.contains("antigravity") || lower.contains("agy") {
            return true
        }
        let thirdPartyKeywords = ["claude", "opus", "sonnet", "haiku", "fable", "anthropic", "gpt", "openai", "codex"]
        return !thirdPartyKeywords.contains { lower.contains($0) }
    }

    public static func nativeGroupsOnly(_ groups: [AntigravityQuotaGroup]) -> [AntigravityQuotaGroup] {
        groups.filter { !$0.buckets.isEmpty && $0.isNativeAGYModelGroup }
    }

    public static func routedGroupsOnly(_ groups: [AntigravityQuotaGroup]) -> [AntigravityQuotaGroup] {
        groups.filter { !$0.buckets.isEmpty && !$0.isNativeAGYModelGroup }
    }

    public static func orderedGroups(_ groups: [AntigravityQuotaGroup]) -> [AntigravityQuotaGroup] {
        nativeGroupsOnly(groups) + routedGroupsOnly(groups)
    }
}

public struct AntigravityQuotaResult: Codable, Equatable, Sendable {
    public let groups: [AntigravityQuotaGroup]
    public let account: AccountIdentity?
    public let isDesktop: Bool

    public init(groups: [AntigravityQuotaGroup], account: AccountIdentity?, isDesktop: Bool) {
        self.groups = groups
        self.account = account
        self.isDesktop = isDesktop
    }
}

public struct AntigravityQuotaClient: Sendable {
    private struct Response<Payload: Decodable>: Decodable {
        let status: String
        let numTurns: Int
        let command: Command?

        struct Command: Decodable {
            let name: String
            let data: Payload
        }
    }

    private struct Quotas: Decodable {
        let groups: [AntigravityQuotaGroup]
    }

    private let executable: URL
    private let homeDirectory: URL

    public init(executableURL: URL? = nil, homeDirectory: URL? = nil) {
        let home = homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        self.homeDirectory = home
        executable = executableURL
            ?? home.appendingPathComponent(".local/bin/agy")
    }

    public var isAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: executable.path)
    }

    private var desktopPaths: [String] {
        ["/Applications/Antigravity.app/Contents/Resources/bin/language_server",
         homeDirectory
            .appendingPathComponent("Applications/Antigravity.app/Contents/Resources/bin/language_server").path]
    }

    public var isDesktopAvailable: Bool {
        desktopPaths.contains(where: FileManager.default.isExecutableFile(atPath:))
    }

    public func fetch() async throws -> [AntigravityQuotaGroup] {
        let payload: Quotas = try await fetchCommand("usage")
        return AntigravityQuotaGroup.orderedGroups(payload.groups)
    }

    public func fetchWithIdentity() async throws -> AntigravityQuotaResult {
        let (payload, invocationAccount): (Quotas, AccountIdentity?) = try await fetchCommandWithIdentity("usage")
        let groups = AntigravityQuotaGroup.orderedGroups(payload.groups)
        // Prefer the exact OAuth account authenticated during this invocation's log;
        // fall back to historical cli.log only if the CLI did not emit auth lines (e.g. legacy builds or fixtures).
        let account = invocationAccount ?? Self.readLatestCLIAccount(home: homeDirectory)
        return AntigravityQuotaResult(groups: groups, account: account, isDesktop: false)
    }

    /// Reuse a live Antigravity endpoint, as Codenotch does. Discovery never starts Antigravity.
    public func fetchRunningQuota(desktop: Bool) async throws -> [AntigravityQuotaGroup] {
        try await fetchRunningQuotaWithIdentity(desktop: desktop).groups
    }

    /// Fetches live quota AND non-secret account identity (`email`, `name`, `planName`) from a running
    /// Antigravity Desktop `language_server` or running `agy` CLI process over localhost RPC.
    public func fetchRunningQuotaWithIdentity(desktop: Bool) async throws -> AntigravityQuotaResult {
        let home = homeDirectory
        let paths = desktop
            ? desktopPaths
            : [executable.resolvingSymlinksInPath().path,
               home.appendingPathComponent(".local/libexec/agy-static/agy").path,
               home.appendingPathComponent(".gemini/antigravity-cli/bin/agy").path]
        let table = try await Self.commandOutput("/bin/ps", ["-ax", "-o", "pid=,comm="])
        let pids: [Int] = table.split(whereSeparator: \.isNewline).compactMap { row in
            let fields = row.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard fields.count == 2, paths.contains(String(fields[1])) else { return nil }
            return Int(fields[0])
        }.sorted(by: >)
        guard !pids.isEmpty else { throw QuotaError.server("没有可用的运行中 AGY") }

        let surface = desktop ? "desktop" : "cli"
        let quotaRPC = "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
        let userRPC = "/exa.language_server_pb.LanguageServerService/GetUserStatus"
        var lastError: Error?

        for pid in pids.prefix(4) {
            try Task.checkCancellation()
            var headers = ["Content-Type": "application/json", "Connect-Protocol-Version": "1"]
            var preferredHTTPSPort: UInt16?
            var preferredHTTPPort: UInt16?

            if desktop {
                guard let command = try? await Self.commandOutput("/bin/ps", ["-ww", "-p", String(pid), "-o", "command="]) else {
                    continue
                }
                let words = command.split(whereSeparator: \.isWhitespace)
                guard let index = words.firstIndex(of: "--csrf_token"), words.indices.contains(index + 1),
                      words[index + 1].range(of: #"^[A-Za-z0-9_-]{16,256}$"#, options: .regularExpression) != nil
                else {
                    lastError = QuotaError.server("新版 Antigravity 桌面版不支持本地端口直连，请使用「自动」或「CLI 命令」模式")
                    continue
                }
                headers["X-Codeium-Csrf-Token"] = String(words[index + 1])
                if let pIdx = words.firstIndex(of: "--https_server_port"), words.indices.contains(pIdx + 1) {
                    preferredHTTPSPort = UInt16(words[pIdx + 1])
                }
                if let pIdx = words.firstIndex(of: "--http_server_port"), words.indices.contains(pIdx + 1) {
                    preferredHTTPPort = UInt16(words[pIdx + 1])
                }
            }

            var ports: [UInt16] = []
            if let p = preferredHTTPSPort, !ports.contains(p) { ports.append(p) }
            if let p = preferredHTTPPort, !ports.contains(p) { ports.append(p) }
            if let listeners = try? await Self.commandOutput(
                "/usr/sbin/lsof", ["-nP", "-a", "-p", String(pid), "-iTCP", "-sTCP:LISTEN", "-Fn"]
            ) {
                for line in listeners.split(whereSeparator: \.isNewline) {
                    guard line.hasPrefix("n127.0.0.1:") || line.hasPrefix("n*:"),
                          let tail = line.split(separator: ":").last, let port = UInt16(tail),
                          !ports.contains(port) else { continue }
                    ports.append(port)
                }
            }
            let candidatePorts = Array(ports.prefix(6))
            guard !candidatePorts.isEmpty else { continue }

            var fetchedGroups: [AntigravityQuotaGroup]?
            var workingScheme: String?
            var workingPort: UInt16?
            for port in candidatePorts {
                let schemes = (port == preferredHTTPPort && port != preferredHTTPSPort) ? ["http", "https"] : ["https", "http"]
                for scheme in schemes {
                    try Task.checkCancellation()
                    if let (data, status) = try? await QuotaHTTP.request(
                        "\(scheme)://127.0.0.1:\(port)\(quotaRPC)", port: port, proxy: false, headers: headers, timeout: 2
                    ) {
                        if status == 401 || status == 403 {
                            throw QuotaError.server("本地 Antigravity 接口拒绝读取")
                        }
                        if status == 200 {
                            let groups = Self.decodeRunningQuota(data)
                            if !groups.isEmpty {
                                fetchedGroups = groups
                                workingScheme = scheme
                                workingPort = port
                                break
                            }
                        }
                    }
                }
                if fetchedGroups != nil { break }
            }
            guard let groups = fetchedGroups else {
                lastError = QuotaError.server("运行中的 Antigravity 未返回额度")
                continue
            }

            // Best-effort instant identity lookup on the same local RPC server (never fails quota fetch).
            var account: AccountIdentity?
            var orderedTargets: [(String, UInt16)] = []
            if let workingScheme, let workingPort {
                orderedTargets.append((workingScheme, workingPort))
            }
            for port in candidatePorts {
                for scheme in ["https", "http"] {
                    if !orderedTargets.contains(where: { $0.0 == scheme && $0.1 == port }) {
                        orderedTargets.append((scheme, port))
                    }
                }
            }
            for (scheme, port) in orderedTargets {
                try Task.checkCancellation()
                if let (data, status) = try? await QuotaHTTP.request(
                    "\(scheme)://127.0.0.1:\(port)\(userRPC)", port: port, proxy: false, headers: headers, timeout: 2
                ), status == 200,
                   let parsed = Self.decodeUserStatus(data, surface: surface) {
                    account = parsed
                    break
                }
            }
            if account == nil {
                account = desktop
                    ? Self.readDesktopAccount(home: home)
                    : Self.readLatestCLIAccount(home: home)
            }
            return AntigravityQuotaResult(groups: groups, account: account, isDesktop: desktop)
        }

        throw lastError ?? QuotaError.server("运行中的 Antigravity 未返回额度")
    }

    /// Decodes `GetUserStatus` JSON response into a non-secret `AccountIdentity`.
    public static func decodeUserStatus(
        _ data: Data,
        surface: String? = nil,
        observedAt: Date = Date()
    ) -> AccountIdentity? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let userStatus = root["userStatus"] as? [String: Any] else { return nil }
        guard let rawEmail = (userStatus["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawEmail.isEmpty else { return nil }
        let normalizedID = rawEmail.lowercased()
        let name = (userStatus["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let planInfo = (userStatus["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any]
        let tier = userStatus["userTier"] as? [String: Any]
        let planName = (planInfo?["planName"] as? String)
            ?? (tier?["name"] as? String)
        return AccountIdentity(
            id: normalizedID,
            email: rawEmail,
            displayName: name,
            planType: planName,
            surface: surface,
            observedAt: observedAt
        )
    }

    /// Reads the currently signed-in Antigravity Desktop account email from
    /// `~/Library/Application Support/Antigravity/app_storage.json` (`agy.onboarding.lastLoginUsername`).
    /// This non-secret metadata stays live even on Antigravity Desktop v2.41+ where `--csrf_token` RPC was removed.
    public static func readDesktopAccount(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AccountIdentity? {
        let storageURL = home.appendingPathComponent("Library/Application Support/Antigravity/app_storage.json")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: storageURL.path),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size > 0, size <= 16 * 1024 * 1024,
              let data = try? Data(contentsOf: storageURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let candidateKeys = [
            "agy.onboarding.lastLoginUsername",
            "agy.auth.lastLoginUsername",
            "agy.lastLoginEmail",
        ]
        var rawEmail: String?
        for key in candidateKeys {
            if let value = root[key] as? String,
               let extracted = extractEmailAddress(from: value) {
                rawEmail = extracted
                break
            }
        }
        guard let email = rawEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
              !email.isEmpty else { return nil }
        let observedAt = (attrs[.modificationDate] as? Date) ?? Date()
        return AccountIdentity(
            id: email.lowercased(),
            email: email,
            displayName: nil,
            planType: nil,
            surface: "desktop",
            observedAt: observedAt
        )
    }

    /// Parses OAuth authentication log lines from `~/.gemini/antigravity-cli/cli.log` (and rotated logs)
    /// to discover the active CLI account and historical account-switch timestamps.
    public static func readCLIAuthTimeline(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        referenceDate: Date = Date()
    ) -> [AccountSwitchEvent] {
        let cliRoot = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        var logFiles: [URL] = []
        let mainLog = cliRoot.appendingPathComponent("cli.log")
        if FileManager.default.isReadableFile(atPath: mainLog.path) {
            logFiles.append(mainLog)
        }
        let logDir = cliRoot.appendingPathComponent("log", isDirectory: true)
        if let items = try? FileManager.default.contentsOfDirectory(
            at: logDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            // Single O(N) pass to read cached mtimes and keep only the 4 newest logs (avoids O(N log N) stat calls on 5k+ logs).
            var newest: [(url: URL, mtime: TimeInterval)] = []
            newest.reserveCapacity(5)
            for item in items {
                let mtime = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
                if newest.count < 4 || mtime > newest.last!.mtime {
                    newest.append((item, mtime))
                    newest.sort { $0.mtime > $1.mtime }
                    if newest.count > 4 { newest.removeLast() }
                }
            }
            logFiles.append(contentsOf: newest.map(\.url))
        }

        var events: [AccountSwitchEvent] = []
        for url in logFiles {
            guard let text = readTailText(url, maxBytes: 512_000) else { continue }
            events.append(contentsOf: parseCLIAuthLogLines(text, referenceDate: referenceDate))
        }
        let sorted = events.sorted { $0.timestamp < $1.timestamp }
        var deduped: [AccountSwitchEvent] = []
        for event in sorted {
            if let last = deduped.last, last.accountID == event.accountID, abs(event.timestamp - last.timestamp) < 60 {
                continue
            }
            deduped.append(event)
        }
        return deduped
    }

    public static func readLatestCLIAccount(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        referenceDate: Date = Date()
    ) -> AccountIdentity? {
        guard let latest = readCLIAuthTimeline(home: home, referenceDate: referenceDate).last else { return nil }
        return AccountIdentity(
            id: latest.accountID,
            email: latest.accountID,
            displayName: nil,
            planType: nil,
            surface: "cli",
            observedAt: Date(timeIntervalSince1970: latest.timestamp)
        )
    }

    /// Parses glog-formatted auth lines such as:
    /// `I1208 15:15:26.579089 1 server_oauth.go:221] applyAuthResult: email=user@example.com, ...`
    public static func parseCLIAuthLogLines(_ text: String, referenceDate: Date = Date()) -> [AccountSwitchEvent] {
        let cal = Calendar.autoupdatingCurrent
        let refYear = cal.component(.year, from: referenceDate)
        let refEpoch = referenceDate.timeIntervalSince1970
        var results: [AccountSwitchEvent] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard line.contains("applyAuthResult")
                || line.contains("authenticated successfully as")
                || line.contains("OAuth: authenticated as ") else { continue }
            guard let email = extractAuthEmail(from: line)?.lowercased() else { continue }
            let ts = parseGlogTimestamp(line, referenceYear: refYear, referenceEpoch: refEpoch) ?? refEpoch
            results.append(AccountSwitchEvent(surface: "cli", accountID: email, timestamp: ts))
        }
        let sorted = results.sorted { $0.timestamp < $1.timestamp }
        var deduped: [AccountSwitchEvent] = []
        for event in sorted {
            if let last = deduped.last, last.accountID == event.accountID, abs(event.timestamp - last.timestamp) < 60 {
                continue
            }
            deduped.append(event)
        }
        return deduped
    }

    private static func readTailText(_ url: URL, maxBytes: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        guard size > 0 else { return nil }
        let offset = size > maxBytes ? size - maxBytes : 0
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func extractAuthEmail(from line: String) -> String? {
        if let emailMarker = line.range(of: "email=") {
            let tail = String(line[emailMarker.upperBound...])
            if let extracted = extractEmailAddress(from: tail) {
                return extracted
            }
        }
        return extractEmailAddress(from: line)
    }

    private static func extractEmailAddress(from line: String) -> String? {
        guard let range = line.range(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: .regularExpression) else {
            return nil
        }
        return String(line[range])
    }

    private static func parseGlogTimestamp(_ line: String, referenceYear: Int, referenceEpoch: TimeInterval) -> TimeInterval? {
        let trimmedLine: String
        let glogPrefix = "ERROR: logging before google.Init: "
        if line.hasPrefix(glogPrefix) {
            trimmedLine = String(line.dropFirst(glogPrefix.count))
        } else {
            trimmedLine = line
        }
        guard let range = trimmedLine.range(of: #"^[IWEF](\d{2})(\d{2})\s+(\d{2}):(\d{2}):(\d{2})"#, options: .regularExpression) else {
            return nil
        }
        let prefix = String(trimmedLine[range])
        let digits = prefix.dropFirst()
        let parts = digits.split(whereSeparator: { $0 == " " || $0 == ":" })
        guard parts.count == 4, parts[0].count == 4,
              let month = Int(parts[0].prefix(2)),
              let day = Int(parts[0].suffix(2)),
              let hour = Int(parts[1]),
              let minute = Int(parts[2]),
              let second = Int(parts[3]) else { return nil }
        let cal = Calendar.autoupdatingCurrent
        var comps = DateComponents(year: referenceYear, month: month, day: day, hour: hour, minute: minute, second: second)
        guard var date = cal.date(from: comps) else { return nil }
        // Handle year rollover (e.g. December log read in January).
        if date.timeIntervalSince1970 > referenceEpoch + 86_400 {
            comps.year = referenceYear - 1
            if let prev = cal.date(from: comps) { date = prev }
        }
        return date.timeIntervalSince1970
    }

    public static func decodeRunningQuota(_ data: Data) -> [AntigravityQuotaGroup] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let envelope = (root["response"] ?? root["summary"]) as? [String: Any] ?? root
        let groups = (envelope["groups"] ?? envelope["quotaGroups"]) as? [[String: Any]] ?? []
        let decoded: [AntigravityQuotaGroup] = groups.compactMap { group in
            let name = (group["displayName"] ?? group["name"]) as? String ?? ""
            guard !name.isEmpty, let records = group["buckets"] as? [[String: Any]] else { return nil }
            let buckets = records.compactMap { record -> AntigravityQuotaGroup.Bucket? in
                guard let window = record["window"] as? String, ["5h", "weekly"].contains(window)
                else { return nil }
                let remaining = record["remaining"] as? [String: Any]
                let value = remaining?["case"] as? String == "remainingFraction" ? remaining?["value"] : nil
                guard let fraction = (record["remainingFraction"] ?? remaining?["remainingFraction"] ?? value) as? Double,
                      (0...1).contains(fraction) else { return nil }
                let disabled = (record["disabled"] as? Bool) == true ? true : nil
                return .init(name: (record["displayName"] ?? record["name"]) as? String ?? window, window: window,
                             remainingFraction: fraction, resetTime: record["resetTime"] as? String, isDisabled: disabled)
            }
            return buckets.isEmpty ? nil : .init(name: name, buckets: buckets)
        }
        return AntigravityQuotaGroup.orderedGroups(decoded)
    }

    private static func commandOutput(_ executable: String, _ arguments: [String]) async throws -> String {
        try await QuotaSubprocess.read(
            executable: URL(fileURLWithPath: executable), arguments: arguments,
            timeout: .seconds(2), completeResponse: true
        ) { String(decoding: $0, as: UTF8.self) }
    }

    public static func decodeCommandResponse(_ data: Data, commandName: String = "usage") -> [AntigravityQuotaGroup]? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(Response<Quotas>.self, from: data),
              response.status == "SUCCESS", response.numTurns == 0,
              let command = response.command, command.name == commandName else { return nil }
        return AntigravityQuotaGroup.orderedGroups(command.data.groups)
    }

    private func fetchCommand<Payload: Decodable & Sendable>(_ name: String) async throws -> Payload {
        try await fetchCommandInternal(name, captureLogIdentity: false).payload
    }

    private func fetchCommandWithIdentity<Payload: Decodable & Sendable>(
        _ name: String
    ) async throws -> (payload: Payload, account: AccountIdentity?) {
        try await fetchCommandInternal(name, captureLogIdentity: true)
    }

    private func fetchCommandInternal<Payload: Decodable & Sendable>(
        _ name: String,
        captureLogIdentity: Bool
    ) async throws -> (payload: Payload, account: AccountIdentity?) {
        // Tune only these short-lived Go CLI queries.
        var environment = ProcessInfo.processInfo.environment
        environment["GOMAXPROCS"] = environment["GOMAXPROCS"] ?? "2"
        environment["GOMEMLIMIT"] = environment["GOMEMLIMIT"] ?? "256MiB"

        let tempLogURL: URL?
        if captureLogIdentity {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("agy-quota-\(UUID().uuidString).log")
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            tempLogURL = url
        } else {
            tempLogURL = nil
        }
        defer {
            if let tempLogURL {
                try? FileManager.default.removeItem(at: tempLogURL)
            }
        }
        let logFilePath = tempLogURL?.path ?? "/dev/null"

        func parseCapturedIdentity() -> AccountIdentity? {
            guard let tempLogURL,
                  let text = Self.readTailText(tempLogURL, maxBytes: 512_000),
                  let latest = Self.parseCLIAuthLogLines(text, referenceDate: Date()).last else {
                return nil
            }
            return AccountIdentity(
                id: latest.accountID,
                email: latest.accountID,
                displayName: nil,
                planType: nil,
                surface: "cli",
                observedAt: Date()
            )
        }

        let parseResponse: @Sendable (Data) -> Payload? = { data in
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let response = try? decoder.decode(Response<Payload>.self, from: data),
                  response.status == "SUCCESS", response.numTurns == 0,
                  let command = response.command, command.name == name else { return nil }
            return command.data
        }

        let classifyFailure: @Sendable (String) -> Error? = { stderr in
            if Self.isNotLoggedInError(stderr) {
                return AGYCommandFailure.notLoggedIn
            }
            if Self.isTransientNetworkOrAuthError(stderr) {
                return AGYCommandFailure.transientNetworkTimeout
            }
            return nil
        }

        // Antigravity CLI 1.5.22+ provides a first-class `agy usage --json` subcommand.
        // Prefer it first (faster than `--print /usage`). Retry once on transient network/auth timeouts
        // (e.g. proxy TLS handshake hiccups) instead of falling through to slow legacy `--print /usage`.
        if name == "usage" {
            let maxAttempts = 2
            for attempt in 1...maxAttempts {
                if let tempLogURL {
                    try? Data().write(to: tempLogURL)
                }
                do {
                    let payload: Payload = try await QuotaSubprocess.read(
                        executable: executable,
                        arguments: ["--log-file", logFilePath, "usage", "--json"],
                        directory: homeDirectory,
                        environment: environment,
                        timeout: .seconds(45),
                        parse: parseResponse,
                        classifyFailure: classifyFailure
                    )
                    return (payload, parseCapturedIdentity())
                } catch is CancellationError {
                    throw CancellationError()
                } catch AGYCommandFailure.notLoggedIn {
                    throw QuotaError.server("Antigravity CLI 未登录，请先运行 agy 登录")
                } catch QuotaError.timeout {
                    if attempt < maxAttempts {
                        try await Task.sleep(for: .seconds(1))
                        continue
                    }
                    throw QuotaError.server("Antigravity CLI 读取超时，请检查代理或稍后重试")
                } catch AGYCommandFailure.transientNetworkTimeout {
                    if attempt < maxAttempts {
                        try await Task.sleep(for: .seconds(1))
                        continue
                    }
                    throw QuotaError.server("Antigravity CLI 网络/认证超时，请检查代理或稍后重试")
                } catch {
                    let logTail = tempLogURL.flatMap { Self.readTailText($0, maxBytes: 32_768) } ?? ""
                    if Self.isTransientNetworkOrAuthError(logTail) {
                        if attempt < maxAttempts {
                            try await Task.sleep(for: .seconds(1))
                            continue
                        }
                        throw QuotaError.server("Antigravity CLI 网络/认证超时，请检查代理或稍后重试")
                    }
                    // Reset temporary log before legacy fallback so only the successful run's auth event is parsed.
                    if let tempLogURL {
                        try? Data().write(to: tempLogURL)
                    }
                    // Fall through to legacy `--print /usage` invocation for older CLIs or fixtures.
                    break
                }
            }
        }

        do {
            let payload: Payload = try await QuotaSubprocess.read(
                executable: executable,
                arguments: ["--print", "/\(name)", "--output-format", "json", "--print-timeout", "40s",
                            "--log-file", logFilePath, "--settings", #"{"disableSlashCommands":false}"#],
                directory: homeDirectory,
                environment: environment,
                timeout: .seconds(45),
                parse: parseResponse,
                classifyFailure: classifyFailure
            )
            return (payload, parseCapturedIdentity())
        } catch is CancellationError {
            throw CancellationError()
        } catch AGYCommandFailure.notLoggedIn {
            throw QuotaError.server("Antigravity CLI 未登录，请先运行 agy 登录")
        } catch AGYCommandFailure.transientNetworkTimeout {
            throw QuotaError.server("Antigravity CLI 网络/认证超时，请检查代理或稍后重试")
        } catch QuotaError.timeout {
            throw QuotaError.server("Antigravity CLI 读取超时，请检查代理或稍后重试")
        } catch QuotaError.invalidResponse {
            let logTail = tempLogURL.flatMap { Self.readTailText($0, maxBytes: 32_768) } ?? ""
            if Self.isTransientNetworkOrAuthError(logTail) {
                throw QuotaError.server("Antigravity CLI 网络/认证超时，请检查代理或稍后重试")
            }
            throw QuotaError.server("Antigravity CLI 未返回有效额度数据")
        }
    }

    private enum AGYCommandFailure: Error {
        case transientNetworkTimeout
        case notLoggedIn
    }

    private static func isTransientNetworkOrAuthError(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard !lower.isEmpty else { return false }
        let markers = [
            "timed out waiting for authentication",
            "tls handshake timeout",
            "context deadline exceeded",
            "i/o timeout",
            "unexpected eof",
            "connection reset by peer",
            "proxyconnect",
            "temporary failure",
        ]
        return markers.contains { lower.contains($0) }
    }

    private static func isNotLoggedInError(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard !lower.isEmpty else { return false }
        return lower.contains("not logged into antigravity")
            || lower.contains("not logged in")
            || lower.contains("authentication required")
    }
}
