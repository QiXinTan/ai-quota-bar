import Foundation

/// Extensible runtime definition for user-connected external models or CLI harnesses
/// stored as JSON files under `~/.config/ai-quota-bar/harnesses/*.json`.
public struct CustomHarnessSnapshot: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let shortName: String
    public let symbol: String?
    public let accentHex: String?
    public let primaryLabel: String?
    public let primaryRemainingPercent: Double?
    public let primaryResetsAt: Date?
    public let secondaryLabel: String?
    public let secondaryRemainingPercent: Double?
    public let spendUSD: Double?
    public let budgetUSD: Double?
    public let tokens: Int64?
    public let requests: Int?
    public let note: String?
    public let updatedAt: Date

    public init(
        id: String,
        name: String,
        shortName: String,
        symbol: String? = nil,
        accentHex: String? = nil,
        primaryLabel: String? = nil,
        primaryRemainingPercent: Double? = nil,
        primaryResetsAt: Date? = nil,
        secondaryLabel: String? = nil,
        secondaryRemainingPercent: Double? = nil,
        spendUSD: Double? = nil,
        budgetUSD: Double? = nil,
        tokens: Int64? = nil,
        requests: Int? = nil,
        note: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.symbol = symbol
        self.accentHex = accentHex
        self.primaryLabel = primaryLabel
        self.primaryRemainingPercent = primaryRemainingPercent
        self.primaryResetsAt = primaryResetsAt
        self.secondaryLabel = secondaryLabel
        self.secondaryRemainingPercent = secondaryRemainingPercent
        self.spendUSD = spendUSD
        self.budgetUSD = budgetUSD
        self.tokens = tokens
        self.requests = requests
        self.note = note
        self.updatedAt = updatedAt
    }

    public var displayShortName: String {
        let trimmed = shortName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(name.prefix(6)) : trimmed
    }

    public var effectiveSymbol: String {
        let trimmed = symbol?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "cpu" : trimmed
    }
}

/// Protocol for developers extending ai额度计 natively in Swift with a first-class provider/harness.
public protocol QuotaHarnessProvider: Sendable {
    var harnessID: String { get }
    var displayName: String { get }
    func fetchSnapshot() async throws -> CustomHarnessSnapshot
}

public enum CustomHarnessError: Error, LocalizedError {
    case invalidID

    public var errorDescription: String? {
        switch self {
        case .invalidID: "无效的模型 ID（仅支持字母、数字、下划线和短横线，最长 48 位）"
        }
    }
}

public enum CustomHarnessLoader {
    public static func harnessesDirectory(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let override = ProcessInfo.processInfo.environment["AI_QUOTA_HARNESS_DIR"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return homeDirectory
            .appendingPathComponent(".config/ai-quota-bar/harnesses", isDirectory: true)
    }

    /// Strict allowlist for harness IDs so JSON filenames never risk path traversal.
    public static func sanitizeID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48 else { return nil }
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2D || v == 0x5F
            if !ok { return nil }
        }
        return trimmed
    }

    public static func loadAll(
        directory: URL? = nil
    ) -> [CustomHarnessSnapshot] {
        let dir = directory ?? harnessesDirectory()
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [CustomHarnessSnapshot] = []
        for url in entries where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url), data.count <= 262_144 else { continue }
            guard let raw = try? JSONDecoder.customHarnessDecoder.decode(RawHarnessFile.self, from: data) else {
                continue
            }
            let fileMtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            let fallbackID = url.deletingPathExtension().lastPathComponent
            let cleanID = (raw.id?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackID
            let cleanName = (raw.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? cleanID

            results.append(
                CustomHarnessSnapshot(
                    id: cleanID,
                    name: cleanName,
                    shortName: raw.shortName ?? cleanName,
                    symbol: raw.symbol,
                    accentHex: raw.accentHex,
                    primaryLabel: raw.primaryLabel ?? "额度",
                    primaryRemainingPercent: clampPercent(raw.primaryRemainingPercent),
                    primaryResetsAt: raw.primaryResetsAt,
                    secondaryLabel: raw.secondaryLabel,
                    secondaryRemainingPercent: clampPercent(raw.secondaryRemainingPercent),
                    spendUSD: raw.spendUSD.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
                    budgetUSD: raw.budgetUSD.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                    tokens: raw.tokens.flatMap { $0 >= 0 ? $0 : nil },
                    requests: raw.requests.flatMap { $0 >= 0 ? $0 : nil },
                    note: raw.note,
                    updatedAt: raw.updatedAt ?? fileMtime
                )
            )
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    @discardableResult
    public static func save(
        _ snapshot: CustomHarnessSnapshot,
        into directory: URL? = nil
    ) throws -> URL {
        guard let safeID = sanitizeID(snapshot.id) else {
            throw CustomHarnessError.invalidID
        }
        let dir = directory ?? harnessesDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let cleanName = snapshot.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = cleanName.isEmpty ? safeID : cleanName
        let cleanShort = snapshot.shortName.trimmingCharacters(in: .whitespacesAndNewlines)

        let sanitized = CustomHarnessSnapshot(
            id: safeID,
            name: resolvedName,
            shortName: cleanShort.isEmpty ? String(resolvedName.prefix(8)) : cleanShort,
            symbol: snapshot.symbol?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            accentHex: snapshot.accentHex?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            primaryLabel: snapshot.primaryLabel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "额度",
            primaryRemainingPercent: clampPercent(snapshot.primaryRemainingPercent),
            primaryResetsAt: snapshot.primaryResetsAt,
            secondaryLabel: snapshot.secondaryLabel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            secondaryRemainingPercent: clampPercent(snapshot.secondaryRemainingPercent),
            spendUSD: snapshot.spendUSD.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
            budgetUSD: snapshot.budgetUSD.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
            tokens: snapshot.tokens.flatMap { $0 >= 0 ? $0 : nil },
            requests: snapshot.requests.flatMap { $0 >= 0 ? $0 : nil },
            note: snapshot.note?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            updatedAt: snapshot.updatedAt
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(sanitized)
        let target = dir.appendingPathComponent("\(safeID).json")
        try data.write(to: target, options: .atomic)
        return target
    }

    public static func delete(
        id: String,
        in directory: URL? = nil
    ) throws {
        guard let safeID = sanitizeID(id) else {
            throw CustomHarnessError.invalidID
        }
        let dir = directory ?? harnessesDirectory()
        let fm = FileManager.default
        let directTarget = dir.appendingPathComponent("\(safeID).json")
        if fm.fileExists(atPath: directTarget.path) {
            try fm.removeItem(at: directTarget)
            return
        }
        if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for url in entries where url.pathExtension.lowercased() == "json" {
                if let data = try? Data(contentsOf: url),
                   let raw = try? JSONDecoder.customHarnessDecoder.decode(RawHarnessFile.self, from: data),
                   raw.id == safeID {
                    try fm.removeItem(at: url)
                    return
                }
            }
        }
    }

    @discardableResult
    public static func writeExampleTemplate(into directory: URL? = nil) throws -> URL {
        let dir = directory ?? harnessesDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("example-cursor.json.disabled")
        let example = """
        {
          "id": "cursor",
          "name": "Cursor",
          "shortName": "Cursor",
          "symbol": "cursorarrow.rays",
          "accentHex": "#38BDF8",
          "primaryLabel": "本月快问",
          "primaryRemainingPercent": 78,
          "primaryResetsAt": "2026-12-31T00:00:00Z",
          "secondaryLabel": "慢速池",
          "secondaryRemainingPercent": 95,
          "spendUSD": 12.5,
          "budgetUSD": 20.0,
          "tokens": 18500000,
          "requests": 142,
          "note": "将文件名改为 cursor.json 即可在面板、网页看板与桌面小窗中显示"
        }
        """
        try example.write(to: target, atomically: true, encoding: .utf8)
        return target
    }

    private static func clampPercent(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return max(0, min(100, value))
    }

    private struct RawHarnessFile: Decodable {
        let id: String?
        let name: String?
        let shortName: String?
        let symbol: String?
        let accentHex: String?
        let primaryLabel: String?
        let primaryRemainingPercent: Double?
        let primaryResetsAt: Date?
        let secondaryLabel: String?
        let secondaryRemainingPercent: Double?
        let spendUSD: Double?
        let budgetUSD: Double?
        let tokens: Int64?
        let requests: Int?
        let note: String?
        let updatedAt: Date?
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private extension JSONDecoder {
    static var customHarnessDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let str = try? container.decode(String.self),
               let parsed = QuotaFormatters.parseISO8601(str) {
                return parsed
            }
            if let ts = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: ts)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date")
        }
        return decoder
    }
}
