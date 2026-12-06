import Darwin
import Foundation
import SQLite3

public enum CostProvider: String, CaseIterable, Codable, Sendable {
    case codex
    case claude
    case antigravity
}

public enum UsageTimeRange: String, CaseIterable, Codable, Sendable {
    case currentCycle
    case day
    case week
    case month
    case all

    public var title: String {
        switch self {
        case .currentCycle: "当前周期"
        case .day: "今日"
        case .week: "一周"
        case .month: "一月"
        case .all: "全部"
        }
    }

    public var detailTitle: String {
        switch self {
        case .day: "最近 24 小时"
        case .week: "最近 7 天"
        case .month: "最近 30 天"
        case .currentCycle: "从上次额度重置至今"
        case .all: "自首次使用至今的全部记录"
        }
    }

    public var durationSeconds: TimeInterval {
        switch self {
        case .day: 24 * 60 * 60
        case .week: 7 * 24 * 60 * 60
        case .month: 30 * 24 * 60 * 60
        case .currentCycle: 7 * 24 * 60 * 60
        case .all: 365 * 24 * 60 * 60
        }
    }

    public var bucketCount: Int {
        switch self {
        case .day: 12          // 2-hour buckets across 24h
        case .week: 7          // 1-day buckets across 7d
        case .month: 15        // 2-day buckets across 30d
        case .currentCycle: 12 // Even slices across current reset cycle
        case .all: 14          // Even slices from first recorded activity to now
        }
    }
}

public struct UsageChartBucket: Equatable, Sendable {
    public let label: String
    public let rangeLabel: String
    public let usd: Double
    public let tokens: Int64
    public let requests: Int

    public init(label: String, rangeLabel: String? = nil, usd: Double, tokens: Int64, requests: Int = 0) {
        self.label = label
        self.rangeLabel = rangeLabel ?? label
        self.usd = usd
        self.tokens = tokens
        self.requests = requests
    }
}

public struct CycleWindowUsage: Equatable, Sendable {
    public let provider: CostProvider
    public let start: Date
    public let end: Date
    public let usd: Double
    public let totalTokens: Int64
    public let pricedTokens: Int64
    public let unpricedTokens: Int64
    public let requests: Int
    public let computedAt: Date

    public init(
        provider: CostProvider,
        start: Date,
        end: Date,
        usd: Double,
        totalTokens: Int64,
        pricedTokens: Int64,
        unpricedTokens: Int64,
        requests: Int,
        computedAt: Date = Date()
    ) {
        self.provider = provider
        self.start = start
        self.end = end
        self.usd = usd
        self.totalTokens = totalTokens
        self.pricedTokens = pricedTokens
        self.unpricedTokens = unpricedTokens
        self.requests = requests
        self.computedAt = computedAt
    }
}

public struct ModelUsageShare: Equatable, Sendable {
    public let name: String
    public let usd: Double
    public let tokens: Int64

    public init(name: String, usd: Double, tokens: Int64) {
        self.name = name
        self.usd = usd
        self.tokens = tokens
    }

    public var shortName: String {
        name
            .replacingOccurrences(of: "claude-", with: "")
            .replacingOccurrences(of: "gemini-", with: "g")
    }
}

/// Separate usage & cost summary for third-party routed models invoked inside Antigravity
/// (e.g. Claude Opus / Sonnet / GPT-OSS), kept completely isolated from AGY's own native Gemini usage & quota.
public struct RoutedModelUsageSummary: Equatable, Sendable {
    public let label: String
    public let usd: Double
    public let totalTokens: Int64
    public let inputTokens: Int64
    public let cachedTokens: Int64
    public let outputTokens: Int64
    public let pricedTokens: Int64
    public let unpricedTokens: Int64
    public let requests: Int
    public let buckets: [UsageChartBucket]
    public let topModels: [ModelUsageShare]

    public init(
        label: String,
        usd: Double,
        totalTokens: Int64,
        inputTokens: Int64 = 0,
        cachedTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        pricedTokens: Int64,
        unpricedTokens: Int64,
        requests: Int,
        buckets: [UsageChartBucket] = [],
        topModels: [ModelUsageShare] = []
    ) {
        self.label = label
        self.usd = usd
        self.totalTokens = totalTokens
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
        self.pricedTokens = pricedTokens
        self.unpricedTokens = unpricedTokens
        self.requests = requests
        self.buckets = buckets
        self.topModels = topModels
    }

    public var cacheHitRate: Double? {
        let denom = inputTokens + cachedTokens
        guard denom > 0 else { return nil }
        return Double(cachedTokens) / Double(denom)
    }
}

public struct ProviderCostSummary: Equatable, Sendable {
    public let provider: CostProvider
    public let range: UsageTimeRange
    public let usd: Double
    public let totalTokens: Int64
    public let inputTokens: Int64
    public let cachedTokens: Int64
    public let outputTokens: Int64
    public let pricedTokens: Int64
    public let unpricedTokens: Int64
    public let requests: Int
    public let buckets: [UsageChartBucket]
    public let topModels: [ModelUsageShare]
    public let routedUsage: RoutedModelUsageSummary?
    public let periodStart: Date?
    public let periodEnd: Date?
    public let computedAt: Date

    public init(
        provider: CostProvider,
        range: UsageTimeRange = .day,
        usd: Double,
        totalTokens: Int64,
        inputTokens: Int64 = 0,
        cachedTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        pricedTokens: Int64,
        unpricedTokens: Int64,
        requests: Int,
        buckets: [UsageChartBucket] = [],
        topModels: [ModelUsageShare] = [],
        routedUsage: RoutedModelUsageSummary? = nil,
        periodStart: Date? = nil,
        periodEnd: Date? = nil,
        computedAt: Date = Date()
    ) {
        self.provider = provider
        self.range = range
        self.usd = usd
        self.totalTokens = totalTokens
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
        self.pricedTokens = pricedTokens
        self.unpricedTokens = unpricedTokens
        self.requests = requests
        self.buckets = buckets
        self.topModels = topModels
        self.routedUsage = routedUsage
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.computedAt = computedAt
    }

    public static func empty(_ provider: CostProvider, range: UsageTimeRange = .day, at now: Date = Date()) -> Self {
        Self(
            provider: provider,
            range: range,
            usd: 0,
            totalTokens: 0,
            pricedTokens: 0,
            unpricedTokens: 0,
            requests: 0,
            computedAt: now
        )
    }

    public var cacheHitRate: Double? {
        let denom = inputTokens + cachedTokens
        guard denom > 0 else { return nil }
        return Double(cachedTokens) / Double(denom)
    }

    public var compactDisplayText: String {
        if totalTokens == 0 && requests == 0 {
            return "\(range.title)无记录"
        }
        if pricedTokens > 0 {
            let suffix = unpricedTokens > 0 ? " (含未标价)" : ""
            return "~\(QuotaFormatters.usd(usd)) · \(QuotaFormatters.compactTokens(totalTokens))\(suffix)"
        }
        return "\(QuotaFormatters.compactTokens(totalTokens)) Token · 未标注模型"
    }
}

public struct AllProvidersCostSnapshot: Equatable, Sendable {
    public let codex: ProviderCostSummary
    public let claude: ProviderCostSummary
    public let antigravity: ProviderCostSummary
    public let computedAt: Date

    public func summary(for provider: CostProvider) -> ProviderCostSummary {
        switch provider {
        case .codex: codex
        case .claude: claude
        case .antigravity: antigravity
        }
    }
}

/// Pure-Swift, strictly on-demand usage & USD cost engine for Codex, Claude, and Antigravity
/// supporting 24h (`今日`), 7d (`一周`), and 30d (`一月`) ranges with chart buckets & model breakdown.
/// - Codex reads `~/.codex-usage/usage-index.sqlite` directly (read-only, <10ms, zero Node daemon!)
///   plus overlays any newer `~/.codex/sessions/**/*.jsonl` files.
/// - Claude & Antigravity parse only files modified within the requested window with `(mtime, size)` caching.
public actor LocalUsageCostScanner {
    private struct FileStamp: Equatable, Sendable {
        let mtime: TimeInterval
        let size: Int64
    }

    private struct UsageEvent: Sendable {
        let timestamp: TimeInterval
        let model: String?
        let uncachedInput: Int64
        let cachedInput: Int64
        let cacheWrite5m: Int64
        let cacheWrite1h: Int64
        let output: Int64
        let precomputedUSD: Double?
        let precomputedPriced: Bool?

        init(
            timestamp: TimeInterval,
            model: String?,
            uncachedInput: Int64,
            cachedInput: Int64,
            cacheWrite5m: Int64 = 0,
            cacheWrite1h: Int64 = 0,
            output: Int64,
            precomputedUSD: Double? = nil,
            precomputedPriced: Bool? = nil
        ) {
            self.timestamp = timestamp
            self.model = model
            self.uncachedInput = uncachedInput
            self.cachedInput = cachedInput
            self.cacheWrite5m = cacheWrite5m
            self.cacheWrite1h = cacheWrite1h
            self.output = output
            self.precomputedUSD = precomputedUSD
            self.precomputedPriced = precomputedPriced
        }
    }

    private struct CachedFile: Sendable {
        let stamp: FileStamp
        let events: [UsageEvent]
        var lastAccessed: TimeInterval
    }

    private struct CacheKey: Hashable {
        let provider: CostProvider
        let range: UsageTimeRange
        let customStartEpoch: Int64
    }

    private struct CycleCacheKey: Hashable {
        let provider: CostProvider
        let startBucketEpoch: Int64
        let routedOnly: Bool
    }

    private let homeDirectory: URL
    private var fileCache: [String: CachedFile] = [:]
    private let maxCachedFiles = 512
    private var summaryCache: [CacheKey: ProviderCostSummary] = [:]
    private var cycleCache: [CycleCacheKey: CycleWindowUsage] = [:]

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    /// Computes exact local usage & USD spend inside an arbitrary quota cycle window `[start, end]`.
    public func scanWindow(
        _ provider: CostProvider,
        start: Date,
        end: Date = Date(),
        ttl: TimeInterval = 60,
        force: Bool = false,
        routedOnly: Bool = false
    ) async throws -> CycleWindowUsage {
        let clampedStart = min(start, end)
        let cacheKey = CycleCacheKey(
            provider: provider,
            startBucketEpoch: Int64(clampedStart.timeIntervalSince1970 / 60),
            routedOnly: routedOnly
        )
        if !force, let cached = cycleCache[cacheKey], end.timeIntervalSince(cached.computedAt) < ttl {
            return cached
        }
        let cutoff = clampedStart.timeIntervalSince1970
        let nowEpoch = end.timeIntervalSince1970
        let home = homeDirectory
        let existingCache = fileCache

        let result: (usage: CycleWindowUsage, updates: [String: CachedFile]) = try await Task.detached(priority: .utility) {
            try Self.scanCustomWindow(
                provider: provider,
                home: home,
                start: cutoff,
                end: nowEpoch,
                cache: existingCache,
                routedOnly: routedOnly
            )
        }.value

        try Task.checkCancellation()
        for (path, entry) in result.updates { fileCache[path] = entry }
        pruneCacheIfNeeded()
        cycleCache[cacheKey] = result.usage
        return result.usage
    }

    public func scanProvider(
        _ provider: CostProvider,
        range: UsageTimeRange = .day,
        customStart: Date? = nil,
        ttl: TimeInterval = 60,
        force: Bool = false,
        now: Date = Date()
    ) async throws -> ProviderCostSummary {
        let nowEpoch = now.timeIntervalSince1970
        let customStartEpoch: Int64
        let cutoff: TimeInterval
        switch range {
        case .day, .week, .month:
            customStartEpoch = -1
            cutoff = nowEpoch - range.durationSeconds
        case .currentCycle:
            guard let customStart else {
                return .empty(provider, range: .currentCycle, at: now)
            }
            let clamped = min(customStart.timeIntervalSince1970, nowEpoch - 60)
            customStartEpoch = Int64(clamped / 60)
            cutoff = clamped
        case .all:
            customStartEpoch = -2
            cutoff = 0
        }

        let effectiveTTL = range == .all ? max(ttl, 300) : ttl
        let key = CacheKey(provider: provider, range: range, customStartEpoch: customStartEpoch)
        if !force, let cached = summaryCache[key], nowEpoch - cached.computedAt.timeIntervalSince1970 < effectiveTTL {
            return cached
        }
        let home = homeDirectory
        let existingCache = fileCache

        let result: (summary: ProviderCostSummary, updates: [String: CachedFile]) = try await Task.detached(priority: .utility) {
            switch provider {
            case .codex:
                return try Self.scanCodex(home: home, range: range, cutoff: cutoff, now: nowEpoch, cache: existingCache)
            case .claude:
                return try Self.scanClaude(home: home, range: range, cutoff: cutoff, now: nowEpoch, cache: existingCache)
            case .antigravity:
                return try Self.scanAntigravity(home: home, range: range, cutoff: cutoff, now: nowEpoch, cache: existingCache)
            }
        }.value

        try Task.checkCancellation()
        for (path, entry) in result.updates { fileCache[path] = entry }
        pruneCacheIfNeeded()
        summaryCache[key] = result.summary
        return result.summary
    }

    public func scanIfNeeded(
        range: UsageTimeRange = .day,
        ttl: TimeInterval = 60,
        force: Bool = false,
        now: Date = Date()
    ) async throws -> AllProvidersCostSnapshot {
        async let codex = scanProvider(.codex, range: range, ttl: ttl, force: force, now: now)
        async let claude = scanProvider(.claude, range: range, ttl: ttl, force: force, now: now)
        async let antigravity = scanProvider(.antigravity, range: range, ttl: ttl, force: force, now: now)
        let (c, cl, a) = try await (codex, claude, antigravity)
        return AllProvidersCostSnapshot(codex: c, claude: cl, antigravity: a, computedAt: now)
    }

    public func invalidate() {
        summaryCache.removeAll()
        cycleCache.removeAll()
    }

    // MARK: - Custom Cycle Window Scanner

    private static func scanCustomWindow(
        provider: CostProvider,
        home: URL,
        start: TimeInterval,
        end: TimeInterval,
        cache: [String: CachedFile],
        routedOnly: Bool = false
    ) throws -> (usage: CycleWindowUsage, updates: [String: CachedFile]) {
        var updates: [String: CachedFile] = [:]
        var usd: Double = 0
        var totalTokens: Int64 = 0
        var pricedTokens: Int64 = 0
        var unpricedTokens: Int64 = 0
        var requests = 0

        switch provider {
        case .codex:
            let dbPath = home.appendingPathComponent(".codex-usage/usage-index.sqlite").path
            let dbTotals = queryCodexSQLiteTotals(dbPath: dbPath, start: start, end: end)
            if let dbTotals {
                usd += dbTotals.usd
                totalTokens += dbTotals.totalTokens
                pricedTokens += dbTotals.pricedTokens
                unpricedTokens += dbTotals.unpricedTokens
                requests += dbTotals.requests
            }
            let codexHome: URL
            if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
                codexHome = URL(fileURLWithPath: env, isDirectory: true)
            } else {
                codexHome = home.appendingPathComponent(".codex", isDirectory: true)
            }
            let sessionsRoot = codexHome.appendingPathComponent("sessions", isDirectory: true)
            let minOverlayTS = dbTotals?.maxIndexedTimestamp ?? start
            let fileCutoff = dbTotals.map { max(start, $0.maxIndexedTimestamp - 60) } ?? start
            let files = findRecentCodexFiles(sessionsRoot: sessionsRoot.path, cutoff: fileCutoff)
            for (path, stamp) in files {
                try Task.checkCancellation()
                let parsed: [UsageEvent]
                if let hit = cache[path], hit.stamp == stamp {
                    parsed = hit.events
                } else {
                    parsed = parseCodexSession(at: path)
                    updates[path] = CachedFile(stamp: stamp, events: parsed, lastAccessed: end)
                }
                for event in parsed where event.timestamp > minOverlayTS && event.timestamp >= start && event.timestamp <= end + 60 {
                    let tokens = event.uncachedInput + event.cachedInput + event.cacheWrite5m + event.cacheWrite1h + event.output
                    requests += 1
                    totalTokens += tokens
                    if let model = event.model, let rates = ratesForModel(model) {
                        usd += (Double(event.uncachedInput) * rates.input + Double(event.cachedInput) * rates.cacheRead + Double(event.output) * rates.output) / 1_000_000.0
                        pricedTokens += tokens
                    } else {
                        unpricedTokens += tokens
                    }
                }
            }

        case .claude:
            let projectsRoot = home.appendingPathComponent(".claude/projects", isDirectory: true)
            let files = findRecentFilesRecursive(root: projectsRoot.path, suffix: ".jsonl", cutoff: start)
            for (path, stamp) in files {
                try Task.checkCancellation()
                let parsed: [UsageEvent]
                if let hit = cache[path], hit.stamp == stamp {
                    parsed = hit.events
                } else {
                    parsed = parseClaudeSession(at: path)
                    updates[path] = CachedFile(stamp: stamp, events: parsed, lastAccessed: end)
                }
                for event in parsed where event.timestamp >= start && event.timestamp <= end + 60 {
                    let tokens = event.uncachedInput + event.cachedInput + event.cacheWrite5m + event.cacheWrite1h + event.output
                    requests += 1
                    totalTokens += tokens
                    if let model = event.model, let rates = ratesForModel(model) {
                        usd += (
                            Double(event.uncachedInput) * rates.input +
                            Double(event.cachedInput) * rates.cacheRead +
                            Double(event.cacheWrite5m) * rates.cacheWrite5m +
                            Double(event.cacheWrite1h) * rates.cacheWrite1h +
                            Double(event.output) * rates.output
                        ) / 1_000_000.0
                        pricedTokens += tokens
                    } else {
                        unpricedTokens += tokens
                    }
                }
            }

        case .antigravity:
            var files: [(path: String, brainRoot: String, stamp: FileStamp)] = []
            for folder in ["antigravity", "antigravity-cli"] {
                try Task.checkCancellation()
                let brainRoot = home.appendingPathComponent(".gemini/\(folder)/brain", isDirectory: true).path
                for (path, stamp) in findRecentAntigravityTranscripts(brainRoot: brainRoot, cutoff: start) {
                    files.append((path: path, brainRoot: brainRoot, stamp: stamp))
                }
            }
            let shouldCache = files.count <= 256
            var timelineCache: [String: AntigravityModelTimeline] = [:]
            for item in files {
                try Task.checkCancellation()
                let parsed: [UsageEvent]
                if let hit = cache[item.path], hit.stamp == item.stamp {
                    parsed = hit.events
                } else {
                    parsed = parseAntigravityTranscriptFast(
                        at: item.path,
                        brainRoot: item.brainRoot,
                        timelineCache: &timelineCache
                    )
                    if shouldCache {
                        updates[item.path] = CachedFile(stamp: item.stamp, events: parsed, lastAccessed: end)
                    }
                }
                for event in parsed where event.timestamp >= start && event.timestamp <= end + 60 {
                    let isThirdParty = isThirdPartyModelInAGY(event.model)
                    if routedOnly ? !isThirdParty : isThirdParty { continue }
                    let tokens = event.uncachedInput + event.cachedInput + event.output
                    requests += 1
                    totalTokens += tokens
                    if let model = event.model, let rates = ratesForModel(model) {
                        usd += (Double(event.uncachedInput) * rates.input + Double(event.cachedInput) * rates.cacheRead + Double(event.output) * rates.output) / 1_000_000.0
                        pricedTokens += tokens
                    } else {
                        unpricedTokens += tokens
                    }
                }
            }
        }

        let usage = CycleWindowUsage(
            provider: provider,
            start: Date(timeIntervalSince1970: start),
            end: Date(timeIntervalSince1970: end),
            usd: usd,
            totalTokens: totalTokens,
            pricedTokens: pricedTokens,
            unpricedTokens: unpricedTokens,
            requests: requests,
            computedAt: Date(timeIntervalSince1970: end)
        )
        return (usage, updates)
    }

    private static func queryCodexSQLiteTotals(
        dbPath: String,
        start: TimeInterval,
        end: TimeInterval
    ) -> (usd: Double, totalTokens: Int64, pricedTokens: Int64, unpricedTokens: Int64, requests: Int, maxIndexedTimestamp: TimeInterval)? {
        guard FileManager.default.isReadableFile(atPath: dbPath) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)

        var maxTS: TimeInterval = 0
        var maxStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(timestamp_ms), 0) FROM events", -1, &maxStmt, nil) == SQLITE_OK,
           let maxStmt {
            defer { sqlite3_finalize(maxStmt) }
            if sqlite3_step(maxStmt) == SQLITE_ROW {
                maxTS = Double(sqlite3_column_int64(maxStmt, 0)) / 1000.0
            }
        } else {
            return nil
        }

        let sql = """
        SELECT
            COUNT(*),
            COALESCE(SUM(total), 0),
            COALESCE(SUM(CASE WHEN cost_available = 1 THEN cost_priced_tokens ELSE 0 END), 0),
            COALESCE(SUM(CASE WHEN cost_available = 1 THEN cost_unpriced_tokens ELSE total END), 0),
            COALESCE(SUM(CASE WHEN cost_available = 1 THEN cost_total ELSE 0 END), 0)
        FROM events
        WHERE timestamp_ms >= ? AND timestamp_ms <= ?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(start * 1000.0))
        sqlite3_bind_int64(stmt, 2, Int64((end + 60) * 1000.0))
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return (
            usd: sqlite3_column_double(stmt, 4),
            totalTokens: sqlite3_column_int64(stmt, 1),
            pricedTokens: sqlite3_column_int64(stmt, 2),
            unpricedTokens: sqlite3_column_int64(stmt, 3),
            requests: Int(sqlite3_column_int64(stmt, 0)),
            maxIndexedTimestamp: maxTS
        )
    }

    private func pruneCacheIfNeeded() {
        guard fileCache.count > maxCachedFiles else { return }
        let sorted = fileCache.sorted { $0.value.lastAccessed > $1.value.lastAccessed }
        fileCache = Dictionary(uniqueKeysWithValues: sorted.prefix(maxCachedFiles * 3 / 4).map { ($0.key, $0.value) })
    }

    // MARK: - Codex (Fast Read-Only SQLite + Incremental Newer JSONL Overlay)

    private static func scanCodex(
        home: URL,
        range: UsageTimeRange,
        cutoff: TimeInterval,
        now: TimeInterval,
        cache: [String: CachedFile]
    ) throws -> (summary: ProviderCostSummary, updates: [String: CachedFile]) {
        let dbPath = home.appendingPathComponent(".codex-usage/usage-index.sqlite").path
        let sqliteResult = queryCodexSQLite(dbPath: dbPath, range: range, cutoff: cutoff, now: now)

        let codexHome: URL
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
            codexHome = URL(fileURLWithPath: env, isDirectory: true)
        } else {
            codexHome = home.appendingPathComponent(".codex", isDirectory: true)
        }
        let sessionsRoot = codexHome.appendingPathComponent("sessions", isDirectory: true)

        // If SQLite exists, only scan session files modified after the DB's latest indexed timestamp!
        let fileCutoff = sqliteResult.map { max(cutoff, $0.maxIndexedTimestamp - 60) } ?? cutoff
        let files = findRecentCodexFiles(sessionsRoot: sessionsRoot.path, cutoff: fileCutoff)

        var overlayEvents: [UsageEvent] = []
        var updates: [String: CachedFile] = [:]
        let minOverlayTimestamp = sqliteResult?.maxIndexedTimestamp ?? cutoff

        for (path, stamp) in files {
            try Task.checkCancellation()
            let parsed: [UsageEvent]
            if let hit = cache[path], hit.stamp == stamp {
                parsed = hit.events
            } else {
                parsed = parseCodexSession(at: path)
                updates[path] = CachedFile(stamp: stamp, events: parsed, lastAccessed: now)
            }
            for event in parsed where event.timestamp > minOverlayTimestamp && event.timestamp >= cutoff && event.timestamp <= now + 60 {
                overlayEvents.append(event)
            }
        }

        if let db = sqliteResult {
            let effectiveCutoff = db.effectiveCutoff
            let merged = mergeCodexSQLite(
                db,
                withOverlay: overlayEvents,
                range: range,
                cutoff: effectiveCutoff,
                now: now,
                periodStart: db.earliestEventTimestamp
            )
            return (merged, updates)
        }
        let effectiveCutoff: TimeInterval
        let firstTS = overlayEvents.map(\.timestamp).min()
        if range == .all {
            effectiveCutoff = alignStartForAllRange(earliest: firstTS, now: now)
        } else {
            effectiveCutoff = cutoff
        }
        return (
            aggregate(
                provider: .codex,
                range: range,
                events: overlayEvents,
                cutoff: effectiveCutoff,
                now: now,
                earliestEventTimestamp: firstTS
            ),
            updates
        )
    }

    private struct SQLiteCodexAggregate {
        var usd: Double = 0
        var totalTokens: Int64 = 0
        var inputTokens: Int64 = 0
        var cachedTokens: Int64 = 0
        var outputTokens: Int64 = 0
        var pricedTokens: Int64 = 0
        var unpricedTokens: Int64 = 0
        var requests: Int = 0
        var bucketUSD: [Double]
        var bucketTokens: [Int64]
        var bucketRequests: [Int]
        var modelTotals: [String: (usd: Double, tokens: Int64)] = [:]
        var maxIndexedTimestamp: TimeInterval = 0
        var earliestEventTimestamp: TimeInterval?
        var effectiveCutoff: TimeInterval = 0
    }

    private static func queryCodexSQLite(
        dbPath: String,
        range: UsageTimeRange,
        cutoff: TimeInterval,
        now: TimeInterval
    ) -> SQLiteCodexAggregate? {
        guard FileManager.default.isReadableFile(atPath: dbPath) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)

        var agg = SQLiteCodexAggregate(
            bucketUSD: Array(repeating: 0, count: range.bucketCount),
            bucketTokens: Array(repeating: 0, count: range.bucketCount),
            bucketRequests: Array(repeating: 0, count: range.bucketCount)
        )

        // 1. Check earliest + latest timestamps indexed in DB
        var boundsStmt: OpaquePointer?
        var minTS: TimeInterval?
        if sqlite3_prepare_v2(
            db,
            "SELECT COALESCE(MIN(timestamp_ms), 0), COALESCE(MAX(timestamp_ms), 0) FROM events",
            -1,
            &boundsStmt,
            nil
        ) == SQLITE_OK, let boundsStmt {
            defer { sqlite3_finalize(boundsStmt) }
            if sqlite3_step(boundsStmt) == SQLITE_ROW {
                let rawMin = sqlite3_column_int64(boundsStmt, 0)
                let rawMax = sqlite3_column_int64(boundsStmt, 1)
                if rawMin > 0 { minTS = Double(rawMin) / 1000.0 }
                agg.maxIndexedTimestamp = Double(rawMax) / 1000.0
            }
        } else {
            return nil
        }

        let effectiveCutoff: TimeInterval
        if range == .all {
            effectiveCutoff = alignStartForAllRange(earliest: minTS, now: now)
            agg.earliestEventTimestamp = minTS
        } else {
            effectiveCutoff = cutoff
            agg.earliestEventTimestamp = cutoff > 0 ? cutoff : nil
        }
        agg.effectiveCutoff = effectiveCutoff

        let span = max(60.0, now - effectiveCutoff)
        let cutoffMs = Int64(effectiveCutoff * 1000.0)
        let nowMs = Int64((now + 60) * 1000.0)
        let bucketDurationMs = max(1, Int64((span / Double(range.bucketCount)) * 1000.0))

        // 2. Totals + bucket breakdown in a single fast indexed scan
        let bucketSQL = """
        SELECT
            CAST((timestamp_ms - ?) / ? AS INTEGER) AS bucket_idx,
            COUNT(*),
            COALESCE(SUM(total), 0),
            COALESCE(SUM(MAX(0, input - cached)), 0),
            COALESCE(SUM(cached), 0),
            COALESCE(SUM(output), 0),
            COALESCE(SUM(CASE WHEN cost_available = 1 THEN cost_priced_tokens ELSE 0 END), 0),
            COALESCE(SUM(CASE WHEN cost_available = 1 THEN cost_unpriced_tokens ELSE total END), 0),
            COALESCE(SUM(CASE WHEN cost_available = 1 THEN cost_total ELSE 0 END), 0)
        FROM events
        WHERE timestamp_ms >= ? AND timestamp_ms <= ?
        GROUP BY bucket_idx
        """
        var bucketStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, bucketSQL, -1, &bucketStmt, nil) == SQLITE_OK, let bucketStmt {
            defer { sqlite3_finalize(bucketStmt) }
            sqlite3_bind_int64(bucketStmt, 1, cutoffMs)
            sqlite3_bind_int64(bucketStmt, 2, bucketDurationMs)
            sqlite3_bind_int64(bucketStmt, 3, cutoffMs)
            sqlite3_bind_int64(bucketStmt, 4, nowMs)
            while sqlite3_step(bucketStmt) == SQLITE_ROW {
                let rawIdx = Int(sqlite3_column_int64(bucketStmt, 0))
                let idx = max(0, min(range.bucketCount - 1, rawIdx))
                let reqs = Int(sqlite3_column_int64(bucketStmt, 1))
                let total = sqlite3_column_int64(bucketStmt, 2)
                let uncachedIn = sqlite3_column_int64(bucketStmt, 3)
                let cached = sqlite3_column_int64(bucketStmt, 4)
                let output = sqlite3_column_int64(bucketStmt, 5)
                let priced = sqlite3_column_int64(bucketStmt, 6)
                let unpriced = sqlite3_column_int64(bucketStmt, 7)
                let cost = sqlite3_column_double(bucketStmt, 8)

                agg.requests += reqs
                agg.totalTokens += total
                agg.inputTokens += uncachedIn
                agg.cachedTokens += cached
                agg.outputTokens += output
                agg.pricedTokens += priced
                agg.unpricedTokens += unpriced
                agg.usd += cost
                agg.bucketUSD[idx] += cost
                agg.bucketTokens[idx] += total
                agg.bucketRequests[idx] += reqs
            }
        }

        // 3. Top models breakdown
        let modelSQL = """
        SELECT model, COALESCE(SUM(total), 0), COALESCE(SUM(CASE WHEN cost_available = 1 THEN cost_total ELSE 0 END), 0)
        FROM events
        WHERE timestamp_ms >= ? AND timestamp_ms <= ? AND model != ''
        GROUP BY model
        """
        var modelStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, modelSQL, -1, &modelStmt, nil) == SQLITE_OK, let modelStmt {
            defer { sqlite3_finalize(modelStmt) }
            sqlite3_bind_int64(modelStmt, 1, cutoffMs)
            sqlite3_bind_int64(modelStmt, 2, nowMs)
            while sqlite3_step(modelStmt) == SQLITE_ROW {
                guard let cName = sqlite3_column_text(modelStmt, 0) else { continue }
                let name = String(cString: cName)
                let tokens = sqlite3_column_int64(modelStmt, 1)
                let cost = sqlite3_column_double(modelStmt, 2)
                agg.modelTotals[name] = (cost, tokens)
            }
        }

        return agg
    }

    private static func mergeCodexSQLite(
        _ base: SQLiteCodexAggregate,
        withOverlay events: [UsageEvent],
        range: UsageTimeRange,
        cutoff: TimeInterval,
        now: TimeInterval,
        periodStart: TimeInterval? = nil
    ) -> ProviderCostSummary {
        var agg = base
        let span = max(60.0, now - cutoff)
        let bucketDuration = span / Double(range.bucketCount)

        var earliestOverlay: TimeInterval?
        for event in events {
            if earliestOverlay == nil || event.timestamp < earliestOverlay! {
                earliestOverlay = event.timestamp
            }
            let tokens = event.uncachedInput + event.cachedInput + event.cacheWrite5m + event.cacheWrite1h + event.output
            let rawIdx = Int((event.timestamp - cutoff) / bucketDuration)
            let idx = max(0, min(range.bucketCount - 1, rawIdx))
            agg.requests += 1
            agg.totalTokens += tokens
            agg.inputTokens += event.uncachedInput + event.cacheWrite5m + event.cacheWrite1h
            agg.cachedTokens += event.cachedInput
            agg.outputTokens += event.output
            agg.bucketTokens[idx] += tokens
            agg.bucketRequests[idx] += 1

            let cost: Double
            if let model = event.model, let rates = ratesForModel(model) {
                cost = (
                    Double(event.uncachedInput) * rates.input +
                    Double(event.cachedInput) * rates.cacheRead +
                    Double(event.output) * rates.output
                ) / 1_000_000.0
                agg.usd += cost
                agg.pricedTokens += tokens
                agg.bucketUSD[idx] += cost
                let prev = agg.modelTotals[model] ?? (0, 0)
                agg.modelTotals[model] = (prev.usd + cost, prev.tokens + tokens)
            } else {
                agg.unpricedTokens += tokens
            }
        }

        let labels = bucketLabels(range: range, cutoff: cutoff, now: now)
        let buckets = (0..<range.bucketCount).map {
            UsageChartBucket(
                label: labels[$0].short,
                rangeLabel: labels[$0].full,
                usd: agg.bucketUSD[$0],
                tokens: agg.bucketTokens[$0],
                requests: agg.bucketRequests[$0]
            )
        }
        let topModels = agg.modelTotals
            .map { ModelUsageShare(name: $0.key, usd: $0.value.usd, tokens: $0.value.tokens) }
            .sorted { lhs, rhs in lhs.usd != rhs.usd ? lhs.usd > rhs.usd : lhs.tokens > rhs.tokens }
            .prefix(20)
        let resolvedStart = periodStart ?? earliestOverlay ?? cutoff

        return ProviderCostSummary(
            provider: .codex,
            range: range,
            usd: agg.usd,
            totalTokens: agg.totalTokens,
            inputTokens: agg.inputTokens,
            cachedTokens: agg.cachedTokens,
            outputTokens: agg.outputTokens,
            pricedTokens: agg.pricedTokens,
            unpricedTokens: agg.unpricedTokens,
            requests: agg.requests,
            buckets: buckets,
            topModels: Array(topModels),
            periodStart: Date(timeIntervalSince1970: resolvedStart),
            periodEnd: Date(timeIntervalSince1970: now),
            computedAt: Date(timeIntervalSince1970: now)
        )
    }

    /// Walks `~/.codex/sessions/YYYY/MM/DD` selectively so we don't stat 10,000 old files when DB is fresh.
    private static func findRecentCodexFiles(sessionsRoot: String, cutoff: TimeInterval) -> [(String, FileStamp)] {
        let fm = FileManager.default
        let cal = Calendar.autoupdatingCurrent
        let cutoffDay = cal.startOfDay(for: Date(timeIntervalSince1970: cutoff))
        let cutoffComps = cal.dateComponents([.year, .month, .day], from: cutoffDay)
        let minYear = (cutoffComps.year ?? 2025) - 1

        var results: [(String, FileStamp)] = []
        guard let years = try? fm.contentsOfDirectory(atPath: sessionsRoot) else { return [] }
        for yearName in years {
            let fullYear = sessionsRoot + "/" + yearName
            if yearName.hasSuffix(".jsonl") {
                if let stamp = recentStamp(fullYear, cutoff: cutoff) { results.append((fullYear, stamp)) }
                continue
            }
            guard let year = Int(yearName), year >= minYear else { continue }
            guard let months = try? fm.contentsOfDirectory(atPath: fullYear) else { continue }
            for monthName in months {
                guard let month = Int(monthName) else { continue }
                let fullMonth = fullYear + "/" + monthName
                guard let days = try? fm.contentsOfDirectory(atPath: fullMonth) else { continue }
                for dayName in days {
                    guard let day = Int(dayName) else { continue }
                    // Include directories from cutoffDay - 7 days onward (catches recently resumed sessions).
                    if let dirDate = cal.date(from: DateComponents(year: year, month: month, day: day)),
                       dirDate < cutoffDay.addingTimeInterval(-7 * 86_400) {
                        continue
                    }
                    let fullDay = fullMonth + "/" + dayName
                    collectRecentJSONLInDir(fullDay, cutoff: cutoff, into: &results)
                }
            }
        }
        return results
    }

    private static func recentStamp(_ path: String, cutoff: TimeInterval) -> FileStamp? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000
        return mtime >= cutoff ? FileStamp(mtime: mtime, size: Int64(st.st_size)) : nil
    }

    private static func collectRecentJSONLInDir(_ directory: String, cutoff: TimeInterval, into results: inout [(String, FileStamp)]) {
        guard let dir = opendir(directory) else { return }
        defer { closedir(dir) }
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { String(cString: $0) }
            }
            guard name.hasSuffix(".jsonl") else { continue }
            let fullPath = directory + "/" + name
            if let stamp = recentStamp(fullPath, cutoff: cutoff) {
                results.append((fullPath, stamp))
            }
        }
    }

    // MARK: - Claude (`~/.claude/projects/**/*.jsonl`)

    private static func scanClaude(
        home: URL,
        range: UsageTimeRange,
        cutoff: TimeInterval,
        now: TimeInterval,
        cache: [String: CachedFile]
    ) throws -> (summary: ProviderCostSummary, updates: [String: CachedFile]) {
        let projectsRoot = home.appendingPathComponent(".claude/projects", isDirectory: true)
        let files = findRecentFilesRecursive(root: projectsRoot.path, suffix: ".jsonl", cutoff: cutoff)
        var events: [UsageEvent] = []
        var updates: [String: CachedFile] = [:]
        var firstTS: TimeInterval?
        for (path, stamp) in files {
            try Task.checkCancellation()
            let parsed: [UsageEvent]
            if let hit = cache[path], hit.stamp == stamp {
                parsed = hit.events
            } else {
                parsed = parseClaudeSession(at: path)
                updates[path] = CachedFile(stamp: stamp, events: parsed, lastAccessed: now)
            }
            for event in parsed where event.timestamp >= cutoff && event.timestamp <= now + 60 {
                events.append(event)
                if firstTS == nil || event.timestamp < firstTS! { firstTS = event.timestamp }
            }
        }
        let effectiveCutoff = range == .all ? alignStartForAllRange(earliest: firstTS, now: now) : cutoff
        return (
            aggregate(
                provider: .claude,
                range: range,
                events: events,
                cutoff: effectiveCutoff,
                now: now,
                earliestEventTimestamp: firstTS
            ),
            updates
        )
    }

    // MARK: - Antigravity (`~/.gemini/antigravity{,-cli}/brain/*/.system_generated/logs/transcript.jsonl`)

    private static func scanAntigravity(
        home: URL,
        range: UsageTimeRange,
        cutoff: TimeInterval,
        now: TimeInterval,
        cache: [String: CachedFile]
    ) throws -> (summary: ProviderCostSummary, updates: [String: CachedFile]) {
        var files: [(path: String, brainRoot: String, stamp: FileStamp)] = []
        for folder in ["antigravity", "antigravity-cli"] {
            try Task.checkCancellation()
            let brainRoot = home.appendingPathComponent(".gemini/\(folder)/brain", isDirectory: true).path
            for (path, stamp) in findRecentAntigravityTranscripts(brainRoot: brainRoot, cutoff: cutoff) {
                files.append((path: path, brainRoot: brainRoot, stamp: stamp))
            }
        }
        var events: [UsageEvent] = []
        var routedEvents: [UsageEvent] = []
        var updates: [String: CachedFile] = [:]
        var timelineCache: [String: AntigravityModelTimeline] = [:]
        // Keep cache bounded cleanly when there are thousands of CLI transcripts.
        let shouldCacheUpdates = files.count <= 256
        var firstTS: TimeInterval?
        var firstRoutedTS: TimeInterval?
        for item in files {
            try Task.checkCancellation()
            let parsed: [UsageEvent]
            if let hit = cache[item.path], hit.stamp == item.stamp {
                parsed = hit.events
            } else {
                parsed = parseAntigravityTranscriptFast(
                    at: item.path,
                    brainRoot: item.brainRoot,
                    timelineCache: &timelineCache
                )
                if shouldCacheUpdates {
                    updates[item.path] = CachedFile(stamp: item.stamp, events: parsed, lastAccessed: now)
                }
            }
            for event in parsed where event.timestamp >= cutoff && event.timestamp <= now + 60 {
                if isThirdPartyModelInAGY(event.model) {
                    routedEvents.append(event)
                    if firstRoutedTS == nil || event.timestamp < firstRoutedTS! { firstRoutedTS = event.timestamp }
                    continue
                }
                events.append(event)
                if firstTS == nil || event.timestamp < firstTS! { firstTS = event.timestamp }
            }
        }
        let earliestForAll = firstTS ?? firstRoutedTS
        let effectiveCutoff = range == .all ? alignStartForAllRange(earliest: earliestForAll, now: now) : cutoff
        let routedSummary: RoutedModelUsageSummary?
        if routedEvents.isEmpty {
            routedSummary = nil
        } else {
            let agg = aggregate(
                provider: .antigravity,
                range: range,
                events: routedEvents,
                cutoff: effectiveCutoff,
                now: now,
                earliestEventTimestamp: firstRoutedTS
            )
            routedSummary = RoutedModelUsageSummary(
                label: routedModelLabel(for: routedEvents),
                usd: agg.usd,
                totalTokens: agg.totalTokens,
                inputTokens: agg.inputTokens,
                cachedTokens: agg.cachedTokens,
                outputTokens: agg.outputTokens,
                pricedTokens: agg.pricedTokens,
                unpricedTokens: agg.unpricedTokens,
                requests: agg.requests,
                buckets: agg.buckets,
                topModels: agg.topModels
            )
        }
        return (
            aggregate(
                provider: .antigravity,
                range: range,
                events: events,
                cutoff: effectiveCutoff,
                now: now,
                earliestEventTimestamp: firstTS,
                routedUsage: routedSummary
            ),
            updates
        )
    }

    private static func routedModelLabel(for events: [UsageEvent]) -> String {
        let models = events.compactMap { $0.model?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !models.isEmpty else { return "Opus" }
        if models.allSatisfy({ $0.contains("opus") }) {
            return "Opus"
        }
        let claudeOnly = models.allSatisfy {
            $0.hasPrefix("claude") || $0.contains("opus") || $0.contains("sonnet") || $0.contains("haiku") || $0.contains("fable")
        }
        if claudeOnly {
            return models.contains(where: { $0.contains("opus") }) ? "Opus / Claude" : "Claude"
        }
        return models.contains(where: { $0.contains("opus") }) ? "Opus / 第三方" : "第三方模型"
    }

    /// Excludes third-party models (Claude / Opus / Sonnet / GPT) routed inside Antigravity
    /// so AGY usage and cost exclusively reflect AGY's own Gemini models.
    private static func isThirdPartyModelInAGY(_ model: String?) -> Bool {
        guard let lower = model?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !lower.isEmpty else { return false }
        if lower.hasPrefix("gemini") { return false }
        return lower.hasPrefix("claude")
            || lower.contains("opus")
            || lower.contains("sonnet")
            || lower.contains("haiku")
            || lower.contains("fable")
            || lower.hasPrefix("gpt")
            || lower.hasPrefix("openai")
    }

    // MARK: - Fast POSIX Directory Scanners

    private static func findRecentFilesRecursive(
        root: String,
        suffix: String,
        cutoff: TimeInterval,
        maxDepth: Int = 6
    ) -> [(String, FileStamp)] {
        var results: [(String, FileStamp)] = []
        func walk(_ directory: String, depth: Int) {
            guard depth <= maxDepth, let dir = opendir(directory) else { return }
            defer { closedir(dir) }
            while let entry = readdir(dir) {
                let name = withUnsafePointer(to: entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                let fullPath = directory + "/" + name
                let dtype = Int32(entry.pointee.d_type)
                if dtype == DT_DIR {
                    walk(fullPath, depth: depth + 1)
                } else if dtype == DT_REG {
                    guard name.hasSuffix(suffix) else { continue }
                    if let stamp = recentStamp(fullPath, cutoff: cutoff) { results.append((fullPath, stamp)) }
                } else if dtype == DT_UNKNOWN {
                    var st = stat()
                    guard lstat(fullPath, &st) == 0 else { continue }
                    let mode = st.st_mode & S_IFMT
                    if mode == S_IFDIR {
                        walk(fullPath, depth: depth + 1)
                    } else if mode == S_IFREG, name.hasSuffix(suffix) {
                        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000
                        if mtime >= cutoff {
                            results.append((fullPath, FileStamp(mtime: mtime, size: Int64(st.st_size))))
                        }
                    }
                }
            }
        }
        walk(root, depth: 0)
        return results
    }

    private static func findRecentAntigravityTranscripts(
        brainRoot: String,
        cutoff: TimeInterval
    ) -> [(String, FileStamp)] {
        guard let dir = opendir(brainRoot) else { return [] }
        defer { closedir(dir) }
        var results: [(String, FileStamp)] = []
        while let entry = readdir(dir) {
            let dtype = Int32(entry.pointee.d_type)
            guard dtype == DT_DIR || dtype == DT_UNKNOWN else { continue }
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            let transcript = brainRoot + "/" + name + "/.system_generated/logs/transcript.jsonl"
            if let stamp = recentStamp(transcript, cutoff: cutoff) {
                results.append((transcript, stamp))
            }
        }
        return results
    }

    // MARK: - Low-Allocation POSIX Line Reader

    private static func containsBytes(_ buffer: UnsafeRawBufferPointer, needle: [UInt8]) -> Bool {
        guard let base = buffer.baseAddress, buffer.count >= needle.count else { return false }
        return needle.withUnsafeBytes { nBuf in
            guard let nBase = nBuf.baseAddress else { return false }
            return memmem(base, buffer.count, nBase, needle.count) != nil
        }
    }

    private static func forEachMatchingLine(
        at path: String,
        needles: [[UInt8]],
        maxLineBytes: Int = 8_388_608,
        body: (UnsafeRawBufferPointer) -> Void
    ) {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { close(fd) }

        let readSize = 131_072
        let readBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: readSize)
        defer { readBuf.deallocate() }

        var pending = Data()
        pending.reserveCapacity(65_536)
        var skippingOversized = false

        func emit(_ ptr: UnsafeRawPointer, count: Int) {
            guard count > 0 else { return }
            let raw = UnsafeRawBufferPointer(start: ptr, count: count)
            for needle in needles {
                if containsBytes(raw, needle: needle) {
                    body(raw)
                    return
                }
            }
        }

        while true {
            let n = Darwin.read(fd, readBuf, readSize)
            if n <= 0 { break }
            var offset = 0
            while offset < n {
                let remaining = n - offset
                let startPtr = readBuf.advanced(by: offset)
                if let nlRaw = memchr(startPtr, 0x0A, remaining) {
                    let lineLen = nlRaw.assumingMemoryBound(to: UInt8.self) - startPtr
                    if !skippingOversized {
                        if pending.isEmpty {
                            emit(startPtr, count: lineLen)
                        } else if pending.count + lineLen <= maxLineBytes {
                            pending.append(startPtr, count: lineLen)
                            pending.withUnsafeBytes { raw in
                                if let base = raw.baseAddress { emit(base, count: raw.count) }
                            }
                        }
                    }
                    pending.removeAll(keepingCapacity: true)
                    skippingOversized = false
                    offset += lineLen + 1
                } else {
                    if !skippingOversized {
                        if pending.count + remaining <= maxLineBytes {
                            pending.append(startPtr, count: remaining)
                        } else {
                            pending.removeAll(keepingCapacity: true)
                            skippingOversized = true
                        }
                    }
                    break
                }
            }
        }
        if !skippingOversized && !pending.isEmpty {
            pending.withUnsafeBytes { raw in
                if let base = raw.baseAddress { emit(base, count: raw.count) }
            }
        }
    }

    // MARK: - Minimal Decodable Schemas

    private struct CodexRow: Decodable {
        let timestamp: String?
        let type: String?
        let payload: Payload?

        struct Payload: Decodable {
            let type: String?
            let model: String?
            let info: Info?
        }

        struct Info: Decodable {
            let total_token_usage: Usage?
            let last_token_usage: Usage?
        }

        struct Usage: Decodable {
            let input_tokens: Int64?
            let cached_input_tokens: Int64?
            let output_tokens: Int64?
        }
    }

    private struct ClaudeRow: Decodable {
        let timestamp: String?
        let message: Message?

        struct Message: Decodable {
            let id: String?
            let model: String?
            let usage: Usage?
        }

        struct Usage: Decodable {
            let input_tokens: Int64?
            let cache_read_input_tokens: Int64?
            let cache_creation_input_tokens: Int64?
            let output_tokens: Int64?
            let cache_creation: CacheCreation?
        }

        struct CacheCreation: Decodable {
            let ephemeral_5m_input_tokens: Int64?
            let ephemeral_1h_input_tokens: Int64?
        }
    }

    private static let codexTurnBytes = Array("\"turn_context\"".utf8)
    private static let codexTokenBytes = Array("\"token_count\"".utf8)
    private static let claudeUsageBytes = Array("\"usage\"".utf8)
    private static let agyPlannerBytes = Array("\"PLANNER_RESPONSE\"".utf8)
    private static let agyUserInputBytes = Array("\"USER_INPUT\"".utf8)
    private static let agySystemMessageBytes = Array("\"SYSTEM_MESSAGE\"".utf8)
    private static let agySettingsChangeBytes = Array("<USER_SETTINGS_CHANGE>".utf8)
    private static let agyModelSelBytes = Array("Model Selection` from ".utf8)
    private static let agyToSepBytes = Array(" to ".utf8)
    private static let agySenderBytes = Array("sender=".utf8)
    private static let agyDoneBytes = Array("\"DONE\"".utf8)
    private static let agyInputKey = Array("\"input_tokens\":".utf8)
    private static let agyCacheKey = Array("\"cache_read_tokens\":".utf8)
    private static let agyOutputKey = Array("\"output_tokens\":".utf8)
    private static let agyStepKey = Array("\"step_index\":".utf8)
    private static let agyCreatedKey = Array("\"created_at\":".utf8)
    private static let agyModelKey = Array("\"model\":".utf8)
    private static let agyContentKey = Array("\"content\":".utf8)
    private static let agyThinkingKey = Array("\"thinking\":".utf8)
    private static let agyToolCallsKey = Array("\"tool_calls\":".utf8)

    private struct AntigravityModelTimeline {
        let parentID: String?
        let entries: [(timestamp: TimeInterval, model: String)]
    }

    private static func parseCodexSession(at path: String) -> [UsageEvent] {
        let decoder = JSONDecoder()
        var events: [UsageEvent] = []
        var currentModel: String?
        var prevInput: Int64 = 0
        var prevCached: Int64 = 0
        var prevOutput: Int64 = 0
        var hasPrevious = false

        forEachMatchingLine(at: path, needles: [codexTurnBytes, codexTokenBytes]) { raw in
            guard let base = raw.baseAddress else { return }
            let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none)
            guard let row = try? decoder.decode(CodexRow.self, from: line),
                  let payload = row.payload else { return }

            if row.type == "turn_context" {
                if let model = payload.model, !model.isEmpty { currentModel = model }
                return
            }
            guard row.type == "event_msg", payload.type == "token_count", let info = payload.info else { return }

            let total = info.total_token_usage
            let last = info.last_token_usage

            let cumIn = max(0, total?.input_tokens ?? 0)
            let cumCached = max(0, total?.cached_input_tokens ?? 0)
            let cumOut = max(0, total?.output_tokens ?? 0)

            let deltaIn: Int64
            let deltaCached: Int64
            let deltaOut: Int64
            if total != nil {
                if hasPrevious {
                    deltaIn = max(0, cumIn - prevInput)
                    deltaCached = max(0, cumCached - prevCached)
                    deltaOut = max(0, cumOut - prevOutput)
                } else {
                    deltaIn = last != nil ? max(0, last?.input_tokens ?? 0) : cumIn
                    deltaCached = last != nil ? max(0, last?.cached_input_tokens ?? 0) : cumCached
                    deltaOut = last != nil ? max(0, last?.output_tokens ?? 0) : cumOut
                }
                prevInput = cumIn
                prevCached = cumCached
                prevOutput = cumOut
                hasPrevious = true
            } else if let last {
                deltaIn = max(0, last.input_tokens ?? 0)
                deltaCached = max(0, last.cached_input_tokens ?? 0)
                deltaOut = max(0, last.output_tokens ?? 0)
            } else {
                return
            }

            guard deltaIn > 0 || deltaOut > 0 else { return }
            let reqIn = last != nil ? max(0, last?.input_tokens ?? 0) : deltaIn
            let reqCached = min(reqIn, last != nil ? max(0, last?.cached_input_tokens ?? 0) : deltaCached)
            let reqUncached = max(0, reqIn - reqCached)
            let reqOut = last != nil ? max(0, last?.output_tokens ?? 0) : deltaOut

            guard let tsString = row.timestamp,
                  let ts = QuotaFormatters.parseISO8601(tsString)?.timeIntervalSince1970 else { return }

            events.append(UsageEvent(
                timestamp: ts,
                model: currentModel,
                uncachedInput: reqUncached,
                cachedInput: reqCached,
                output: reqOut
            ))
        }
        return events
    }

    private static func parseClaudeSession(at path: String) -> [UsageEvent] {
        let decoder = JSONDecoder()
        var byMessageID: [String: UsageEvent] = [:]
        var anonymous: [UsageEvent] = []

        forEachMatchingLine(at: path, needles: [claudeUsageBytes]) { raw in
            guard let base = raw.baseAddress else { return }
            let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none)
            guard let row = try? decoder.decode(ClaudeRow.self, from: line),
                  let message = row.message,
                  let usage = message.usage else { return }

            let model = message.model?.trimmingCharacters(in: .whitespacesAndNewlines)
            if model == "<synthetic>" { return }

            let input = max(0, usage.input_tokens ?? 0)
            let cacheRead = max(0, usage.cache_read_input_tokens ?? 0)
            let output = max(0, usage.output_tokens ?? 0)
            let cacheCreationTotal = max(0, usage.cache_creation_input_tokens ?? 0)
            let cw1h = max(0, usage.cache_creation?.ephemeral_1h_input_tokens ?? 0)
            let cw5m: Int64 = usage.cache_creation != nil
                ? max(0, usage.cache_creation?.ephemeral_5m_input_tokens ?? 0)
                : cacheCreationTotal
            let effectiveCw5m = (cw5m + cw1h == 0 && cacheCreationTotal > 0) ? cacheCreationTotal : cw5m

            guard input > 0 || cacheRead > 0 || effectiveCw5m > 0 || cw1h > 0 || output > 0 else { return }
            guard let tsString = row.timestamp,
                  let ts = QuotaFormatters.parseISO8601(tsString)?.timeIntervalSince1970 else { return }

            let event = UsageEvent(
                timestamp: ts,
                model: (model?.isEmpty == false) ? model : nil,
                uncachedInput: input,
                cachedInput: cacheRead,
                cacheWrite5m: effectiveCw5m,
                cacheWrite1h: cw1h,
                output: output
            )
            if let messageID = message.id, !messageID.isEmpty {
                if let existing = byMessageID[messageID] {
                    if event.output >= existing.output { byMessageID[messageID] = event }
                } else {
                    byMessageID[messageID] = event
                }
            } else {
                anonymous.append(event)
            }
        }
        return Array(byMessageID.values) + anonymous
    }

    /// Zero-JSONDecoder fast scalar extractor for Antigravity transcripts (10x faster across thousands of files).
    /// Supports both explicit `"model"` fields (antigravity-cli) and `<USER_SETTINGS_CHANGE>` / parent subagent
    /// model inheritance used by Antigravity Desktop IDE transcripts.
    private static func parseAntigravityTranscriptFast(
        at path: String,
        brainRoot: String,
        timelineCache: inout [String: AntigravityModelTimeline]
    ) -> [UsageEvent] {
        var byStep: [Int: UsageEvent] = [:]
        var currentModel: String?
        var timelineEntries: [(timestamp: TimeInterval, model: String)] = []
        var parentID: String?

        forEachMatchingLine(at: path, needles: [agyPlannerBytes, agyModelSelBytes, agySenderBytes]) { raw in
            let header = antigravityHeaderPrefix(raw)

            if containsBytes(header, needle: agyUserInputBytes),
               containsBytes(raw, needle: agySettingsChangeBytes),
               let selected = extractAntigravityModelSelection(from: raw) {
                currentModel = selected
                let ts = extractString(header, key: agyCreatedKey)
                    .flatMap { QuotaFormatters.parseISO8601($0)?.timeIntervalSince1970 } ?? 0
                timelineEntries.append((timestamp: ts, model: selected))
                return
            }

            if parentID == nil,
               containsBytes(header, needle: agySystemMessageBytes),
               let sender = extractAntigravitySenderUUID(from: raw) {
                parentID = sender
                return
            }

            guard containsBytes(header, needle: agyPlannerBytes),
                  containsBytes(header, needle: agyDoneBytes),
                  let step = extractInt64(header, key: agyStepKey),
                  let input = extractInt64(header, key: agyInputKey),
                  let cacheRead = extractInt64(header, key: agyCacheKey),
                  let output = extractInt64(header, key: agyOutputKey),
                  input >= 0, cacheRead >= 0, output >= 0, (input + cacheRead + output) > 0,
                  let tsStr = extractString(header, key: agyCreatedKey),
                  let ts = QuotaFormatters.parseISO8601(tsStr)?.timeIntervalSince1970 else { return }

            let rawModel = extractString(header, key: agyModelKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedModel = (rawModel?.isEmpty == false) ? rawModel : currentModel
            if let resolvedModel, timelineEntries.last?.model != resolvedModel {
                timelineEntries.append((timestamp: ts, model: resolvedModel))
            }
            byStep[Int(step)] = UsageEvent(
                timestamp: ts,
                model: resolvedModel,
                uncachedInput: input,
                cachedInput: cacheRead,
                output: output
            )
        }

        timelineCache[path] = AntigravityModelTimeline(parentID: parentID, entries: timelineEntries)

        var events = Array(byStep.values)
        if let parentID, events.contains(where: { $0.model == nil }) {
            for idx in events.indices where events[idx].model == nil {
                if let inherited = resolveParentAntigravityModel(
                    parentID: parentID,
                    at: events[idx].timestamp,
                    brainRoot: brainRoot,
                    timelineCache: &timelineCache,
                    depth: 0
                ) {
                    let e = events[idx]
                    events[idx] = UsageEvent(
                        timestamp: e.timestamp,
                        model: inherited,
                        uncachedInput: e.uncachedInput,
                        cachedInput: e.cachedInput,
                        cacheWrite5m: e.cacheWrite5m,
                        cacheWrite1h: e.cacheWrite1h,
                        output: e.output
                    )
                }
            }
        }
        return events
    }

    private static func resolveParentAntigravityModel(
        parentID: String,
        at timestamp: TimeInterval,
        brainRoot: String,
        timelineCache: inout [String: AntigravityModelTimeline],
        depth: Int
    ) -> String? {
        guard depth < 4 else { return nil }
        let parentPath = brainRoot + "/" + parentID + "/.system_generated/logs/transcript.jsonl"
        let timeline: AntigravityModelTimeline
        if let cached = timelineCache[parentPath] {
            timeline = cached
        } else {
            timeline = scanAntigravityTimelineOnly(at: parentPath)
            timelineCache[parentPath] = timeline
        }
        if !timeline.entries.isEmpty {
            var chosen = timeline.entries[0].model
            for entry in timeline.entries where entry.timestamp <= timestamp + 1 {
                chosen = entry.model
            }
            return chosen
        }
        if let grandParent = timeline.parentID, grandParent != parentID {
            return resolveParentAntigravityModel(
                parentID: grandParent,
                at: timestamp,
                brainRoot: brainRoot,
                timelineCache: &timelineCache,
                depth: depth + 1
            )
        }
        return nil
    }

    private static func scanAntigravityTimelineOnly(at path: String) -> AntigravityModelTimeline {
        var entries: [(timestamp: TimeInterval, model: String)] = []
        var parentID: String?
        forEachMatchingLine(at: path, needles: [agyModelSelBytes, agySenderBytes, agyModelKey]) { raw in
            let header = antigravityHeaderPrefix(raw)
            if containsBytes(header, needle: agyUserInputBytes),
               containsBytes(raw, needle: agySettingsChangeBytes),
               let selected = extractAntigravityModelSelection(from: raw) {
                let ts = extractString(header, key: agyCreatedKey)
                    .flatMap { QuotaFormatters.parseISO8601($0)?.timeIntervalSince1970 } ?? 0
                entries.append((timestamp: ts, model: selected))
                return
            }
            if parentID == nil,
               containsBytes(header, needle: agySystemMessageBytes),
               let sender = extractAntigravitySenderUUID(from: raw) {
                parentID = sender
                return
            }
            if containsBytes(header, needle: agyPlannerBytes),
               let model = extractString(header, key: agyModelKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !model.isEmpty,
               entries.last?.model != model {
                let ts = extractString(header, key: agyCreatedKey)
                    .flatMap { QuotaFormatters.parseISO8601($0)?.timeIntervalSince1970 } ?? 0
                entries.append((timestamp: ts, model: model))
            }
        }
        return AntigravityModelTimeline(parentID: parentID, entries: entries)
    }

    private static func antigravityHeaderPrefix(_ raw: UnsafeRawBufferPointer) -> UnsafeRawBufferPointer {
        guard let base = raw.baseAddress, raw.count > 0 else { return raw }
        var end = raw.count
        for key in [agyContentKey, agyThinkingKey, agyToolCallsKey] {
            if let offset = findIndex(in: raw, needle: key), offset < end {
                end = offset
            }
        }
        return UnsafeRawBufferPointer(start: base, count: end)
    }

    private static func findIndex(in raw: UnsafeRawBufferPointer, needle: [UInt8], from startOffset: Int = 0) -> Int? {
        guard let base = raw.baseAddress, startOffset >= 0, raw.count - startOffset >= needle.count else { return nil }
        return needle.withUnsafeBytes { nBuf in
            guard let nBase = nBuf.baseAddress,
                  let hit = memmem(base.advanced(by: startOffset), raw.count - startOffset, nBase, needle.count) else { return nil }
            return UnsafeRawPointer(hit) - base
        }
    }

    /// Parses `"The user changed setting \`Model Selection\` from ... to <Model Name>."` inside `<USER_SETTINGS_CHANGE>`.
    private static func extractAntigravityModelSelection(from raw: UnsafeRawBufferPointer) -> String? {
        guard let base = raw.baseAddress,
              let tagPos = findIndex(in: raw, needle: agySettingsChangeBytes) else { return nil }
        var searchFrom = tagPos + agySettingsChangeBytes.count
        var lastSelPos: Int?
        while let pos = findIndex(in: raw, needle: agyModelSelBytes, from: searchFrom) {
            lastSelPos = pos
            searchFrom = pos + agyModelSelBytes.count
        }
        guard let selPos = lastSelPos,
              let toPos = findIndex(in: raw, needle: agyToSepBytes, from: selPos + agyModelSelBytes.count) else {
            return nil
        }
        let start = toPos + agyToSepBytes.count
        var end = start
        while end < raw.count {
            let b = raw[end]
            // Stop at JSON string end `"`, escaped newline `\n`, XML tag `<`, or sentence period `. `
            if b == 0x22 || b == 0x3C || b == 0x0A || b == 0x0D { break }
            if b == 0x5C { break } // backslash escape like \n
            if b == 0x2E { // '.'
                let next = end + 1 < raw.count ? raw[end + 1] : 0
                if next == 0x20 || next == 0x5C || next == 0x3C || next == 0x22 || next == 0 {
                    break
                }
            }
            end += 1
        }
        guard end > start else { return nil }
        let slice = UnsafeBufferPointer(start: base.advanced(by: start).assumingMemoryBound(to: UInt8.self), count: end - start)
        return normalizeAntigravityModelName(String(decoding: slice, as: UTF8.self))
    }

    private static func normalizeAntigravityModelName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "none" else { return nil }
        var slug = trimmed.lowercased()
            .replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: "-")
        if slug.hasPrefix("claude-") {
            slug = slug.replacingOccurrences(of: #"(\d)\.(\d)"#, with: "$1-$2", options: .regularExpression)
        }
        return slug.isEmpty ? nil : slug
    }

    private static func extractAntigravitySenderUUID(from raw: UnsafeRawBufferPointer) -> String? {
        guard let base = raw.baseAddress,
              let pos = findIndex(in: raw, needle: agySenderBytes) else { return nil }
        let start = pos + agySenderBytes.count
        let uuidLen = 36
        guard start + uuidLen <= raw.count else { return nil }
        for offset in 0..<uuidLen {
            let b = raw[start + offset]
            if offset == 8 || offset == 13 || offset == 18 || offset == 23 {
                if b != 0x2D { return nil }
            } else {
                let isHex = (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46)
                if !isHex { return nil }
            }
        }
        let slice = UnsafeBufferPointer(start: base.advanced(by: start).assumingMemoryBound(to: UInt8.self), count: uuidLen)
        return String(decoding: slice, as: UTF8.self)
    }

    private static func findAfterKey(_ raw: UnsafeRawBufferPointer, key: [UInt8]) -> Int? {
        guard let base = raw.baseAddress, raw.count >= key.count else { return nil }
        return key.withUnsafeBytes { (kBuf) -> Int? in
            guard let kBase = kBuf.baseAddress,
                  let hit = memmem(base, raw.count, kBase, key.count) else { return nil }
            let start = UnsafeRawPointer(hit) - base + key.count
            var i = start
            while i < raw.count {
                let b = raw[i]
                if b == 0x20 || b == 0x09 { i += 1 } else { break }
            }
            return i < raw.count ? i : nil
        }
    }

    private static func extractInt64(_ raw: UnsafeRawBufferPointer, key: [UInt8]) -> Int64? {
        guard var i = findAfterKey(raw, key: key) else { return nil }
        var negative = false
        if raw[i] == 0x2D { negative = true; i += 1 }
        var value: Int64 = 0
        var digits = 0
        while i < raw.count {
            let b = raw[i]
            if b >= 0x30 && b <= 0x39 {
                value = value &* 10 &+ Int64(b - 0x30)
                digits += 1
                i += 1
            } else {
                break
            }
        }
        guard digits > 0 else { return nil }
        return negative ? -value : value
    }

    private static func extractString(_ raw: UnsafeRawBufferPointer, key: [UInt8]) -> String? {
        guard var i = findAfterKey(raw, key: key), raw[i] == 0x22 else { return nil }
        i += 1
        let start = i
        while i < raw.count && raw[i] != 0x22 {
            if raw[i] == 0x5C { i += 2 } else { i += 1 }
        }
        guard i < raw.count, i > start, let base = raw.baseAddress else { return nil }
        let slice = UnsafeBufferPointer(start: base.advanced(by: start).assumingMemoryBound(to: UInt8.self), count: i - start)
        return String(decoding: slice, as: UTF8.self)
    }

    // MARK: - Aggregation, Buckets & Pricing

    private struct TokenRates {
        let input: Double
        let cacheRead: Double
        let cacheWrite5m: Double
        let cacheWrite1h: Double
        let output: Double
    }

    private static func alignStartForAllRange(earliest: TimeInterval?, now: TimeInterval) -> TimeInterval {
        guard let earliest, earliest > 0, earliest < now else {
            return now - 30 * 86_400
        }
        let span = now - earliest
        if span <= 48 * 3_600 {
            return min(earliest, now - 3_600)
        }
        let cal = Calendar.autoupdatingCurrent
        return cal.startOfDay(for: Date(timeIntervalSince1970: earliest)).timeIntervalSince1970
    }

    private static func bucketLabels(range: UsageTimeRange, cutoff: TimeInterval, now: TimeInterval) -> [(short: String, full: String)] {
        let span = max(60.0, now - cutoff)
        let step = span / Double(range.bucketCount)
        let cal = Calendar.autoupdatingCurrent
        return (0..<range.bucketCount).map { idx in
            let startDate = Date(timeIntervalSince1970: cutoff + Double(idx) * step)
            let endDate = Date(timeIntervalSince1970: cutoff + Double(idx + 1) * step)
            let s = cal.dateComponents([.year, .month, .day, .hour, .minute], from: startDate)
            let e = cal.dateComponents([.year, .month, .day, .hour, .minute], from: endDate)
            switch range {
            case .day:
                let sClock = String(format: "%02d:%02d", s.hour ?? 0, s.minute ?? 0)
                let eClock = String(format: "%02d:%02d", e.hour ?? 0, e.minute ?? 0)
                let dayPrefix = "\(s.month ?? 1)/\(s.day ?? 1) "
                return (short: String(format: "%02d:00", s.hour ?? 0), full: "\(dayPrefix)\(sClock)–\(eClock)")
            case .week:
                let short = "\(s.month ?? 1)/\(s.day ?? 1)"
                let full = "\(s.month ?? 1)月\(s.day ?? 1)日"
                return (short: short, full: full)
            case .month:
                let endInclusive = Date(timeIntervalSince1970: cutoff + Double(idx + 1) * step - 60)
                let ei = cal.dateComponents([.month, .day], from: endInclusive)
                let short = "\(s.month ?? 1)/\(s.day ?? 1)"
                let full = "\(s.month ?? 1)/\(s.day ?? 1)–\(ei.month ?? 1)/\(ei.day ?? 1)"
                return (short: short, full: full)
            case .currentCycle:
                if span <= 36 * 3_600 {
                    let sClock = String(format: "%02d:%02d", s.hour ?? 0, s.minute ?? 0)
                    let eClock = String(format: "%02d:%02d", e.hour ?? 0, e.minute ?? 0)
                    return (short: sClock, full: "\(s.month ?? 1)/\(s.day ?? 1) \(sClock)–\(eClock)")
                }
                let sClock = String(format: "%02d:%02d", s.hour ?? 0, s.minute ?? 0)
                let eClock = String(format: "%02d:%02d", e.hour ?? 0, e.minute ?? 0)
                return (
                    short: "\(s.month ?? 1)/\(s.day ?? 1)",
                    full: "\(s.month ?? 1)/\(s.day ?? 1) \(sClock)–\(e.month ?? 1)/\(e.day ?? 1) \(eClock)"
                )
            case .all:
                if span <= 36 * 3_600 {
                    let sClock = String(format: "%02d:%02d", s.hour ?? 0, s.minute ?? 0)
                    let eClock = String(format: "%02d:%02d", e.hour ?? 0, e.minute ?? 0)
                    return (short: sClock, full: "\(s.month ?? 1)/\(s.day ?? 1) \(sClock)–\(eClock)")
                }
                let endInclusive = Date(timeIntervalSince1970: cutoff + Double(idx + 1) * step - 60)
                let ei = cal.dateComponents([.year, .month, .day], from: endInclusive)
                if span > 240 * 86_400 {
                    let sy = (s.year ?? 2026) % 100
                    let ey = (ei.year ?? 2026) % 100
                    return (
                        short: String(format: "%02d/%d/%d", sy, s.month ?? 1, s.day ?? 1),
                        full: String(format: "%02d/%d/%d–%02d/%d/%d", sy, s.month ?? 1, s.day ?? 1, ey, ei.month ?? 1, ei.day ?? 1)
                    )
                }
                return (
                    short: "\(s.month ?? 1)/\(s.day ?? 1)",
                    full: "\(s.month ?? 1)/\(s.day ?? 1)–\(ei.month ?? 1)/\(ei.day ?? 1)"
                )
            }
        }
    }

    private static func aggregate(
        provider: CostProvider,
        range: UsageTimeRange,
        events: [UsageEvent],
        cutoff: TimeInterval,
        now: TimeInterval,
        earliestEventTimestamp: TimeInterval? = nil,
        routedUsage: RoutedModelUsageSummary? = nil
    ) -> ProviderCostSummary {
        var usd: Double = 0
        var totalTokens: Int64 = 0
        var inputTokens: Int64 = 0
        var cachedTokens: Int64 = 0
        var outputTokens: Int64 = 0
        var pricedTokens: Int64 = 0
        var unpricedTokens: Int64 = 0
        var bucketUSD = Array(repeating: 0.0, count: range.bucketCount)
        var bucketTokens = Array(repeating: Int64(0), count: range.bucketCount)
        var bucketRequests = Array(repeating: 0, count: range.bucketCount)
        var modelTotals: [String: (usd: Double, tokens: Int64)] = [:]
        let span = max(60.0, now - cutoff)
        let bucketDuration = span / Double(range.bucketCount)

        for event in events {
            let tokens = event.uncachedInput + event.cachedInput + event.cacheWrite5m + event.cacheWrite1h + event.output
            let rawIdx = Int((event.timestamp - cutoff) / bucketDuration)
            let idx = max(0, min(range.bucketCount - 1, rawIdx))

            totalTokens += tokens
            inputTokens += event.uncachedInput + event.cacheWrite5m + event.cacheWrite1h
            cachedTokens += event.cachedInput
            outputTokens += event.output
            bucketTokens[idx] += tokens
            bucketRequests[idx] += 1

            if let model = event.model, let rates = ratesForModel(model) {
                let cost = (
                    Double(event.uncachedInput) * rates.input +
                    Double(event.cachedInput) * rates.cacheRead +
                    Double(event.cacheWrite5m) * rates.cacheWrite5m +
                    Double(event.cacheWrite1h) * rates.cacheWrite1h +
                    Double(event.output) * rates.output
                ) / 1_000_000.0
                usd += cost
                pricedTokens += tokens
                bucketUSD[idx] += cost
                let prev = modelTotals[model] ?? (0, 0)
                modelTotals[model] = (prev.usd + cost, prev.tokens + tokens)
            } else {
                unpricedTokens += tokens
            }
        }

        let labels = bucketLabels(range: range, cutoff: cutoff, now: now)
        let buckets = (0..<range.bucketCount).map {
            UsageChartBucket(
                label: labels[$0].short,
                rangeLabel: labels[$0].full,
                usd: bucketUSD[$0],
                tokens: bucketTokens[$0],
                requests: bucketRequests[$0]
            )
        }
        let topModels = modelTotals
            .map { ModelUsageShare(name: $0.key, usd: $0.value.usd, tokens: $0.value.tokens) }
            .sorted { lhs, rhs in lhs.usd != rhs.usd ? lhs.usd > rhs.usd : lhs.tokens > rhs.tokens }
            .prefix(20)
        let resolvedStart = (range == .all ? earliestEventTimestamp : nil) ?? (cutoff > 0 ? cutoff : nil)

        return ProviderCostSummary(
            provider: provider,
            range: range,
            usd: usd,
            totalTokens: totalTokens,
            inputTokens: inputTokens,
            cachedTokens: cachedTokens,
            outputTokens: outputTokens,
            pricedTokens: pricedTokens,
            unpricedTokens: unpricedTokens,
            requests: events.count,
            buckets: buckets,
            topModels: Array(topModels),
            routedUsage: routedUsage,
            periodStart: resolvedStart.map { Date(timeIntervalSince1970: $0) },
            periodEnd: Date(timeIntervalSince1970: now),
            computedAt: Date(timeIntervalSince1970: now)
        )
    }

    /// Reference Standard USD rates per 1M tokens (2026-11-24 catalog).
    private static func ratesForModel(_ rawModel: String) -> TokenRates? {
        let normalized = rawModel
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(-\d{4}-\d{2}-\d{2}|-\d{8})$"#, with: "", options: .regularExpression)

        switch normalized {
        case "gpt-6.2-astra", "gpt-6.2-astra-law":
            return TokenRates(input: 8.00, cacheRead: 0.40, cacheWrite5m: 10.00, cacheWrite1h: 10.00, output: 40.00)
        case "gpt-6.2-sol", "gpt-6.1-sol":
            return TokenRates(input: 2.00, cacheRead: 0.10, cacheWrite5m: 2.50, cacheWrite1h: 2.50, output: 10.00)
        case "gpt-6.1-terra":
            return TokenRates(input: 1.00, cacheRead: 0.05, cacheWrite5m: 1.25, cacheWrite1h: 1.25, output: 5.00)
        case "gpt-6-astra", "gpt-6-astra-law", "gpt-6-rosalind-research":
            return TokenRates(input: 10.00, cacheRead: 1.00, cacheWrite5m: 12.50, cacheWrite1h: 12.50, output: 50.00)
        case "gpt-6-sol":
            return TokenRates(input: 2.00, cacheRead: 0.20, cacheWrite5m: 2.50, cacheWrite1h: 2.50, output: 10.00)
        case "gpt-6-luna":
            return TokenRates(input: 0.10, cacheRead: 0.01, cacheWrite5m: 0.125, cacheWrite1h: 0.125, output: 0.50)
        case "gpt-5.6-sol", "gpt-5.6", "gpt-daybreak-blue-latest":
            return TokenRates(input: 4.00, cacheRead: 0.40, cacheWrite5m: 5.00, cacheWrite1h: 5.00, output: 20.00)
        case "gpt-5.6-terra":
            return TokenRates(input: 2.00, cacheRead: 0.20, cacheWrite5m: 2.50, cacheWrite1h: 2.50, output: 12.00)
        case "gpt-5.6-luna":
            return TokenRates(input: 0.20, cacheRead: 0.02, cacheWrite5m: 0.25, cacheWrite1h: 0.25, output: 1.20)
        case "gpt-5.5":
            return TokenRates(input: 5.00, cacheRead: 0.50, cacheWrite5m: 5.00, cacheWrite1h: 5.00, output: 30.00)
        case "gpt-5.4":
            return TokenRates(input: 2.50, cacheRead: 0.25, cacheWrite5m: 2.50, cacheWrite1h: 2.50, output: 15.00)
        case "gpt-5.4-mini":
            return TokenRates(input: 0.75, cacheRead: 0.075, cacheWrite5m: 0.75, cacheWrite1h: 0.75, output: 4.50)
        case "gpt-5.3-codex", "gpt-5.2":
            return TokenRates(input: 1.75, cacheRead: 0.175, cacheWrite5m: 1.75, cacheWrite1h: 1.75, output: 14.00)
        default:
            break
        }

        if normalized.hasPrefix("claude-fable-5-2") || normalized.hasPrefix("claude-fable-5.2") {
            return TokenRates(input: 8.00, cacheRead: 0.20, cacheWrite5m: 10.00, cacheWrite1h: 16.00, output: 40.00)
        }
        if normalized.hasPrefix("claude-fable") {
            return TokenRates(input: 10.00, cacheRead: 0.25, cacheWrite5m: 12.50, cacheWrite1h: 20.00, output: 50.00)
        }
        if normalized.hasPrefix("claude-opus-5-5") || normalized.hasPrefix("claude-opus-5.5") {
            return TokenRates(input: 5.00, cacheRead: 0.20, cacheWrite5m: 6.25, cacheWrite1h: 10.00, output: 25.00)
        }
        if normalized.hasPrefix("claude-opus-5") || normalized.hasPrefix("claude-opus-4-6") || normalized.hasPrefix("claude-opus-4-5") {
            return TokenRates(input: 5.00, cacheRead: 0.50, cacheWrite5m: 6.25, cacheWrite1h: 10.00, output: 25.00)
        }
        if normalized.hasPrefix("claude-opus-4") || normalized.hasPrefix("claude-3-opus") {
            return TokenRates(input: 15.00, cacheRead: 1.50, cacheWrite5m: 18.75, cacheWrite1h: 30.00, output: 75.00)
        }
        if normalized.hasPrefix("claude-sonnet") || normalized.hasPrefix("claude-3-7-sonnet") || normalized.hasPrefix("claude-3-5-sonnet") {
            return TokenRates(input: 3.00, cacheRead: 0.30, cacheWrite5m: 3.75, cacheWrite1h: 6.00, output: 15.00)
        }
        if normalized.hasPrefix("claude-haiku-4") {
            return TokenRates(input: 1.00, cacheRead: 0.10, cacheWrite5m: 1.25, cacheWrite1h: 2.00, output: 5.00)
        }
        if normalized.hasPrefix("claude-3-5-haiku") || normalized.hasPrefix("claude-haiku") {
            return TokenRates(input: 0.80, cacheRead: 0.08, cacheWrite5m: 1.00, cacheWrite1h: 1.60, output: 4.00)
        }

        if normalized.hasPrefix("gemini-4-hydrogen") || normalized.hasPrefix("gemini-4.0-hydrogen") {
            return TokenRates(input: 1.50, cacheRead: 0.075, cacheWrite5m: 1.50, cacheWrite1h: 1.50, output: 7.50)
        }
        if normalized.hasPrefix("gemini-4-neon") || normalized.hasPrefix("gemini-4.0-neon") {
            return TokenRates(input: 3.00, cacheRead: 0.15, cacheWrite5m: 3.00, cacheWrite1h: 3.00, output: 15.00)
        }
        if normalized.hasPrefix("gemini-4-carbon") || normalized.hasPrefix("gemini-4.0-carbon") {
            return TokenRates(input: 4.00, cacheRead: 0.20, cacheWrite5m: 4.00, cacheWrite1h: 4.00, output: 20.00)
        }
        if normalized.hasPrefix("gemini-4") && (normalized.contains("flash") || normalized.contains("lite")) {
            return TokenRates(input: 0.75, cacheRead: 0.0375, cacheWrite5m: 0.75, cacheWrite1h: 0.75, output: 3.75)
        }
        if normalized.hasPrefix("gemini-4") {
            return TokenRates(input: 3.00, cacheRead: 0.15, cacheWrite5m: 3.00, cacheWrite1h: 3.00, output: 15.00)
        }
        if normalized.hasPrefix("gemini-3") && normalized.contains("flash") {
            return TokenRates(input: 0.75, cacheRead: 0.075, cacheWrite5m: 0.75, cacheWrite1h: 0.75, output: 3.75)
        }
        if normalized.hasPrefix("gemini-3") {
            return TokenRates(input: 2.00, cacheRead: 0.20, cacheWrite5m: 2.00, cacheWrite1h: 2.00, output: 12.00)
        }
        if normalized.hasPrefix("gemini-2.5-flash") || normalized.hasPrefix("gemini-2-5-flash") {
            return TokenRates(input: 0.30, cacheRead: 0.03, cacheWrite5m: 0.30, cacheWrite1h: 0.30, output: 2.50)
        }
        if normalized.hasPrefix("gemini-2.5-pro") || normalized.hasPrefix("gemini-2-5-pro") {
            return TokenRates(input: 1.25, cacheRead: 0.125, cacheWrite5m: 1.25, cacheWrite1h: 1.25, output: 10.00)
        }

        if normalized.hasPrefix("gpt-oss-120b") {
            return TokenRates(input: 0.15, cacheRead: 0.015, cacheWrite5m: 0.15, cacheWrite1h: 0.15, output: 0.60)
        }
        if normalized.hasPrefix("gpt-oss") {
            return TokenRates(input: 0.08, cacheRead: 0.008, cacheWrite5m: 0.08, cacheWrite1h: 0.08, output: 0.30)
        }
        if normalized.hasPrefix("gpt-6") {
            return TokenRates(input: 2.00, cacheRead: 0.20, cacheWrite5m: 2.50, cacheWrite1h: 2.50, output: 10.00)
        }
        if normalized.hasPrefix("gpt-5") {
            return TokenRates(input: 1.25, cacheRead: 0.125, cacheWrite5m: 1.25, cacheWrite1h: 1.25, output: 10.00)
        }
        return nil
    }
}
