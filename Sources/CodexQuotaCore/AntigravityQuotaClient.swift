import Foundation

public struct AntigravityQuotaGroup: Codable, Equatable, Sendable {
    public let name: String
    public let buckets: [Bucket]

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

    public init(executableURL: URL? = nil) {
        executable = executableURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy")
    }

    public var isAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: executable.path)
    }

    private var desktopPaths: [String] {
        ["/Applications/Antigravity.app/Contents/Resources/bin/language_server",
         FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/Antigravity.app/Contents/Resources/bin/language_server").path]
    }

    public var isDesktopAvailable: Bool {
        desktopPaths.contains(where: FileManager.default.isExecutableFile(atPath:))
    }

    public func fetch() async throws -> [AntigravityQuotaGroup] {
        let payload: Quotas = try await fetchCommand("usage")
        return AntigravityQuotaGroup.orderedGroups(payload.groups)
    }

    /// Reuse a live Antigravity endpoint, as Codenotch does. Discovery never starts Antigravity.
    public func fetchRunningQuota(desktop: Bool) async throws -> [AntigravityQuotaGroup] {
        let home = FileManager.default.homeDirectoryForCurrentUser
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
        }
        guard let pid = pids.max() else { throw QuotaError.server("没有可用的运行中 AGY") }

        var headers = ["Content-Type": "application/json", "Connect-Protocol-Version": "1"]
        if desktop {
            let command = try await Self.commandOutput("/bin/ps", ["-ww", "-p", String(pid), "-o", "command="])
            let words = command.split(whereSeparator: \.isWhitespace)
            guard let index = words.firstIndex(of: "--csrf_token"), words.indices.contains(index + 1),
                  words[index + 1].range(of: #"^[A-Za-z0-9_-]{16,256}$"#, options: .regularExpression) != nil
            else { throw QuotaError.invalidResponse }
            headers["X-Codeium-Csrf-Token"] = String(words[index + 1])
        }

        let listeners = try await Self.commandOutput(
            "/usr/sbin/lsof", ["-nP", "-a", "-p", String(pid), "-iTCP", "-sTCP:LISTEN", "-Fn"]
        )
        var ports: [UInt16] = []
        for line in listeners.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("n127.0.0.1:") || line.hasPrefix("n*:"),
                  let tail = line.split(separator: ":").last, let port = UInt16(tail),
                  !ports.contains(port) else { continue }
            ports.append(port)
        }
        let rpc = "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
        for port in ports.prefix(2) {
            for scheme in ["https", "http"] {
                try Task.checkCancellation()
                if let (data, status) = try? await QuotaHTTP.request(
                    "\(scheme)://127.0.0.1:\(port)\(rpc)", port: port, proxy: false, headers: headers, timeout: 2
                ) {
                    if status == 401 || status == 403 { throw QuotaError.server("本地 Antigravity 接口拒绝读取") }
                    if status == 200 {
                        let groups = Self.decodeRunningQuota(data)
                        if !groups.isEmpty { return groups }
                    }
                }
            }
        }
        throw QuotaError.server("运行中的 Antigravity 未返回额度")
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

    private func fetchCommand<Payload: Decodable & Sendable>(_ name: String) async throws -> Payload {
        // Tune only these short-lived Go CLI queries.
        var environment = ProcessInfo.processInfo.environment
        environment["GOMAXPROCS"] = environment["GOMAXPROCS"] ?? "2"
        environment["GOMEMLIMIT"] = environment["GOMEMLIMIT"] ?? "256MiB"
        return try await QuotaSubprocess.read(
            executable: executable,
            arguments: ["--print", "/\(name)", "--output-format", "json", "--print-timeout", "25s",
                        "--log-file", "/dev/null", "--settings", #"{"disableSlashCommands":false}"#],
            directory: FileManager.default.homeDirectoryForCurrentUser,
            environment: environment,
            timeout: .seconds(30)
        ) { data in
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let response = try? decoder.decode(Response<Payload>.self, from: data),
                  response.status == "SUCCESS", response.numTurns == 0,
                  let command = response.command, command.name == name else { return nil }
            return command.data
        }
    }
}
