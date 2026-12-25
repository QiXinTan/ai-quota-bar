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

/// Aggregate latency & generation speed statistics computed with CC Switch's exact methodology:
/// - Exact native timing (Antigravity `conversations/<id>.db`): TTFT median (`first_token_ms`) and
///   pure streaming TPS (`Σ output_tokens / Σ (streaming_ms / 1000)`, min 100 output tokens, min 100ms).
/// - Session-log estimated timing (Codex & Claude JSONL): TTFT median and full-duration TPS
///   (`Σ output_tokens / Σ (latency_ms / 1000)`, min 200 output tokens, min 1000ms), marked `isEstimated = true` (`≈`).
public struct PerformanceStats: Equatable, Sendable {
    public let ttftMedianMs: Double?
    public let ttftP95Ms: Double?
    public let ttftSampleCount: Int
    public let tps: Double?
    public let speedOutputTokens: Int64
    public let speedDurationMs: Int64
    public let speedSampleCount: Int
    public let isEstimated: Bool

    public init(
        ttftMedianMs: Double? = nil,
        ttftP95Ms: Double? = nil,
        ttftSampleCount: Int = 0,
        tps: Double? = nil,
        speedOutputTokens: Int64 = 0,
        speedDurationMs: Int64 = 0,
        speedSampleCount: Int = 0,
        isEstimated: Bool = true
    ) {
        self.ttftMedianMs = ttftMedianMs
        self.ttftP95Ms = ttftP95Ms
        self.ttftSampleCount = ttftSampleCount
        self.tps = tps
        self.speedOutputTokens = speedOutputTokens
        self.speedDurationMs = speedDurationMs
        self.speedSampleCount = speedSampleCount
        self.isEstimated = isEstimated
    }

    public static let empty = PerformanceStats()

    public var hasAnyMetric: Bool {
        ttftMedianMs != nil || tps != nil
    }
}

public struct ModelUsageShare: Equatable, Sendable {
    public let name: String
    public let usd: Double
    public let tokens: Int64
    public let ttftMedianMs: Double?
    public let tps: Double?
    public let isTimingEstimated: Bool

    public init(
        name: String,
        usd: Double,
        tokens: Int64,
        ttftMedianMs: Double? = nil,
        tps: Double? = nil,
        isTimingEstimated: Bool = true
    ) {
        self.name = name
        self.usd = usd
        self.tokens = tokens
        self.ttftMedianMs = ttftMedianMs
        self.tps = tps
        self.isTimingEstimated = isTimingEstimated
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
    public let performance: PerformanceStats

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
        topModels: [ModelUsageShare] = [],
        performance: PerformanceStats = .empty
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
        self.performance = performance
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
    public let performance: PerformanceStats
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
        performance: PerformanceStats = .empty,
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
        self.performance = performance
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
        let extraMtime: TimeInterval
        let extraSize: Int64

        init(mtime: TimeInterval, size: Int64, extraMtime: TimeInterval = 0, extraSize: Int64 = 0) {
            self.mtime = mtime
            self.size = size
            self.extraMtime = extraMtime
            self.extraSize = extraSize
        }
    }

    private struct UsageEvent: Sendable {
        let timestamp: TimeInterval
        let model: String?
        let uncachedInput: Int64
        let cachedInput: Int64
        let cacheWrite5m: Int64
        let cacheWrite1h: Int64
        let output: Int64
        let inputMultiplier: Double
        let outputMultiplier: Double
        let precomputedUSD: Double?
        let precomputedPriced: Bool?
        let latencyMs: Int64?
        let firstTokenMs: Int64?
        let isExactTiming: Bool
        let accountID: String?

        init(
            timestamp: TimeInterval,
            model: String?,
            uncachedInput: Int64,
            cachedInput: Int64,
            cacheWrite5m: Int64 = 0,
            cacheWrite1h: Int64 = 0,
            output: Int64,
            inputMultiplier: Double = 1.0,
            outputMultiplier: Double = 1.0,
            precomputedUSD: Double? = nil,
            precomputedPriced: Bool? = nil,
            latencyMs: Int64? = nil,
            firstTokenMs: Int64? = nil,
            isExactTiming: Bool = false,
            accountID: String? = nil
        ) {
            self.timestamp = timestamp
            self.model = model
            self.uncachedInput = uncachedInput
            self.cachedInput = cachedInput
            self.cacheWrite5m = cacheWrite5m
            self.cacheWrite1h = cacheWrite1h
            self.output = output
            self.inputMultiplier = inputMultiplier
            self.outputMultiplier = outputMultiplier
            self.precomputedUSD = precomputedUSD
            self.precomputedPriced = precomputedPriced
            self.latencyMs = latencyMs
            self.firstTokenMs = firstTokenMs
            self.isExactTiming = isExactTiming
            self.accountID = accountID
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
        let accountFilterKey: String
    }

    private struct CycleCacheKey: Hashable {
        let provider: CostProvider
        let startBucketEpoch: Int64
        let routedOnly: Bool
        let accountFilterKey: String
    }

    private let homeDirectory: URL
    private var fileCache: [String: CachedFile] = [:]
    private let maxCachedFiles = 2048
    private var summaryCache: [CacheKey: ProviderCostSummary] = [:]
    private var cycleCache: [CycleCacheKey: CycleWindowUsage] = [:]

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    /// Discovers distinct Codex `account_id`s from `~/.codex-usage/usage-index.sqlite` and recent session files,
    /// along with each account's latest observed local activity timestamp.
    public static func discoverCodexAccountsWithLastActivity(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String: Date] {
        var latestByAccount: [String: TimeInterval] = [:]
        let dbPath = home.appendingPathComponent(".codex-usage/usage-index.sqlite").path
        if FileManager.default.isReadableFile(atPath: dbPath) {
            _ = withReadOnlySQLite(at: dbPath, busyTimeoutMs: 300) { db -> Void? in
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(
                    db,
                    "SELECT account_id, MAX(timestamp_ms) FROM events WHERE account_id != '' GROUP BY account_id",
                    -1,
                    &stmt,
                    nil
                ) == SQLITE_OK, let stmt else { return nil }
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let cID = sqlite3_column_text(stmt, 0) else { continue }
                    let id = String(cString: cID).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !id.isEmpty else { continue }
                    let ts = Double(sqlite3_column_int64(stmt, 1)) / 1000.0
                    if ts > 0 {
                        latestByAccount[id] = max(latestByAccount[id] ?? 0, ts)
                    }
                }
                return ()
            }
        }
        let codexHome: URL
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
            codexHome = URL(fileURLWithPath: env, isDirectory: true)
        } else {
            codexHome = home.appendingPathComponent(".codex", isDirectory: true)
        }
        let sessionsRoot = codexHome.appendingPathComponent("sessions", isDirectory: true)
        let recent = findRecentCodexFiles(
            sessionsRoot: sessionsRoot.path,
            cutoff: Date().addingTimeInterval(-30 * 86_400).timeIntervalSince1970
        ).sorted { $0.1.mtime > $1.1.mtime }.prefix(40)
        for (path, stamp) in recent {
            if let aid = CodexQuotaClient.readSessionCreatorAccountID(from: URL(fileURLWithPath: path)) {
                latestByAccount[aid] = max(latestByAccount[aid] ?? 0, stamp.mtime)
            }
        }
        var out: [String: Date] = [:]
        for (id, ts) in latestByAccount where ts > 0 {
            out[id] = Date(timeIntervalSince1970: ts)
        }
        return out
    }

    /// Discovers distinct Codex `account_id`s ordered by most recent activity.
    public static func discoverCodexAccountIDs(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String] {
        discoverCodexAccountsWithLastActivity(home: home)
            .sorted { $0.value > $1.value }
            .map(\.key)
    }

    /// Fast, zero-JSON-parsing lookup of the latest local usage timestamp for a given provider + account filter.
    /// Used by `QuotaResetInference` to determine whether an offline/cached account had any post-reset activity.
    public static func latestActivityDate(
        for provider: CostProvider,
        accountFilter: CostAccountFilter = .all,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = Date()
    ) -> Date? {
        switch provider {
        case .codex:
            let all = discoverCodexAccountsWithLastActivity(home: home)
            if case let .codexAccount(targetID) = accountFilter {
                return all[targetID]
            }
            return all.values.max()

        case .antigravity:
            let ownership: SurfaceAccountOwnership? = {
                if case let .surfaceOwnership(own) = accountFilter { return own }
                return nil
            }()
            var best: TimeInterval = 0
            // Single 60-day scan avoids double-walking 25k+ antigravity-cli brain dirs when recent 14d is empty.
            let cutoff = now.addingTimeInterval(-60.0 * 86_400).timeIntervalSince1970
            for (folder, surface) in [("antigravity", "desktop"), ("antigravity-cli", "cli")] {
                if let ownership,
                   !ownership.intervals.contains(where: { $0.surface == "*" || $0.surface == surface }) {
                    continue
                }
                let brainRoot = home.appendingPathComponent(".gemini/\(folder)/brain", isDirectory: true).path
                for (_, stamp) in findRecentAntigravityTranscripts(brainRoot: brainRoot, cutoff: cutoff) {
                    if let ownership, !ownership.matches(surface: surface, timestamp: stamp.mtime) {
                        continue
                    }
                    if stamp.mtime > best { best = stamp.mtime }
                }
            }
            return best > 0 ? Date(timeIntervalSince1970: best) : nil

        case .claude:
            let ownership: SurfaceAccountOwnership? = {
                if case let .surfaceOwnership(own) = accountFilter { return own }
                return nil
            }()
            let projectsRoot = home.appendingPathComponent(".claude/projects", isDirectory: true)
            var best: TimeInterval = 0
            for lookbackDays in [14.0, 60.0] {
                let cutoff = now.addingTimeInterval(-lookbackDays * 86_400).timeIntervalSince1970
                for (_, stamp) in findRecentFilesRecursive(root: projectsRoot.path, suffix: ".jsonl", cutoff: cutoff) {
                    if let ownership, !ownership.matches(surface: "default", timestamp: stamp.mtime) {
                        continue
                    }
                    if stamp.mtime > best { best = stamp.mtime }
                }
                if best > 0 { break }
            }
            return best > 0 ? Date(timeIntervalSince1970: best) : nil
        }
    }

    /// Computes exact local usage & USD spend inside an arbitrary quota cycle window `[start, end]`.
    public func scanWindow(
        _ provider: CostProvider,
        start: Date,
        end: Date = Date(),
        ttl: TimeInterval = 60,
        force: Bool = false,
        routedOnly: Bool = false,
        accountFilter: CostAccountFilter = .all
    ) async throws -> CycleWindowUsage {
        let clampedStart = min(start, end)
        let cacheKey = CycleCacheKey(
            provider: provider,
            startBucketEpoch: Int64(clampedStart.timeIntervalSince1970 / 60),
            routedOnly: routedOnly,
            accountFilterKey: accountFilter.cacheKeyFragment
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
                routedOnly: routedOnly,
                accountFilter: accountFilter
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
        now: Date = Date(),
        accountFilter: CostAccountFilter = .all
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
        let key = CacheKey(
            provider: provider,
            range: range,
            customStartEpoch: customStartEpoch,
            accountFilterKey: accountFilter.cacheKeyFragment
        )
        if !force, let cached = summaryCache[key], nowEpoch - cached.computedAt.timeIntervalSince1970 < effectiveTTL {
            return cached
        }
        let home = homeDirectory
        let existingCache = fileCache

        let result: (summary: ProviderCostSummary, updates: [String: CachedFile]) = try await Task.detached(priority: .utility) {
            switch provider {
            case .codex:
                return try Self.scanCodex(
                    home: home, range: range, cutoff: cutoff, now: nowEpoch,
                    cache: existingCache, accountFilter: accountFilter
                )
            case .claude:
                return try Self.scanClaude(
                    home: home, range: range, cutoff: cutoff, now: nowEpoch,
                    cache: existingCache, accountFilter: accountFilter
                )
            case .antigravity:
                return try Self.scanAntigravity(
                    home: home, range: range, cutoff: cutoff, now: nowEpoch,
                    cache: existingCache, accountFilter: accountFilter
                )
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
        routedOnly: Bool = false,
        accountFilter: CostAccountFilter = .all
    ) throws -> (usage: CycleWindowUsage, updates: [String: CachedFile]) {
        var updates: [String: CachedFile] = [:]
        var usd: Double = 0
        var totalTokens: Int64 = 0
        var pricedTokens: Int64 = 0
        var unpricedTokens: Int64 = 0
        var requests = 0

        switch provider {
        case .codex:
            let targetCodexAccountID: String? = {
                if case let .codexAccount(id) = accountFilter, !id.isEmpty { return id }
                return nil
            }()
            let dbPath = home.appendingPathComponent(".codex-usage/usage-index.sqlite").path
            let dbTotals = queryCodexSQLiteTotals(dbPath: dbPath, start: start, end: end, accountID: targetCodexAccountID)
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
                    if let targetCodexAccountID, event.accountID != targetCodexAccountID { continue }
                    let tokens = event.uncachedInput + event.cachedInput + event.cacheWrite5m + event.cacheWrite1h + event.output
                    requests += 1
                    totalTokens += tokens
                    if let model = event.model, let rates = ratesForModel(model) {
                        usd += eventCostUSD(event, rates: rates)
                        pricedTokens += tokens
                    } else {
                        unpricedTokens += tokens
                    }
                }
            }

        case .claude:
            let ownership: SurfaceAccountOwnership? = {
                if case let .surfaceOwnership(own) = accountFilter { return own }
                return nil
            }()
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
                    if let ownership, !ownership.matches(surface: "default", timestamp: event.timestamp) { continue }
                    let tokens = event.uncachedInput + event.cachedInput + event.cacheWrite5m + event.cacheWrite1h + event.output
                    requests += 1
                    totalTokens += tokens
                    if let model = event.model, let rates = ratesForModel(model) {
                        usd += eventCostUSD(event, rates: rates)
                        pricedTokens += tokens
                    } else {
                        unpricedTokens += tokens
                    }
                }
            }

        case .antigravity:
            let ownership: SurfaceAccountOwnership? = {
                if case let .surfaceOwnership(own) = accountFilter { return own }
                return nil
            }()
            var files: [(path: String, brainRoot: String, surface: String, stamp: FileStamp)] = []
            for (folder, surface) in [("antigravity", "desktop"), ("antigravity-cli", "cli")] {
                try Task.checkCancellation()
                if let ownership,
                   !ownership.intervals.contains(where: { $0.surface == "*" || $0.surface == surface }) {
                    continue
                }
                let brainRoot = home.appendingPathComponent(".gemini/\(folder)/brain", isDirectory: true).path
                for (path, stamp) in findRecentAntigravityTranscripts(brainRoot: brainRoot, cutoff: start) {
                    files.append((path: path, brainRoot: brainRoot, surface: surface, stamp: stamp))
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
                    if let ownership, !ownership.matches(surface: item.surface, timestamp: event.timestamp) { continue }
                    let isThirdParty = isThirdPartyModelInAGY(event.model)
                    if routedOnly ? !isThirdParty : isThirdParty { continue }
                    let tokens = event.uncachedInput + event.cachedInput + event.output
                    requests += 1
                    totalTokens += tokens
                    if let model = event.model, let rates = ratesForModel(model) {
                        usd += eventCostUSD(event, rates: rates)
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
        end: TimeInterval,
        accountID: String? = nil
    ) -> (usd: Double, totalTokens: Int64, pricedTokens: Int64, unpricedTokens: Int64, requests: Int, maxIndexedTimestamp: TimeInterval)? {
        guard FileManager.default.isReadableFile(atPath: dbPath) else { return nil }
        return withReadOnlySQLite(at: dbPath, busyTimeoutMs: 500) { db in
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

            let filterClause = accountID != nil ? " AND account_id = ?" : ""
            let sql = """
            SELECT
                COUNT(*),
                COALESCE(SUM(total), 0),
                COALESCE(SUM(CASE WHEN cost_available = 1 THEN cost_priced_tokens ELSE 0 END), 0),
                COALESCE(SUM(CASE WHEN cost_available = 1 THEN cost_unpriced_tokens ELSE total END), 0),
                COALESCE(SUM(CASE WHEN cost_available = 1 THEN cost_total ELSE 0 END), 0)
            FROM events
            WHERE timestamp_ms >= ? AND timestamp_ms <= ?\(filterClause)
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(start * 1000.0))
            sqlite3_bind_int64(stmt, 2, Int64((end + 60) * 1000.0))
            if let accountID {
                sqlite3_bind_text(stmt, 3, accountID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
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
        cache: [String: CachedFile],
        accountFilter: CostAccountFilter = .all
    ) throws -> (summary: ProviderCostSummary, updates: [String: CachedFile]) {
        let targetCodexAccountID: String? = {
            if case let .codexAccount(id) = accountFilter, !id.isEmpty { return id }
            return nil
        }()
        let dbPath = home.appendingPathComponent(".codex-usage/usage-index.sqlite").path
        let sqliteResult = queryCodexSQLite(
            dbPath: dbPath, range: range, cutoff: cutoff, now: now, accountID: targetCodexAccountID
        )

        let codexHome: URL
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
            codexHome = URL(fileURLWithPath: env, isDirectory: true)
        } else {
            codexHome = home.appendingPathComponent(".codex", isDirectory: true)
        }
        let sessionsRoot = codexHome.appendingPathComponent("sessions", isDirectory: true)

        // When SQLite exists, still parse Codex JSONL files in [cutoff, now] (cached by mtime+size)
        // to overlay newer spend events AND extract TTFT/TPS timing metrics across the selected range.
        let files = findRecentCodexFiles(sessionsRoot: sessionsRoot.path, cutoff: cutoff)

        var overlayEvents: [UsageEvent] = []
        var timingEvents: [UsageEvent] = []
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
            for event in parsed where event.timestamp >= cutoff && event.timestamp <= now + 60 {
                if let targetCodexAccountID, event.accountID != targetCodexAccountID { continue }
                if sqliteResult == nil || event.timestamp > minOverlayTimestamp {
                    overlayEvents.append(event)
                }
                if sqliteResult != nil, event.latencyMs != nil || event.firstTokenMs != nil {
                    timingEvents.append(event)
                }
            }
        }

        if let db = sqliteResult {
            let effectiveCutoff = db.effectiveCutoff
            let merged = mergeCodexSQLite(
                db,
                withOverlay: overlayEvents,
                timingEvents: timingEvents,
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

    private static let sqliteURIPathAllowed: CharacterSet =
        CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#%"))

    /// Opens a SQLite database strictly read-only without creating `-shm` or mutating files.
    /// On macOS `libsqlite3`, opening a cleanly checkpointed WAL-mode DB (where `-wal`/`-shm` were removed on close)
    /// with plain `SQLITE_OPEN_READONLY` fails on first `sqlite3_prepare_v2` with `SQLITE_CANTOPEN (14)`.
    /// Using `mode=ro&immutable=1` when no `-wal`/`-shm` exists reads closed WAL DBs cleanly; when `-wal` or `-shm`
    /// is active, normal read-only open reads live uncommitted WAL frames (with immutable fallback on close races).
    private static func withReadOnlySQLite<T>(
        at dbPath: String,
        busyTimeoutMs: Int32,
        body: (OpaquePointer) -> T?
    ) -> T? {
        let walSig = fileStatSignature(dbPath + "-wal")
        let shmSig = fileStatSignature(dbPath + "-shm")
        let preferImmutable = (walSig.size == 0 && shmSig.size == 0)

        func runNormal() -> T? {
            var db: OpaquePointer?
            guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
                  let handle = db else {
                if let db { sqlite3_close(db) }
                return nil
            }
            defer { sqlite3_close(handle) }
            sqlite3_busy_timeout(handle, busyTimeoutMs)
            return body(handle)
        }

        func runImmutable() -> T? {
            guard let encoded = dbPath.addingPercentEncoding(withAllowedCharacters: sqliteURIPathAllowed) else {
                return nil
            }
            let uri = "file:\(encoded)?mode=ro&immutable=1"
            var db: OpaquePointer?
            guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
                  let handle = db else {
                if let db { sqlite3_close(db) }
                return nil
            }
            defer { sqlite3_close(handle) }
            sqlite3_busy_timeout(handle, busyTimeoutMs)
            return body(handle)
        }

        if preferImmutable {
            return runImmutable() ?? runNormal()
        } else {
            return runNormal() ?? runImmutable()
        }
    }

    private static func queryCodexSQLite(
        dbPath: String,
        range: UsageTimeRange,
        cutoff: TimeInterval,
        now: TimeInterval,
        accountID: String? = nil
    ) -> SQLiteCodexAggregate? {
        guard FileManager.default.isReadableFile(atPath: dbPath) else { return nil }
        return withReadOnlySQLite(at: dbPath, busyTimeoutMs: 500) { db in
            queryCodexSQLiteHandle(db: db, range: range, cutoff: cutoff, now: now, accountID: accountID)
        }
    }

    private static func queryCodexSQLiteHandle(
        db: OpaquePointer,
        range: UsageTimeRange,
        cutoff: TimeInterval,
        now: TimeInterval,
        accountID: String? = nil
    ) -> SQLiteCodexAggregate? {

        var agg = SQLiteCodexAggregate(
            bucketUSD: Array(repeating: 0, count: range.bucketCount),
            bucketTokens: Array(repeating: 0, count: range.bucketCount),
            bucketRequests: Array(repeating: 0, count: range.bucketCount)
        )

        // 1. Check global index high-water mark (for JSONL overlay) and earliest event timestamp (account-scoped if filtered).
        var globalMaxStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(timestamp_ms), 0) FROM events", -1, &globalMaxStmt, nil) == SQLITE_OK,
           let globalMaxStmt {
            defer { sqlite3_finalize(globalMaxStmt) }
            if sqlite3_step(globalMaxStmt) == SQLITE_ROW {
                agg.maxIndexedTimestamp = Double(sqlite3_column_int64(globalMaxStmt, 0)) / 1000.0
            }
        } else {
            return nil
        }

        var minTS: TimeInterval?
        let minSQL = accountID != nil
            ? "SELECT COALESCE(MIN(timestamp_ms), 0) FROM events WHERE account_id = ?"
            : "SELECT COALESCE(MIN(timestamp_ms), 0) FROM events"
        var boundsStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, minSQL, -1, &boundsStmt, nil) == SQLITE_OK, let boundsStmt {
            defer { sqlite3_finalize(boundsStmt) }
            if let accountID {
                sqlite3_bind_text(boundsStmt, 1, accountID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            if sqlite3_step(boundsStmt) == SQLITE_ROW {
                let rawMin = sqlite3_column_int64(boundsStmt, 0)
                if rawMin > 0 { minTS = Double(rawMin) / 1000.0 }
            }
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
        let acctClause = accountID != nil ? " AND account_id = ?" : ""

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
        WHERE timestamp_ms >= ? AND timestamp_ms <= ?\(acctClause)
        GROUP BY bucket_idx
        """
        var bucketStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, bucketSQL, -1, &bucketStmt, nil) == SQLITE_OK, let bucketStmt {
            defer { sqlite3_finalize(bucketStmt) }
            sqlite3_bind_int64(bucketStmt, 1, cutoffMs)
            sqlite3_bind_int64(bucketStmt, 2, bucketDurationMs)
            sqlite3_bind_int64(bucketStmt, 3, cutoffMs)
            sqlite3_bind_int64(bucketStmt, 4, nowMs)
            if let accountID {
                sqlite3_bind_text(bucketStmt, 5, accountID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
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
        WHERE timestamp_ms >= ? AND timestamp_ms <= ? AND model != ''\(acctClause)
        GROUP BY model
        """
        var modelStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, modelSQL, -1, &modelStmt, nil) == SQLITE_OK, let modelStmt {
            defer { sqlite3_finalize(modelStmt) }
            sqlite3_bind_int64(modelStmt, 1, cutoffMs)
            sqlite3_bind_int64(modelStmt, 2, nowMs)
            if let accountID {
                sqlite3_bind_text(modelStmt, 3, accountID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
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
        timingEvents: [UsageEvent],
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
                cost = eventCostUSD(event, rates: rates)
                agg.usd += cost
                agg.pricedTokens += tokens
                agg.bucketUSD[idx] += cost
                let prev = agg.modelTotals[model] ?? (0, 0)
                agg.modelTotals[model] = (prev.usd + cost, prev.tokens + tokens)
            } else {
                agg.unpricedTokens += tokens
            }
        }

        let overallPerf = computePerformanceStats(from: timingEvents)
        let perModelPerf = computePerModelPerformanceStats(from: timingEvents)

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
            .map { key, val -> ModelUsageShare in
                let mp = perModelPerf[key]
                return ModelUsageShare(
                    name: key,
                    usd: val.usd,
                    tokens: val.tokens,
                    ttftMedianMs: mp?.ttftMedianMs,
                    tps: mp?.tps,
                    isTimingEstimated: mp?.isEstimated ?? true
                )
            }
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
            performance: overallPerf,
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
        cache: [String: CachedFile],
        accountFilter: CostAccountFilter = .all
    ) throws -> (summary: ProviderCostSummary, updates: [String: CachedFile]) {
        let ownership: SurfaceAccountOwnership? = {
            if case let .surfaceOwnership(own) = accountFilter { return own }
            return nil
        }()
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
                if let ownership, !ownership.matches(surface: "default", timestamp: event.timestamp) { continue }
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
        cache: [String: CachedFile],
        accountFilter: CostAccountFilter = .all
    ) throws -> (summary: ProviderCostSummary, updates: [String: CachedFile]) {
        let ownership: SurfaceAccountOwnership? = {
            if case let .surfaceOwnership(own) = accountFilter { return own }
            return nil
        }()
        var files: [(path: String, brainRoot: String, surface: String, stamp: FileStamp)] = []
        for (folder, surface) in [("antigravity", "desktop"), ("antigravity-cli", "cli")] {
            try Task.checkCancellation()
            if let ownership,
               !ownership.intervals.contains(where: { $0.surface == "*" || $0.surface == surface }) {
                continue
            }
            let brainRoot = home.appendingPathComponent(".gemini/\(folder)/brain", isDirectory: true).path
            for (path, stamp) in findRecentAntigravityTranscripts(brainRoot: brainRoot, cutoff: cutoff) {
                files.append((path: path, brainRoot: brainRoot, surface: surface, stamp: stamp))
            }
        }
        var events: [UsageEvent] = []
        var routedEvents: [UsageEvent] = []
        var updates: [String: CachedFile] = [:]
        var timelineCache: [String: AntigravityModelTimeline] = [:]
        // Keep cache bounded cleanly when there are thousands of CLI transcripts.
        let shouldCacheUpdates = files.count <= 2048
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
                if let ownership, !ownership.matches(surface: item.surface, timestamp: event.timestamp) { continue }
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
                topModels: agg.topModels,
                performance: agg.performance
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
            $0.hasPrefix("claude") || $0.contains("opus") || $0.contains("sonnet") || $0.contains("haiku") || $0.contains("fable") || $0.contains("mythos")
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
            || lower.contains("mythos")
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
        let agyRoot = (brainRoot as NSString).deletingLastPathComponent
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
                let dbPath = agyRoot + "/conversations/" + name + ".db"
                let dbSig = fileStatSignature(dbPath)
                let walSig = fileStatSignature(dbPath + "-wal")
                let combined = FileStamp(
                    mtime: stamp.mtime,
                    size: stamp.size,
                    extraMtime: max(dbSig.mtime, walSig.mtime),
                    extraSize: dbSig.size &+ walSig.size
                )
                results.append((transcript, combined))
            }
        }
        return results
    }

    private static func fileStatSignature(_ path: String) -> (mtime: TimeInterval, size: Int64) {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return (0, 0) }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000
        return (mtime, Int64(st.st_size))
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
            let service_tier: String?
            let thread_settings: ThreadSettings?
            let info: Info?
            let usage: Usage?
        }

        struct ThreadSettings: Decodable {
            let model: String?
            let service_tier: String?
        }

        struct Info: Decodable {
            let total_token_usage: Usage?
            let last_token_usage: Usage?
        }

        struct Usage: Decodable {
            let input_tokens: Int64?
            let cached_input_tokens: Int64?
            let cache_write_input_tokens: Int64?
            let output_tokens: Int64?
        }
    }

    private struct ClaudeRow: Decodable {
        let type: String?
        let uuid: String?
        let parentUuid: String?
        let requestRef: String?
        let apiBlockIndex: Int?
        let thinkingDurationMs: Int64?
        let timestamp: String?
        let message: Message?

        struct Message: Decodable {
            let id: String?
            let model: String?
            let usage: Usage?
            let content: FirstContentBlockType?
        }

        struct FirstContentBlockType: Decodable {
            let type: String?

            init(from decoder: Decoder) throws {
                if var arr = try? decoder.unkeyedContainer(),
                   let first = try? arr.decode(BlockTypeOnly.self) {
                    self.type = first.type
                } else {
                    self.type = nil
                }
            }

            private struct BlockTypeOnly: Decodable {
                let type: String?
            }
        }

        struct Usage: Decodable {
            let input_tokens: Int64?
            let cache_read_input_tokens: Int64?
            let cache_creation_input_tokens: Int64?
            let output_tokens: Int64?
            let cache_creation: CacheCreation?
            let speed: String?
            let inference_geo: String?
            let service_tier: String?
        }

        struct CacheCreation: Decodable {
            let ephemeral_5m_input_tokens: Int64?
            let ephemeral_1h_input_tokens: Int64?
        }
    }

    private struct ClaudeChainNodeRow: Decodable {
        let type: String?
        let uuid: String?
        let parentUuid: String?
        let timestamp: String?
        let id: String?
    }

    private static let codexSessionMetaBytes = Array("\"session_meta\"".utf8)
    private static let codexCreatorAccountIDKey = Array("\"creator_account_id\":".utf8)
    private static let codexAuthModeKey = Array("\"auth_mode\":".utf8)
    private static let codexTurnBytes = Array("\"turn_context\"".utf8)
    private static let codexThreadSettingsBytes = Array("\"thread_settings_applied\"".utf8)
    private static let codexTokenBytes = Array("\"token_count\"".utf8)
    private static let codexUsageRecordBytes = Array("\"token_usage_record\"".utf8)
    private static let codexResponseItemBytes = Array("\"response_item\"".utf8)
    private static let codexTaskStartedBytes = Array("\"task_started\"".utf8)
    private static let codexTurnAbortedBytes = Array("\"turn_aborted\"".utf8)
    private static let codexItemCompletedBytes = Array("\"item_completed\"".utf8)
    private static let codexPayloadObjBytes = Array("\"payload\":{".utf8)
    private static let codexItemObjBytes = Array("\"item\":{".utf8)
    private static let codexTimestampKey = Array("\"timestamp\":".utf8)
    private static let codexTypeKey = Array("\"type\":".utf8)
    private static let codexRoleKey = Array("\"role\":".utf8)
    private static let codexStartedAtMsKey = Array("\"started_at_ms\":".utf8)

    private static let claudeUsageBytes = Array("\"usage\"".utf8)
    private static let claudeApiRequestBytes = Array("\"api-request\"".utf8)
    private static let claudeUuidBytes = Array("\"uuid\":".utf8)
    private static let claudeUuidKey = Array("\"uuid\":".utf8)
    private static let claudeParentUuidKey = Array("\"parentUuid\":".utf8)
    private static let claudeAttachmentBytes = Array("\"attachment\"".utf8)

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

    private static let minPlausibleLatencyMs: Int64 = 100
    private static let maxPlausibleLatencyMs: Int64 = 60 * 60 * 1000
    private static let exactSpeedMinOutputTokens: Int64 = 100
    private static let exactSpeedMinGenerationMs: Int64 = 100
    private static let estSpeedMinOutputTokens: Int64 = 200
    private static let estSpeedMinDurationMs: Int64 = 1_000
    private static let speedMaxTPS: Int64 = 10_000
    private static let sameFlushSlackMs: Int64 = 100

    private static func estimatedLatencyMs(startMs: Int64, endMs: Int64) -> Int64? {
        let delta = endMs - startMs
        return (minPlausibleLatencyMs...maxPlausibleLatencyMs).contains(delta) ? delta : nil
    }

    private static func estimatedFirstTokenMs(startMs: Int64, firstOutputMs: Int64, latencyMs: Int64) -> Int64? {
        let ttft = firstOutputMs - startMs
        return (ttft > 0 && ttft <= latencyMs) ? ttft : nil
    }

    private struct AntigravityModelTimeline {
        let parentID: String?
        let entries: [(timestamp: TimeInterval, model: String)]
    }

    /// Reconstructs per-request latency and TTFT from Codex JSONL event order (adapted from CC Switch's `RequestTimer`).
    private struct CodexRequestTimer {
        var lastBoundaryMs: Int64?
        var lastTokenCountMs: Int64?
        var requestStartMs: Int64?
        var lastModelOutputMs: Int64?
        var toolOutputAfterModelOutputMs: Int64?
        var usageRecord: (timestampMs: Int64, input: Int64, cached: Int64, output: Int64)?
        var firstOutputMs: Int64?

        mutating func observeBoundary(_ tsMs: Int64) {
            lastBoundaryMs = max(lastBoundaryMs ?? tsMs, tsMs)
        }

        mutating func observeToolOutput(_ tsMs: Int64) {
            lastBoundaryMs = max(lastBoundaryMs ?? tsMs, tsMs)
            if lastModelOutputMs != nil {
                toolOutputAfterModelOutputMs = tsMs
            }
        }

        mutating func observeModelOutput(_ tsMs: Int64) {
            if requestStartMs == nil, let lastTC = lastTokenCountMs, tsMs - lastTC <= sameFlushSlackMs {
                return
            }
            if requestStartMs == nil {
                requestStartMs = lastBoundaryMs
            }
            lastModelOutputMs = tsMs
            toolOutputAfterModelOutputMs = nil
        }

        mutating func observeOutputItemStarted(_ startedAtMs: Int64) {
            firstOutputMs = firstOutputMs.map { min($0, startedAtMs) } ?? startedAtMs
        }

        mutating func observeTurnReset(_ tsMs: Int64) {
            lastBoundaryMs = max(lastBoundaryMs ?? tsMs, tsMs)
            requestStartMs = nil
            lastModelOutputMs = nil
            toolOutputAfterModelOutputMs = nil
            usageRecord = nil
            firstOutputMs = nil
        }

        mutating func finishRequest(
            tokenCountMs: Int64?,
            lastInput: Int64?,
            lastCached: Int64?,
            lastOutput: Int64?
        ) -> (latencyMs: Int64, firstTokenMs: Int64?)? {
            let startMs = requestStartMs ?? lastBoundaryMs
            let firstOut = firstOutputMs
            let recordEndMs: Int64? = {
                guard let rec = usageRecord else { return nil }
                if let lastInput, let lastCached, let lastOutput {
                    return (rec.input == lastInput && rec.cached == lastCached && rec.output == lastOutput) ? rec.timestampMs : nil
                }
                return rec.timestampMs
            }()
            let waitedForTools: Bool = {
                guard let toolMs = toolOutputAfterModelOutputMs else { return false }
                guard let tcMs = tokenCountMs else { return true }
                return tcMs - toolMs <= sameFlushSlackMs
            }()
            let endMs = recordEndMs ?? (waitedForTools ? lastModelOutputMs : tokenCountMs)

            if let tokenCountMs {
                lastBoundaryMs = max(lastBoundaryMs ?? tokenCountMs, tokenCountMs)
            }
            lastTokenCountMs = tokenCountMs
            requestStartMs = nil
            lastModelOutputMs = nil
            toolOutputAfterModelOutputMs = nil
            usageRecord = nil
            firstOutputMs = nil

            guard let startMs, let endMs,
                  let latencyMs = LocalUsageCostScanner.estimatedLatencyMs(startMs: startMs, endMs: endMs) else {
                return nil
            }
            let ttft = firstOut.flatMap {
                LocalUsageCostScanner.estimatedFirstTokenMs(startMs: startMs, firstOutputMs: $0, latencyMs: latencyMs)
            }
            return (latencyMs, ttft)
        }
    }

    private static func parseCodexSession(at path: String) -> [UsageEvent] {
        let decoder = JSONDecoder()
        var events: [UsageEvent] = []
        var currentModel: String?
        var currentServiceTier: String?
        var sessionAccountID: String?
        var sessionAuthMode: String?
        var prevInput: Int64 = 0
        var prevCached: Int64 = 0
        var prevCacheWrite: Int64 = 0
        var prevOutput: Int64 = 0
        var hasPrevious = false
        var timer = CodexRequestTimer()

        let needles = [
            codexSessionMetaBytes,
            codexTurnBytes,
            codexThreadSettingsBytes,
            codexTokenBytes,
            codexUsageRecordBytes,
            codexResponseItemBytes,
            codexTaskStartedBytes,
            codexTurnAbortedBytes,
            codexItemCompletedBytes,
        ]

        forEachMatchingLine(at: path, needles: needles) { raw in
            guard let base = raw.baseAddress, raw.count > 0 else { return }
            let headLen = min(raw.count, 512)
            let head = UnsafeRawBufferPointer(start: base, count: headLen)
            let payloadOffset = findIndex(in: head, needle: codexPayloadObjBytes)
            let envelope = payloadOffset.map { UnsafeRawBufferPointer(start: base, count: $0) } ?? head
            let payloadHead: UnsafeRawBufferPointer? = payloadOffset.map {
                UnsafeRawBufferPointer(start: base.advanced(by: $0), count: headLen - $0)
            }

            guard let rowType = extractString(envelope, key: codexTypeKey) else { return }
            let headerTSMs: Int64? = extractString(envelope, key: codexTimestampKey)
                .flatMap { QuotaFormatters.parseISO8601($0)?.timeIntervalSince1970 }
                .map { Int64(($0 * 1000.0).rounded()) }

            switch rowType {
            case "session_meta":
                if sessionAccountID == nil,
                   let aid = extractString(raw, key: codexCreatorAccountIDKey)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !aid.isEmpty {
                    sessionAccountID = aid
                }
                if sessionAuthMode == nil,
                   let auth = extractString(raw, key: codexAuthModeKey)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !auth.isEmpty {
                    sessionAuthMode = auth
                }
                return

            case "turn_context":
                if let tsMs = headerTSMs { timer.observeBoundary(tsMs) }
                let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none)
                if let row = try? decoder.decode(CodexRow.self, from: line) {
                    if let model = row.payload?.model, !model.isEmpty {
                        currentModel = model
                    }
                    if let tier = row.payload?.service_tier?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !tier.isEmpty {
                        currentServiceTier = tier
                    }
                }
                return

            case "token_usage_record":
                if let tsMs = headerTSMs {
                    let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none)
                    if let row = try? decoder.decode(CodexRow.self, from: line),
                       let usage = row.payload?.usage {
                        let inTok = max(0, usage.input_tokens ?? 0)
                        let cachedTok = max(0, usage.cached_input_tokens ?? 0)
                        let outTok = max(0, usage.output_tokens ?? 0)
                        timer.usageRecord = (tsMs, inTok, cachedTok, outTok)
                    }
                }
                return

            case "response_item":
                guard let tsMs = headerTSMs,
                      let pHead = payloadHead,
                      let itemType = extractString(pHead, key: codexTypeKey) else { return }
                if itemType == "message" {
                    if extractString(pHead, key: codexRoleKey) == "assistant" {
                        timer.observeModelOutput(tsMs)
                    } else {
                        timer.observeBoundary(tsMs)
                    }
                } else if itemType == "reasoning" || itemType.hasSuffix("_call") {
                    timer.observeModelOutput(tsMs)
                } else if itemType.hasSuffix("_output") {
                    timer.observeToolOutput(tsMs)
                }
                return

            case "event_msg":
                guard let pHead = payloadHead,
                      let evtType = extractString(pHead, key: codexTypeKey) else { return }
                if evtType == "thread_settings_applied" {
                    let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none)
                    if let row = try? decoder.decode(CodexRow.self, from: line),
                       let settings = row.payload?.thread_settings {
                        if let tier = settings.service_tier?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !tier.isEmpty {
                            currentServiceTier = tier
                        }
                        if currentModel == nil, let model = settings.model, !model.isEmpty {
                            currentModel = model
                        }
                    }
                    return
                }
                if evtType == "task_started" || evtType == "turn_aborted" {
                    if let tsMs = headerTSMs { timer.observeTurnReset(tsMs) }
                    return
                }
                if evtType == "item_completed" {
                    if let itemPos = findIndex(in: pHead, needle: codexItemObjBytes),
                       let pBase = pHead.baseAddress {
                        let itemHead = UnsafeRawBufferPointer(start: pBase.advanced(by: itemPos), count: pHead.count - itemPos)
                        let completedKind = extractString(itemHead, key: codexTypeKey)
                        if (completedKind == "Reasoning" || completedKind == "AgentMessage"),
                           let startedAtMs = extractInt64(raw, key: codexStartedAtMsKey) {
                            timer.observeOutputItemStarted(startedAtMs)
                        }
                    }
                    return
                }
                guard evtType == "token_count" else { return }

            default:
                return
            }

            let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none)
            guard let row = try? decoder.decode(CodexRow.self, from: line),
                  let payload = row.payload,
                  payload.type == "token_count",
                  let info = payload.info else { return }

            let total = info.total_token_usage
            let last = info.last_token_usage

            let cumIn = max(0, total?.input_tokens ?? 0)
            let cumCached = max(0, total?.cached_input_tokens ?? 0)
            let cumCacheWrite = max(0, total?.cache_write_input_tokens ?? 0)
            let cumOut = max(0, total?.output_tokens ?? 0)

            let deltaIn: Int64
            let deltaCached: Int64
            let deltaCacheWrite: Int64
            let deltaOut: Int64
            if total != nil {
                if hasPrevious {
                    deltaIn = max(0, cumIn - prevInput)
                    deltaCached = max(0, cumCached - prevCached)
                    deltaCacheWrite = max(0, cumCacheWrite - prevCacheWrite)
                    deltaOut = max(0, cumOut - prevOutput)
                } else {
                    deltaIn = last != nil ? max(0, last?.input_tokens ?? 0) : cumIn
                    deltaCached = last != nil ? max(0, last?.cached_input_tokens ?? 0) : cumCached
                    deltaCacheWrite = last != nil ? max(0, last?.cache_write_input_tokens ?? 0) : cumCacheWrite
                    deltaOut = last != nil ? max(0, last?.output_tokens ?? 0) : cumOut
                }
                prevInput = cumIn
                prevCached = cumCached
                prevCacheWrite = cumCacheWrite
                prevOutput = cumOut
                hasPrevious = true
            } else if let last {
                deltaIn = max(0, last.input_tokens ?? 0)
                deltaCached = max(0, last.cached_input_tokens ?? 0)
                deltaCacheWrite = max(0, last.cache_write_input_tokens ?? 0)
                deltaOut = max(0, last.output_tokens ?? 0)
            } else {
                return
            }

            guard deltaIn > 0 || deltaOut > 0 else { return }
            let reqIn = last != nil ? max(0, last?.input_tokens ?? 0) : deltaIn
            let reqCached = min(reqIn, last != nil ? max(0, last?.cached_input_tokens ?? 0) : deltaCached)
            let rawReqCacheWrite = min(max(0, reqIn - reqCached), last != nil ? max(0, last?.cache_write_input_tokens ?? 0) : deltaCacheWrite)
            let reqOut = last != nil ? max(0, last?.output_tokens ?? 0) : deltaOut

            let normalizedAuth = sessionAuthMode?.lowercased()
                .replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: "_", with: "")
            let isAPIKeyBilling = (normalizedAuth == "apikey")
            let reqCacheWrite: Int64 = isAPIKeyBilling ? rawReqCacheWrite : 0
            let reqUncached = max(0, reqIn - reqCached - reqCacheWrite)

            var inputMultiplier = 1.0
            var outputMultiplier = 1.0
            if isAPIKeyBilling && reqIn > 272_000 && supportsLongContextTier(currentModel) {
                inputMultiplier *= 2.0
                outputMultiplier *= 1.5
            }
            let tierLower = currentServiceTier?.lowercased()
            let modelHasFastSuffix = currentModel?.lowercased().hasSuffix("-fast") == true
            if (tierLower == "priority" || tierLower == "fast") && !modelHasFastSuffix {
                inputMultiplier *= 2.0
                outputMultiplier *= 2.0
            } else if tierLower == "flex" || tierLower == "batch" {
                inputMultiplier *= 0.5
                outputMultiplier *= 0.5
            }

            guard let tsString = row.timestamp,
                  let ts = QuotaFormatters.parseISO8601(tsString)?.timeIntervalSince1970 else { return }
            let tcMs = Int64((ts * 1000.0).rounded())
            let timing = timer.finishRequest(
                tokenCountMs: tcMs,
                lastInput: last.map { max(0, $0.input_tokens ?? 0) },
                lastCached: last.map { max(0, $0.cached_input_tokens ?? 0) },
                lastOutput: last.map { max(0, $0.output_tokens ?? 0) }
            )

            events.append(UsageEvent(
                timestamp: ts,
                model: currentModel,
                uncachedInput: reqUncached,
                cachedInput: reqCached,
                cacheWrite5m: reqCacheWrite,
                output: reqOut,
                inputMultiplier: inputMultiplier,
                outputMultiplier: outputMultiplier,
                latencyMs: timing?.latencyMs,
                firstTokenMs: timing?.firstTokenMs,
                isExactTiming: false,
                accountID: sessionAccountID
            ))
        }
        return events
    }

    private struct ClaudeChainNode {
        let parent: String?
        let timestampMs: Int64?
        let isAttachment: Bool
    }

    private struct ClaudeMessageTiming {
        let firstParent: String?
        let requestRef: String?
        let startsAtFirstBlock: Bool
        let firstOutputMs: Int64?
        var endMs: Int64?
    }

    private static func parseClaudeSession(at path: String) -> [UsageEvent] {
        let decoder = JSONDecoder()
        var byMessageID: [String: UsageEvent] = [:]
        var anonymous: [UsageEvent] = []
        var chainNodes: [String: ClaudeChainNode] = [:]
        var apiRequests: [String: Int64] = [:]
        var messageTimings: [String: ClaudeMessageTiming] = [:]

        forEachMatchingLine(at: path, needles: [claudeUsageBytes, claudeApiRequestBytes, claudeUuidBytes]) { raw in
            guard let base = raw.baseAddress, raw.count > 0 else { return }

            // 1. Fast path for `api-request` rows (small lines recording exact request send timestamp).
            if containsBytes(raw, needle: claudeApiRequestBytes) && !containsBytes(raw, needle: claudeUsageBytes) {
                let head = UnsafeRawBufferPointer(start: base, count: min(raw.count, 512))
                if extractString(head, key: codexTypeKey) == "api-request" {
                    let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none)
                    if let reqRow = try? decoder.decode(ClaudeChainNodeRow.self, from: line),
                       reqRow.type == "api-request",
                       let reqID = reqRow.id, !reqID.isEmpty,
                       let tsStr = reqRow.timestamp,
                       let ts = QuotaFormatters.parseISO8601(tsStr)?.timeIntervalSince1970 {
                        apiRequests[reqID] = Int64((ts * 1000.0).rounded())
                    }
                    return
                }
            }

            // 2. Non-usage conversation chain rows (`user`, `attachment`, `system`, etc.) — zero-JSONDecoder on large lines.
            if !containsBytes(raw, needle: claudeUsageBytes) {
                if raw.count <= 4_096 {
                    let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none)
                    if let node = try? decoder.decode(ClaudeChainNodeRow.self, from: line),
                       let uuid = node.uuid, !uuid.isEmpty {
                        let tsMs = node.timestamp
                            .flatMap { QuotaFormatters.parseISO8601($0)?.timeIntervalSince1970 }
                            .map { Int64(($0 * 1000.0).rounded()) }
                        chainNodes[uuid] = ClaudeChainNode(
                            parent: node.parentUuid,
                            timestampMs: tsMs,
                            isAttachment: node.type == "attachment"
                        )
                    }
                } else {
                    let prefix = UnsafeRawBufferPointer(start: base, count: min(raw.count, 512))
                    let tailLen = min(raw.count, 2_048)
                    let tail = UnsafeRawBufferPointer(start: base.advanced(by: raw.count - tailLen), count: tailLen)
                    if let uuid = extractString(tail, key: claudeUuidKey) ?? extractString(prefix, key: claudeUuidKey),
                       !uuid.isEmpty {
                        let parent = extractString(prefix, key: claudeParentUuidKey) ?? extractString(tail, key: claudeParentUuidKey)
                        let tsMs = (extractString(tail, key: codexTimestampKey) ?? extractString(prefix, key: codexTimestampKey))
                            .flatMap { QuotaFormatters.parseISO8601($0)?.timeIntervalSince1970 }
                            .map { Int64(($0 * 1000.0).rounded()) }
                        let isAttach = extractString(tail, key: codexTypeKey) == "attachment"
                            || extractString(prefix, key: codexTypeKey) == "attachment"
                        chainNodes[uuid] = ClaudeChainNode(parent: parent, timestampMs: tsMs, isAttachment: isAttach)
                    }
                }
                return
            }

            // 3. Assistant usage rows.
            let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none)
            guard let row = try? decoder.decode(ClaudeRow.self, from: line) else { return }

            let ts = row.timestamp.flatMap { QuotaFormatters.parseISO8601($0)?.timeIntervalSince1970 }
            let tsMs = ts.map { Int64(($0 * 1000.0).rounded()) }
            if let uuid = row.uuid, !uuid.isEmpty {
                chainNodes[uuid] = ClaudeChainNode(
                    parent: row.parentUuid,
                    timestampMs: tsMs,
                    isAttachment: row.type == "attachment"
                )
            }

            guard let message = row.message, let usage = message.usage else { return }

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
            guard let ts else { return }

            let modelLower = (model ?? "").lowercased()
            let strippedModel = modelLower.replacingOccurrences(of: #"\[[^\]]+\]$"#, with: "", options: .regularExpression)
            let totalPromptTokens = input + cacheRead + effectiveCw5m + cw1h
            var rateMultiplier = 1.0
            if (strippedModel.hasPrefix("claude-haiku-5-5") || strippedModel.hasPrefix("claude-haiku-5.5")),
               totalPromptTokens > 100_000 {
                rateMultiplier *= 5.0
            }
            if usage.speed?.lowercased() == "fast", !strippedModel.hasSuffix("-fast") {
                rateMultiplier *= 2.0
            }
            if usage.inference_geo?.lowercased() == "us" {
                rateMultiplier *= 1.1
            }
            if usage.service_tier?.lowercased() == "batch" {
                rateMultiplier *= 0.5
            }

            let event = UsageEvent(
                timestamp: ts,
                model: (model?.isEmpty == false) ? model : nil,
                uncachedInput: input,
                cachedInput: cacheRead,
                cacheWrite5m: effectiveCw5m,
                cacheWrite1h: cw1h,
                output: output,
                inputMultiplier: rateMultiplier,
                outputMultiplier: rateMultiplier
            )
            if let messageID = message.id, !messageID.isEmpty {
                if let existing = byMessageID[messageID] {
                    if event.output >= existing.output { byMessageID[messageID] = event }
                } else {
                    byMessageID[messageID] = event
                }
                if var existingTiming = messageTimings[messageID] {
                    if let tsMs {
                        existingTiming.endMs = max(existingTiming.endMs ?? tsMs, tsMs)
                    }
                    messageTimings[messageID] = existingTiming
                } else {
                    let startsAtFirst = (row.apiBlockIndex == nil || row.apiBlockIndex == 0)
                    let firstOutMs: Int64? = {
                        guard startsAtFirst,
                              let tsMs,
                              let thinkMs = row.thinkingDurationMs, thinkMs > 0,
                              message.content?.type == "thinking" else { return nil }
                        return tsMs - thinkMs
                    }()
                    messageTimings[messageID] = ClaudeMessageTiming(
                        firstParent: row.parentUuid,
                        requestRef: row.requestRef,
                        startsAtFirstBlock: startsAtFirst,
                        firstOutputMs: firstOutMs,
                        endMs: tsMs
                    )
                }
            } else {
                anonymous.append(event)
            }
        }

        // Resolve per-message latency & TTFT using parentUuid chain + api-request timestamps.
        var results: [UsageEvent] = []
        results.reserveCapacity(byMessageID.count + anonymous.count)
        for (messageID, event) in byMessageID {
            var latencyMs: Int64?
            var firstTokenMs: Int64?
            if let timing = messageTimings[messageID],
               timing.startsAtFirstBlock,
               let endMs = timing.endMs {
                let chainStart: Int64? = {
                    var cursor = timing.firstParent
                    var hops = 0
                    while let id = cursor, hops < 32 {
                        hops += 1
                        guard let node = chainNodes[id] else { break }
                        if !node.isAttachment, let nodeTS = node.timestampMs {
                            return nodeTS
                        }
                        cursor = node.parent
                    }
                    return nil
                }()
                let sentMs = timing.requestRef.flatMap { apiRequests[$0] }
                let startMs: Int64? = {
                    switch (chainStart, sentMs) {
                    case let (c?, s?): return max(c, s)
                    case let (c?, nil): return c
                    case let (nil, s?): return s
                    case (nil, nil): return nil
                    }
                }()
                if let startMs, let lat = estimatedLatencyMs(startMs: startMs, endMs: endMs) {
                    latencyMs = lat
                    if let firstOut = timing.firstOutputMs {
                        firstTokenMs = estimatedFirstTokenMs(startMs: startMs, firstOutputMs: firstOut, latencyMs: lat)
                    }
                }
            }
            results.append(UsageEvent(
                timestamp: event.timestamp,
                model: event.model,
                uncachedInput: event.uncachedInput,
                cachedInput: event.cachedInput,
                cacheWrite5m: event.cacheWrite5m,
                cacheWrite1h: event.cacheWrite1h,
                output: event.output,
                inputMultiplier: event.inputMultiplier,
                outputMultiplier: event.outputMultiplier,
                latencyMs: latencyMs,
                firstTokenMs: firstTokenMs,
                isExactTiming: false
            ))
        }
        results.append(contentsOf: anonymous)
        return results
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

        // Overlay exact millisecond TTFT & streaming duration (plus fallback model ID) from Antigravity's
        // companion native conversation database `conversations/<sessionID>.db` when present.
        if !byStep.isEmpty {
            let nativeMap = readAntigravityNativeGenerations(
                transcriptPath: path,
                brainRoot: brainRoot,
                neededSteps: Set(byStep.keys)
            )
            if !nativeMap.isEmpty {
                for (step, native) in nativeMap {
                    guard let existing = byStep[step] else { continue }
                    let resolvedModel = existing.model ?? native.model
                    byStep[step] = UsageEvent(
                        timestamp: existing.timestamp,
                        model: resolvedModel,
                        uncachedInput: existing.uncachedInput,
                        cachedInput: existing.cachedInput,
                        cacheWrite5m: existing.cacheWrite5m,
                        cacheWrite1h: existing.cacheWrite1h,
                        output: existing.output,
                        latencyMs: native.latencyMs,
                        firstTokenMs: native.firstTokenMs,
                        isExactTiming: native.latencyMs != nil
                    )
                }
            }
        }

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
                        output: e.output,
                        latencyMs: e.latencyMs,
                        firstTokenMs: e.firstTokenMs,
                        isExactTiming: e.isExactTiming
                    )
                }
            }
        }
        return events
    }

    private struct AntigravityNativeGeneration {
        let model: String?
        let latencyMs: Int64?
        let firstTokenMs: Int64?
    }

    /// Reads exact `first_token_ms`, `streaming_ms` (`latency_ms = first_token + streaming`), and fallback model ID
    /// from Antigravity's native SQLite database `conversations/<sessionID>.db` (zero external protobuf dependency).
    private static func readAntigravityNativeGenerations(
        transcriptPath: String,
        brainRoot: String,
        neededSteps: Set<Int>
    ) -> [Int: AntigravityNativeGeneration] {
        let prefix = brainRoot.hasSuffix("/") ? brainRoot : (brainRoot + "/")
        guard transcriptPath.hasPrefix(prefix) else { return [:] }
        let remainder = transcriptPath.dropFirst(prefix.count)
        guard let slash = remainder.firstIndex(of: "/") else { return [:] }
        let sessionID = String(remainder[..<slash])
        guard !sessionID.isEmpty, !sessionID.contains("..") else { return [:] }

        let agyRoot = (brainRoot as NSString).deletingLastPathComponent
        let dbPath = agyRoot + "/conversations/" + sessionID + ".db"
        guard FileManager.default.isReadableFile(atPath: dbPath) else { return [:] }

        // Never block on a live Antigravity writer (busy_timeout = 0), and support closed WAL DBs without `-shm`.
        return withReadOnlySQLite(at: dbPath, busyTimeoutMs: 0) { db -> [Int: AntigravityNativeGeneration]? in
            var stepToGen: [Int: Int64] = [:]
            var neededGens: Set<Int64> = []
            var stepStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT idx, metadata FROM steps WHERE step_type = 15", -1, &stepStmt, nil) == SQLITE_OK,
                  let stepStmt else {
                return nil
            }
            defer { sqlite3_finalize(stepStmt) }
            while sqlite3_step(stepStmt) == SQLITE_ROW {
                let stepIdx = Int(sqlite3_column_int64(stepStmt, 0))
                guard neededSteps.contains(stepIdx),
                      let blobPtr = sqlite3_column_blob(stepStmt, 1) else { continue }
                let blobLen = Int(sqlite3_column_bytes(stepStmt, 1))
                guard blobLen > 0 else { continue }
                let bytes = UnsafeRawBufferPointer(start: blobPtr, count: blobLen)
                if let genIdx = decodeProtobufGenerationIndex(bytes) {
                    stepToGen[stepIdx] = genIdx
                    neededGens.insert(genIdx)
                }
            }
            guard !neededGens.isEmpty else { return [:] }

            var genByIndex: [Int64: AntigravityNativeGeneration] = [:]
            var genStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT idx, data FROM gen_metadata", -1, &genStmt, nil) == SQLITE_OK,
               let genStmt {
                defer { sqlite3_finalize(genStmt) }
                while sqlite3_step(genStmt) == SQLITE_ROW {
                    let genIdx = sqlite3_column_int64(genStmt, 0)
                    guard neededGens.contains(genIdx),
                          let blobPtr = sqlite3_column_blob(genStmt, 1) else { continue }
                    let blobLen = Int(sqlite3_column_bytes(genStmt, 1))
                    guard blobLen > 0 else { continue }
                    let bytes = UnsafeRawBufferPointer(start: blobPtr, count: blobLen)
                    if let parsed = decodeProtobufGenerationMetadata(bytes) {
                        genByIndex[genIdx] = parsed
                    }
                }
            }

            var result: [Int: AntigravityNativeGeneration] = [:]
            for (stepIdx, genIdx) in stepToGen {
                if let gen = genByIndex[genIdx] {
                    result[stepIdx] = gen
                }
            }
            return result
        } ?? [:]
    }

    private static func readProtobufVarint(_ buf: UnsafeRawBufferPointer, pos: inout Int) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while pos < buf.count && shift < 64 {
            let b = buf[pos]
            pos += 1
            value |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 { return value }
            shift += 7
        }
        return nil
    }

    private static func forEachProtobufField(
        _ buf: UnsafeRawBufferPointer,
        body: (_ fieldNumber: UInt64, _ wireType: UInt64, _ varintValue: UInt64, _ slice: UnsafeRawBufferPointer) -> Void
    ) {
        guard let base = buf.baseAddress else { return }
        var pos = 0
        while pos < buf.count {
            guard let tag = readProtobufVarint(buf, pos: &pos) else { break }
            let fieldNumber = tag >> 3
            let wireType = tag & 0x07
            guard fieldNumber > 0 else { break }
            switch wireType {
            case 0:
                guard let v = readProtobufVarint(buf, pos: &pos) else { return }
                body(fieldNumber, wireType, v, UnsafeRawBufferPointer(start: nil, count: 0))
            case 1:
                guard pos + 8 <= buf.count else { return }
                let slice = UnsafeRawBufferPointer(start: base.advanced(by: pos), count: 8)
                pos += 8
                body(fieldNumber, wireType, 0, slice)
            case 2:
                guard let len64 = readProtobufVarint(buf, pos: &pos) else { return }
                let len = Int(len64)
                guard len >= 0, pos + len <= buf.count else { return }
                let slice = UnsafeRawBufferPointer(start: base.advanced(by: pos), count: len)
                pos += len
                body(fieldNumber, wireType, 0, slice)
            case 5:
                guard pos + 4 <= buf.count else { return }
                let slice = UnsafeRawBufferPointer(start: base.advanced(by: pos), count: 4)
                pos += 4
                body(fieldNumber, wireType, 0, slice)
            default:
                return
            }
        }
    }

    /// `StepMetadata` tag 20 (`GenerationReference`) -> tag 3 (`uint64 index`, defaults to 0 when present but omitted).
    private static func decodeProtobufGenerationIndex(_ buf: UnsafeRawBufferPointer) -> Int64? {
        var found: Int64?
        forEachProtobufField(buf) { field, wire, _, slice in
            guard field == 20, wire == 2 else { return }
            var index: UInt64 = 0
            forEachProtobufField(slice) { gField, gWire, gVal, _ in
                if gField == 3, gWire == 0 { index = gVal }
            }
            if index <= UInt64(Int64.max) {
                found = Int64(index)
            }
        }
        return found
    }

    /// `google.protobuf.Duration` -> milliseconds (`tag 1: int64 seconds`, `tag 2: int32 nanos`).
    private static func decodeProtobufDurationMs(_ buf: UnsafeRawBufferPointer) -> Int64? {
        var seconds: Int64 = 0
        var nanos: Int64 = 0
        forEachProtobufField(buf) { field, wire, val, _ in
            guard wire == 0 else { return }
            if field == 1 {
                seconds = Int64(bitPattern: val)
            } else if field == 2 {
                nanos = Int64(bitPattern: val)
            }
        }
        let (secMs, overflow1) = seconds.multipliedReportingOverflow(by: 1_000)
        guard !overflow1 else { return nil }
        let (totalMs, overflow2) = secMs.addingReportingOverflow(nanos / 1_000_000)
        guard !overflow2, totalMs >= 0 else { return nil }
        return totalMs
    }

    /// `GenerationMetadata` tag 1 (`Response`) -> tag 11 (`first_token`), tag 12 (`streaming`), tag 21 (`model_id`), tag 19 (`model`).
    private static func decodeProtobufGenerationMetadata(_ buf: UnsafeRawBufferPointer) -> AntigravityNativeGeneration? {
        var firstTokenMs: Int64?
        var streamingMs: Int64?
        var tieredModel: String?
        var baseModel: String?

        forEachProtobufField(buf) { field, wire, _, slice in
            guard field == 1, wire == 2 else { return }
            forEachProtobufField(slice) { rField, rWire, _, rSlice in
                guard rWire == 2 else { return }
                switch rField {
                case 11:
                    if let ms = decodeProtobufDurationMs(rSlice) { firstTokenMs = ms }
                case 12:
                    if let ms = decodeProtobufDurationMs(rSlice) { streamingMs = ms }
                case 19:
                    if let base = rSlice.baseAddress, rSlice.count > 0 {
                        let s = String(decoding: UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: rSlice.count), as: UTF8.self)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !s.isEmpty { baseModel = s }
                    }
                case 21:
                    if let base = rSlice.baseAddress, rSlice.count > 0 {
                        let s = String(decoding: UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: rSlice.count), as: UTF8.self)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !s.isEmpty { tieredModel = s }
                    }
                default:
                    break
                }
            }
        }

        let orchestratorAlias: String? = {
            switch baseModel?.lowercased() {
            case "gemini-pro-orchestrator": return "gemini-4-carbon"
            case "gemini-pro-orchestrator-argon", "gemini-pro-orchestrator-g1-pro": return "gemini-4-argon"
            case "gemini-pro-orchestrator-neon": return "gemini-4-neon"
            case "gemini-flash-worker-agy": return "gemini-4-hydrogen"
            default: return nil
            }
        }()

        let rawChosen: String? = {
            let candidates = [tieredModel, orchestratorAlias, baseModel]
            for c in candidates {
                guard let c, !c.isEmpty, c.lowercased() != "unknown" else { continue }
                if let normalized = normalizeAntigravityModelName(c) {
                    if orchestratorAlias != nil && (normalized.contains("orchestrator") || normalized == "gemini-flash" || normalized == "gemini-flash-worker-agy") {
                        continue
                    }
                    return normalized
                }
            }
            return orchestratorAlias
        }()

        var latencyMs: Int64?
        var resolvedTTFT: Int64?
        if let ft = firstTokenMs, let st = streamingMs {
            let (sum, overflow) = ft.addingReportingOverflow(st)
            if !overflow, sum > 0, sum <= maxPlausibleLatencyMs {
                latencyMs = sum
                resolvedTTFT = ft
            }
        }

        guard rawChosen != nil || latencyMs != nil else { return nil }
        return AntigravityNativeGeneration(model: rawChosen, latencyMs: latencyMs, firstTokenMs: resolvedTTFT)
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

        func scaled(by factor: Double) -> TokenRates {
            TokenRates(
                input: input * factor,
                cacheRead: cacheRead * factor,
                cacheWrite5m: cacheWrite5m * factor,
                cacheWrite1h: cacheWrite1h * factor,
                output: output * factor
            )
        }
    }

    private static func eventCostUSD(_ event: UsageEvent, rates: TokenRates) -> Double {
        let inputCost = (
            Double(event.uncachedInput) * rates.input +
            Double(event.cachedInput) * rates.cacheRead +
            Double(event.cacheWrite5m) * rates.cacheWrite5m +
            Double(event.cacheWrite1h) * rates.cacheWrite1h
        ) * event.inputMultiplier
        let outputCost = Double(event.output) * rates.output * event.outputMultiplier
        return (inputCost + outputCost) / 1_000_000.0
    }

    private static func normalizeOpenAIModelName(_ rawModel: String) -> String {
        var normalized = rawModel
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(-\d{4}-\d{2}-\d{2}|-\d{8})$"#, with: "", options: .regularExpression)
        if normalized.hasSuffix("-fast") {
            normalized = String(normalized.dropLast("-fast".count))
        }
        return normalized
    }

    /// OpenAI models that bill long-context requests (>272K input tokens) at 2x input/cache and 1.5x output on API billing.
    private static func supportsLongContextTier(_ rawModel: String?) -> Bool {
        guard let rawModel, !rawModel.isEmpty else { return false }
        let normalized = normalizeOpenAIModelName(rawModel)
        switch normalized {
        case "gpt-6.3-astra", "gpt-6.3-astra-law", "gpt-6.3-astra-healthcare",
             "gpt-6.2-astra", "gpt-6.2-astra-law", "gpt-6.2-sol",
             "gpt-6.1-sol", "gpt-6.1-terra",
             "gpt-6-astra", "gpt-6-astra-law", "gpt-6-sol", "gpt-6-luna",
             "gpt-5.6-sol", "gpt-5.6", "gpt-daybreak-blue-latest",
             "gpt-5.6-terra", "gpt-5.6-luna",
             "gpt-5.5", "gpt-5.4":
            return true
        default:
            return normalized.hasPrefix("gpt-6")
        }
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
                let cost = eventCostUSD(event, rates: rates)
                usd += cost
                pricedTokens += tokens
                bucketUSD[idx] += cost
                let prev = modelTotals[model] ?? (0, 0)
                modelTotals[model] = (prev.usd + cost, prev.tokens + tokens)
            } else {
                unpricedTokens += tokens
            }
        }

        let overallPerf = computePerformanceStats(from: events)
        let perModelPerf = computePerModelPerformanceStats(from: events)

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
            .map { key, val -> ModelUsageShare in
                let mp = perModelPerf[key]
                return ModelUsageShare(
                    name: key,
                    usd: val.usd,
                    tokens: val.tokens,
                    ttftMedianMs: mp?.ttftMedianMs,
                    tps: mp?.tps,
                    isTimingEstimated: mp?.isEstimated ?? true
                )
            }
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
            performance: overallPerf,
            routedUsage: routedUsage,
            periodStart: resolvedStart.map { Date(timeIntervalSince1970: $0) },
            periodEnd: Date(timeIntervalSince1970: now),
            computedAt: Date(timeIntervalSince1970: now)
        )
    }

    private static func computePerModelPerformanceStats(from events: [UsageEvent]) -> [String: PerformanceStats] {
        var byModel: [String: [UsageEvent]] = [:]
        for event in events {
            guard event.latencyMs != nil || event.firstTokenMs != nil,
                  let model = event.model, !model.isEmpty else { continue }
            byModel[model, default: []].append(event)
        }
        var out: [String: PerformanceStats] = [:]
        out.reserveCapacity(byModel.count)
        for (model, modelEvents) in byModel {
            let stats = computePerformanceStats(from: modelEvents)
            if stats.hasAnyMetric {
                out[model] = stats
            }
        }
        return out
    }

    /// Computes median TTFT, P95 TTFT, and weighted aggregate TPS (`Σ output ÷ Σ duration`)
    /// matching CC Switch's exact eligibility thresholds and keeping exact vs estimated populations separate.
    private static func computePerformanceStats(from events: [UsageEvent]) -> PerformanceStats {
        var exactTTFTs: [Int64] = []
        var exactSpeedOut: Int64 = 0
        var exactSpeedGenMs: Int64 = 0
        var exactSpeedCount = 0

        var estTTFTs: [Int64] = []
        var estSpeedOut: Int64 = 0
        var estSpeedDurMs: Int64 = 0
        var estSpeedCount = 0

        for event in events {
            if event.isExactTiming {
                if let ft = event.firstTokenMs, ft >= 0 {
                    exactTTFTs.append(ft)
                    if let lat = event.latencyMs {
                        let genMs = lat - ft
                        if event.output >= exactSpeedMinOutputTokens,
                           genMs >= exactSpeedMinGenerationMs,
                           event.output * 1_000 <= speedMaxTPS * genMs {
                            exactSpeedOut += event.output
                            exactSpeedGenMs += genMs
                            exactSpeedCount += 1
                        }
                    }
                }
            } else {
                if let ft = event.firstTokenMs, ft > 0 {
                    estTTFTs.append(ft)
                }
                if let lat = event.latencyMs,
                   event.output >= estSpeedMinOutputTokens,
                   lat >= estSpeedMinDurationMs,
                   event.output * 1_000 <= speedMaxTPS * lat {
                    estSpeedOut += event.output
                    estSpeedDurMs += lat
                    estSpeedCount += 1
                }
            }
        }

        let useExact = !exactTTFTs.isEmpty || exactSpeedCount > 0
        let ttftSamples = useExact ? exactTTFTs : estTTFTs
        let speedOut = useExact ? exactSpeedOut : estSpeedOut
        let speedMs = useExact ? exactSpeedGenMs : estSpeedDurMs
        let speedCount = useExact ? exactSpeedCount : estSpeedCount

        let (medianMs, p95Ms): (Double?, Double?) = {
            guard !ttftSamples.isEmpty else { return (nil, nil) }
            let sorted = ttftSamples.sorted()
            let n = sorted.count
            let med: Double = n % 2 == 1
                ? Double(sorted[n / 2])
                : Double(sorted[n / 2 - 1] + sorted[n / 2]) / 2.0
            let p95Idx = min(n - 1, Int((Double(n - 1) * 0.95).rounded()))
            return (med, Double(sorted[p95Idx]))
        }()

        let tps: Double? = (speedOut > 0 && speedMs > 0)
            ? (Double(speedOut) / (Double(speedMs) / 1_000.0))
            : nil

        return PerformanceStats(
            ttftMedianMs: medianMs,
            ttftP95Ms: p95Ms,
            ttftSampleCount: ttftSamples.count,
            tps: tps,
            speedOutputTokens: speedOut,
            speedDurationMs: speedMs,
            speedSampleCount: speedCount,
            isEstimated: !useExact
        )
    }

    /// Reference Standard USD rates per 1M tokens (2026-12-22 catalog, incl. Claude Opus/Sonnet 5.6, Haiku 5.5, GPT-6.3 Astra).
    private static func ratesForModel(_ rawModel: String) -> TokenRates? {
        var normalized = rawModel
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\[[^\]]+\]$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(-\d{4}-\d{2}-\d{2}|-\d{8})$"#, with: "", options: .regularExpression)

        var tierMultiplier = 1.0
        if normalized.hasSuffix("-fast") {
            normalized = String(normalized.dropLast("-fast".count))
                .replacingOccurrences(of: #"(-\d{4}-\d{2}-\d{2}|-\d{8})$"#, with: "", options: .regularExpression)
            tierMultiplier = 2.0
        }

        guard let base = baseRatesForModel(normalized) else { return nil }
        return tierMultiplier == 1.0 ? base : base.scaled(by: tierMultiplier)
    }

    private static func baseRatesForModel(_ normalized: String) -> TokenRates? {
        switch normalized {
        case "gpt-6.3-astra", "gpt-6.3-astra-law", "gpt-6.3-astra-healthcare":
            return TokenRates(input: 8.00, cacheRead: 0.40, cacheWrite5m: 10.00, cacheWrite1h: 20.00, output: 40.00)
        case "gpt-6.2-astra", "gpt-6.2-astra-law":
            return TokenRates(input: 8.00, cacheRead: 0.40, cacheWrite5m: 10.00, cacheWrite1h: 20.00, output: 40.00)
        case "gpt-6.2-sol", "gpt-6.1-sol":
            return TokenRates(input: 2.00, cacheRead: 0.10, cacheWrite5m: 2.50, cacheWrite1h: 5.00, output: 10.00)
        case "gpt-6.1-terra":
            return TokenRates(input: 1.00, cacheRead: 0.05, cacheWrite5m: 1.25, cacheWrite1h: 2.50, output: 5.00)
        case "gpt-6-astra", "gpt-6-astra-law", "gpt-6-rosalind-research":
            return TokenRates(input: 10.00, cacheRead: 1.00, cacheWrite5m: 12.50, cacheWrite1h: 25.00, output: 50.00)
        case "gpt-6-sol":
            return TokenRates(input: 2.00, cacheRead: 0.20, cacheWrite5m: 2.50, cacheWrite1h: 5.00, output: 10.00)
        case "gpt-6-luna":
            return TokenRates(input: 0.10, cacheRead: 0.01, cacheWrite5m: 0.125, cacheWrite1h: 0.25, output: 0.50)
        case "gpt-5.6-sol", "gpt-5.6", "gpt-daybreak-blue-latest":
            return TokenRates(input: 4.00, cacheRead: 0.40, cacheWrite5m: 5.00, cacheWrite1h: 10.00, output: 20.00)
        case "gpt-5.6-terra":
            return TokenRates(input: 2.00, cacheRead: 0.20, cacheWrite5m: 2.50, cacheWrite1h: 5.00, output: 12.00)
        case "gpt-5.6-luna":
            return TokenRates(input: 0.20, cacheRead: 0.02, cacheWrite5m: 0.25, cacheWrite1h: 0.50, output: 1.20)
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

        // Anthropic Claude official pricing (2026-12-22): https://platform.claude.com/docs/en/about-claude/pricing
        if normalized.hasPrefix("claude-fable-5-2") || normalized.hasPrefix("claude-fable-5.2")
            || normalized.hasPrefix("claude-mythos-5-2") || normalized.hasPrefix("claude-mythos-5.2") {
            return TokenRates(input: 8.00, cacheRead: 0.20, cacheWrite5m: 10.00, cacheWrite1h: 16.00, output: 40.00)
        }
        if normalized.hasPrefix("claude-fable-5-1") || normalized.hasPrefix("claude-fable-5.1")
            || normalized.hasPrefix("claude-mythos-5-1") || normalized.hasPrefix("claude-mythos-5.1") {
            return TokenRates(input: 10.00, cacheRead: 0.25, cacheWrite5m: 12.50, cacheWrite1h: 20.00, output: 50.00)
        }
        if normalized.hasPrefix("claude-fable-5") || normalized.hasPrefix("claude-mythos-5") {
            return TokenRates(input: 10.00, cacheRead: 1.00, cacheWrite5m: 12.50, cacheWrite1h: 20.00, output: 50.00)
        }
        if normalized.hasPrefix("claude-fable") || normalized.hasPrefix("claude-mythos") {
            return TokenRates(input: 10.00, cacheRead: 0.25, cacheWrite5m: 12.50, cacheWrite1h: 20.00, output: 50.00)
        }
        if normalized.hasPrefix("claude-opus-5-6") || normalized.hasPrefix("claude-opus-5.6")
            || normalized.hasPrefix("claude-opus-5-5") || normalized.hasPrefix("claude-opus-5.5") {
            return TokenRates(input: 4.00, cacheRead: 0.20, cacheWrite5m: 5.00, cacheWrite1h: 8.00, output: 20.00)
        }
        if normalized.hasPrefix("claude-opus-5")
            || normalized.hasPrefix("claude-opus-4-8") || normalized.hasPrefix("claude-opus-4.8")
            || normalized.hasPrefix("claude-opus-4-7") || normalized.hasPrefix("claude-opus-4.7")
            || normalized.hasPrefix("claude-opus-4-6") || normalized.hasPrefix("claude-opus-4.6")
            || normalized.hasPrefix("claude-opus-4-5") || normalized.hasPrefix("claude-opus-4.5") {
            return TokenRates(input: 5.00, cacheRead: 0.50, cacheWrite5m: 6.25, cacheWrite1h: 10.00, output: 25.00)
        }
        if normalized.hasPrefix("claude-opus-4") || normalized.hasPrefix("claude-3-opus") {
            return TokenRates(input: 15.00, cacheRead: 1.50, cacheWrite5m: 18.75, cacheWrite1h: 30.00, output: 75.00)
        }
        if normalized.hasPrefix("claude-sonnet-5-6") || normalized.hasPrefix("claude-sonnet-5.6")
            || normalized.hasPrefix("claude-sonnet-5-5") || normalized.hasPrefix("claude-sonnet-5.5") {
            return TokenRates(input: 2.00, cacheRead: 0.10, cacheWrite5m: 2.50, cacheWrite1h: 4.00, output: 10.00)
        }
        if normalized.hasPrefix("claude-sonnet-5") {
            return TokenRates(input: 2.00, cacheRead: 0.20, cacheWrite5m: 2.50, cacheWrite1h: 4.00, output: 10.00)
        }
        if normalized.hasPrefix("claude-sonnet") || normalized.hasPrefix("claude-3-7-sonnet") || normalized.hasPrefix("claude-3-5-sonnet") {
            return TokenRates(input: 3.00, cacheRead: 0.30, cacheWrite5m: 3.75, cacheWrite1h: 6.00, output: 15.00)
        }
        if normalized.hasPrefix("claude-haiku-5-5") || normalized.hasPrefix("claude-haiku-5.5") {
            // Base rates for prompts <= 100K tokens; > 100K applies a 5x multiplier in parseClaudeSession.
            return TokenRates(input: 0.10, cacheRead: 0.01, cacheWrite5m: 0.125, cacheWrite1h: 0.20, output: 0.50)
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
        if normalized.hasPrefix("gpt-6") && normalized.contains("astra") {
            return TokenRates(input: 8.00, cacheRead: 0.40, cacheWrite5m: 10.00, cacheWrite1h: 20.00, output: 40.00)
        }
        if normalized.hasPrefix("gpt-6") && normalized.contains("sol") {
            return TokenRates(input: 2.00, cacheRead: 0.10, cacheWrite5m: 2.50, cacheWrite1h: 5.00, output: 10.00)
        }
        if normalized.hasPrefix("gpt-6") && normalized.contains("terra") {
            return TokenRates(input: 1.00, cacheRead: 0.05, cacheWrite5m: 1.25, cacheWrite1h: 2.50, output: 5.00)
        }
        if normalized.hasPrefix("gpt-6") && normalized.contains("luna") {
            return TokenRates(input: 0.10, cacheRead: 0.01, cacheWrite5m: 0.125, cacheWrite1h: 0.25, output: 0.50)
        }
        if normalized.hasPrefix("gpt-6") {
            return TokenRates(input: 2.00, cacheRead: 0.20, cacheWrite5m: 2.50, cacheWrite1h: 5.00, output: 10.00)
        }
        if normalized.hasPrefix("gpt-5") {
            return TokenRates(input: 1.25, cacheRead: 0.125, cacheWrite5m: 1.25, cacheWrite1h: 1.25, output: 10.00)
        }
        return nil
    }
}
