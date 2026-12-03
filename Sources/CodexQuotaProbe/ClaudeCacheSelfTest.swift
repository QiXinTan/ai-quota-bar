import CodexQuotaCore
import Foundation

enum ClaudeCacheSelfTest {
    private static let endpoint = "https://claude.ai/api/organizations/11111111-2222-3333-4444-555555555555/usage"
    // Synthetic all-model and Fable responses, compressed once with zstd.
    private static let plan = Data(base64Encoded: "KLUv/QRYBQUAQgohH1BpqwMmLKzZ2bWRjIWB7FqLycSEEzJsJ/UXH1VVYQ2xIMZoZQZpwGlNUkMWib1dykuaqXKJl7TNofS5xD4NR5wb6IixhCyYQjXBRP/5F9AF0A+AP2/IgCN+GOcYB3TkNEzIQl1VbA4nDZsmFH0PwSkHNm5u7eo6rdpSeCFIL1zJYl4CCQBKhZEGsQTkARrNwANngBMNYhIXcHXMJ2j4waQ=")!
    private static let other = Data(base64Encoded: "KLUv/QRYAQIAeyJsaW1pdHMiOlt7ImtpbmQiOiJ3ZWVrbHlfYWxsIiwiZ3JvdXAiOiJ3ZWVrbHkiLCJwZXJjZW50IjozMX1dfaHHQ8E=")!

    static func run() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ClaudeDesktopUsageCache(directory: directory)
        let now = ISO8601DateFormatter().date(from: "2026-11-30T03:50:30Z")!

        try write(cache, query: "?via=plan", body: plan, date: "Mon, 30 Nov 2026 03:50:00 GMT")
        try write(cache, query: "?skip_spend=1", body: other, date: "Mon, 30 Nov 2026 03:49:00 GMT")
        let first = cache.read(endpoint: endpoint, accountSince: .distantPast, notOlderThan: nil, now: now)
        precondition(first?.source == .desktopCache)
        precondition(first?.observedAt == now.addingTimeInterval(-30))
        precondition(first?.allModels(.weekly, at: now)?.remainingPercent == 80)
        precondition(first?.allModels(.fiveHours, at: now)?.remainingPercent == 84)
        precondition(first?.windows.first { $0.scope == "Fable" }?.remainingPercent == 77)

        try write(cache, query: "", body: other, date: "Mon, 30 Nov 2026 03:50:10 GMT")
        let newest = cache.read(endpoint: endpoint, accountSince: .distantPast, notOlderThan: nil, now: now)
        precondition(newest?.allModels(.weekly, at: now)?.usedPercent == 31)
        precondition(cache.read(endpoint: endpoint, accountSince: now, notOlderThan: nil, now: now) == nil)
        precondition(cache.read(endpoint: endpoint, accountSince: .distantPast, notOlderThan: now, now: now) == nil)
        precondition(cache.read(endpoint: endpoint.replacingOccurrences(of: "11111111", with: "66666666"),
                                accountSince: .distantPast, notOlderThan: nil, now: now) == nil)
        precondition(cache.read(endpoint: endpoint, accountSince: .distantPast, notOlderThan: nil,
                                now: now.addingTimeInterval(120)) == nil)

        let afterReset = ISO8601DateFormatter().date(from: "2026-11-30T05:40:30Z")!
        try write(cache, query: "?via=plan", body: plan, date: "Mon, 30 Nov 2026 05:40:20 GMT")
        precondition(cache.read(endpoint: endpoint, accountSince: .distantPast, notOlderThan: nil, now: afterReset) == nil)
    }

    private static func write(_ cache: ClaudeDesktopUsageCache, query: String, body: Data, date: String) throws {
        let key = "1/0/" + endpoint + query
        var entry = Data()
        var magic = UInt64(0xfcfb_6d1b_a772_5c30).littleEndian
        let header: [UInt32] = [5, UInt32(key.utf8.count), 0, 0].map(\.littleEndian)
        withUnsafeBytes(of: &magic) { entry.append(contentsOf: $0) }
        header.withUnsafeBytes { entry.append(contentsOf: $0) }
        entry.append(contentsOf: key.utf8)
        entry.append(body)
        entry.append(contentsOf: "\0HTTP/1.1 200\0date:\(date)\0".utf8)
        try entry.write(to: cache.directory.appendingPathComponent(ClaudeDesktopUsageCache.entryName(for: key)))
    }
}
