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
    public let note: String?
    public let updatedAt: Date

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
                    note: raw.note,
                    updatedAt: raw.updatedAt ?? fileMtime
                )
            )
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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
          "note": "将文件名改为 cursor.json 即可在面板与桌面小窗中显示"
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
        let note: String?
        let updatedAt: Date?
    }
}

private extension JSONDecoder {
    static let customHarnessDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
