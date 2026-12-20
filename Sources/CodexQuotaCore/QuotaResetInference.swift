import Foundation

/// Quota window cadence supported across Codex, Antigravity (AGY), and Claude.
public enum QuotaWindowPeriod: String, Codable, CaseIterable, Hashable, Sendable {
    case fiveHours = "5h"
    case weekly

    public var duration: TimeInterval {
        switch self {
        case .fiveHours: return 5 * 60 * 60
        case .weekly: return 7 * 24 * 60 * 60
        }
    }

    public var shortTitle: String {
        switch self {
        case .fiveHours: return "5h"
        case .weekly: return "每周"
        }
    }

    public var zhTitle: String {
        switch self {
        case .fiveHours: return "5 小时"
        case .weekly: return "每周"
        }
    }
}

/// Classification of observed or inferred quota reset events.
public enum QuotaResetEventKind: String, Codable, Equatable, Hashable, Sendable {
    /// Previously known official `resetsAt` passed before the new observation.
    case scheduledResetPassed
    /// Official `resetsAt` shifted forward by >= 30 minutes (new window started).
    case windowRolledOver
    /// Remaining quota jumped sharply (e.g. +15% to >=50%, or +20%) unexpectedly before scheduled reset.
    case quotaSurge
    /// Cached reading had no `resetsAt` and elapsed time exceeded full window duration.
    case elapsedWindowInferred
}

/// Persisted record of a detected quota reset or unexpected quota surge for a specific account & window.
public struct QuotaResetEvent: Codable, Equatable, Hashable, Sendable {
    public let period: QuotaWindowPeriod
    public let kind: QuotaResetEventKind
    public let detectedAt: Date
    public let estimatedResetAt: Date
    public let previousRemainingPercent: Double?
    public let newRemainingPercent: Double?
    public let previousObservedAt: Date?
    public let previousResetsAt: Date?
    public let newResetsAt: Date?

    public init(
        period: QuotaWindowPeriod,
        kind: QuotaResetEventKind,
        detectedAt: Date,
        estimatedResetAt: Date,
        previousRemainingPercent: Double? = nil,
        newRemainingPercent: Double? = nil,
        previousObservedAt: Date? = nil,
        previousResetsAt: Date? = nil,
        newResetsAt: Date? = nil
    ) {
        self.period = period
        self.kind = kind
        self.detectedAt = detectedAt
        self.estimatedResetAt = estimatedResetAt
        self.previousRemainingPercent = previousRemainingPercent
        self.newRemainingPercent = newRemainingPercent
        self.previousObservedAt = previousObservedAt
        self.previousResetsAt = previousResetsAt
        self.newResetsAt = newResetsAt
    }

    public var deltaPercent: Double? {
        guard let prev = previousRemainingPercent, let next = newRemainingPercent else { return nil }
        return next - prev
    }

    public var summaryZh: String {
        switch kind {
        case .quotaSurge:
            if let prev = previousRemainingPercent, let next = newRemainingPercent {
                let delta = Int((next - prev).rounded())
                return "\(period.zhTitle)额度突增 +\(delta)%（\(Int(prev.rounded()))% → \(Int(next.rounded()))%），推算已提前重置"
            }
            return "\(period.zhTitle)检测到额度突增，推算已重置"
        case .windowRolledOver:
            if let prev = previousRemainingPercent, let next = newRemainingPercent, next - prev >= 10 {
                return "\(period.zhTitle)周期已滚动重置（\(Int(prev.rounded()))% → \(Int(next.rounded()))%）"
            }
            return "\(period.zhTitle)已进入新重置周期"
        case .scheduledResetPassed:
            return "\(period.zhTitle)已过已知重置点，额度已重置"
        case .elapsedWindowInferred:
            return "\(period.zhTitle)距上次记录已满周期，推算已重置"
        }
    }
}

/// Per-account learned reset anchors, observed cadences, and recent reset/surge timeline.
public struct AccountResetMemory: Codable, Equatable, Sendable {
    public var lastKnownFiveHourResetAt: Date?
    public var lastKnownWeeklyResetAt: Date?
    /// Observed gaps between consecutive official weekly resets (in seconds, typically ~7 days).
    public var observedWeeklyIntervals: [TimeInterval]
    /// Recent detected reset / surge events (capped to 20).
    public var recentEvents: [QuotaResetEvent]
    /// Cycle-start override triggered by an unexpected 5h quota surge before official `resetsAt` rolled over.
    public var lastSurgeCycleStartFiveHour: Date?
    /// Cycle-start override triggered by an unexpected weekly quota surge before official `resetsAt` rolled over.
    public var lastSurgeCycleStartWeekly: Date?

    public init(
        lastKnownFiveHourResetAt: Date? = nil,
        lastKnownWeeklyResetAt: Date? = nil,
        observedWeeklyIntervals: [TimeInterval] = [],
        recentEvents: [QuotaResetEvent] = [],
        lastSurgeCycleStartFiveHour: Date? = nil,
        lastSurgeCycleStartWeekly: Date? = nil
    ) {
        self.lastKnownFiveHourResetAt = lastKnownFiveHourResetAt
        self.lastKnownWeeklyResetAt = lastKnownWeeklyResetAt
        self.observedWeeklyIntervals = observedWeeklyIntervals
        self.recentEvents = recentEvents
        self.lastSurgeCycleStartFiveHour = lastSurgeCycleStartFiveHour
        self.lastSurgeCycleStartWeekly = lastSurgeCycleStartWeekly
    }

    public func lastKnownResetAt(for period: QuotaWindowPeriod) -> Date? {
        switch period {
        case .fiveHours: return lastKnownFiveHourResetAt
        case .weekly: return lastKnownWeeklyResetAt
        }
    }

    public mutating func setLastKnownResetAt(_ date: Date?, for period: QuotaWindowPeriod) {
        guard let date else { return }
        switch period {
        case .fiveHours:
            if lastKnownFiveHourResetAt == nil || date > lastKnownFiveHourResetAt! {
                lastKnownFiveHourResetAt = date
            }
        case .weekly:
            if lastKnownWeeklyResetAt == nil || date > lastKnownWeeklyResetAt! {
                lastKnownWeeklyResetAt = date
            }
        }
    }

    public func lastSurgeCycleStart(for period: QuotaWindowPeriod) -> Date? {
        switch period {
        case .fiveHours: return lastSurgeCycleStartFiveHour
        case .weekly: return lastSurgeCycleStartWeekly
        }
    }

    public mutating func setLastSurgeCycleStart(_ date: Date?, for period: QuotaWindowPeriod) {
        switch period {
        case .fiveHours: lastSurgeCycleStartFiveHour = date
        case .weekly: lastSurgeCycleStartWeekly = date
        }
    }

    public func latestSurge(
        for period: QuotaWindowPeriod,
        within maxAge: TimeInterval = 48 * 3600,
        now: Date = Date()
    ) -> QuotaResetEvent? {
        recentEvents
            .filter { $0.period == period && $0.kind == .quotaSurge && now.timeIntervalSince($0.detectedAt) <= maxAge }
            .max { $0.detectedAt < $1.detectedAt }
    }

    public func latestEvent(
        for period: QuotaWindowPeriod,
        within maxAge: TimeInterval = 7 * 86_400,
        now: Date = Date()
    ) -> QuotaResetEvent? {
        recentEvents
            .filter { $0.period == period && now.timeIntervalSince($0.detectedAt) <= maxAge }
            .max { $0.detectedAt < $1.detectedAt }
    }

    /// Learned cadence duration for weekly resets (median of observed ~7d intervals, falling back to exact 7d).
    public func effectiveDuration(for period: QuotaWindowPeriod) -> TimeInterval {
        guard period == .weekly, !observedWeeklyIntervals.isEmpty else {
            return period.duration
        }
        let sorted = observedWeeklyIntervals.sorted()
        return sorted[sorted.count / 2]
    }
}

/// Raw snapshot observation for a single `(account, period)` window.
public struct QuotaWindowObservation: Equatable, Sendable {
    public let period: QuotaWindowPeriod
    public let remainingPercent: Double
    public let observedAt: Date
    public let resetsAt: Date?

    public init(
        period: QuotaWindowPeriod,
        remainingPercent: Double,
        observedAt: Date,
        resetsAt: Date?
    ) {
        self.period = period
        self.remainingPercent = max(0, min(100, remainingPercent))
        self.observedAt = observedAt
        self.resetsAt = resetsAt
    }
}

/// Evaluated state of a quota window combining official live readings, offline reset inference,
/// local post-reset activity checks, and unexpected quota surge detection.
public struct QuotaWindowProjection: Equatable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        /// Authoritative live/fresh reading whose window has not elapsed.
        case live
        /// Cached reading whose known `resetsAt` has passed with no subsequent local spend.
        case inferredResetPassed
        /// Cached reading without `resetsAt` whose age exceeds full window duration (5h / 7d).
        case inferredResetElapsed
        /// Window reset is inferred, AND local logs confirm new spend after `inferredResetAt`.
        case inferredResetWithLocalSpend
        /// No quota snapshot exists yet, but local activity logs show inactivity >= full window duration.
        case inferredFromHistoryOnly
        /// No snapshot and recent local activity exists within the window — cannot safely infer 100%.
        case unknownPending
    }

    public let period: QuotaWindowPeriod
    public let status: Status
    /// Effective remaining % to display (live value, or inferred ~100% / spend-adjusted estimate).
    public let effectiveRemainingPercent: Double?
    /// Last authoritative observed remaining % (nil if no snapshot ever recorded).
    public let rawRemainingPercent: Double?
    public let rawObservedAt: Date?
    public let officialResetsAt: Date?
    /// Inferred timestamp when the most recent reset occurred.
    public let inferredResetAt: Date?
    /// Estimated next reset timestamp (projected cadence or upper bound from last local activity).
    public let estimatedNextResetAt: Date?
    public let nextResetIsEstimate: Bool
    /// Recent unexpected quota surge detected on this window (within 48h).
    public let recentSurge: QuotaResetEvent?
    /// Short badge text for ring card / pill / dashboard (nil for ordinary live readings).
    public let badgeText: String?
    /// Concise single-line reset caption for UI cards.
    public let resetCaption: String
    /// Full human-readable evidence string for hover tooltips & diagnostics.
    public let detailExplanation: String

    public var isEstimated: Bool {
        status != .live
    }

    public var hasDisplayableValue: Bool {
        effectiveRemainingPercent != nil || estimatedNextResetAt != nil
    }
}

/// Pure, deterministic quota reset inference and anomaly detection engine.
public enum QuotaResetInference {
    /// Minimum jump in remaining % to qualify as an unexpected quota surge.
    public static let surgeMinDeltaWithHighFloor: Double = 15.0
    public static let surgeHighFloor: Double = 50.0
    public static let surgeUnconditionalMinDelta: Double = 20.0
    /// Minimum forward shift in `resetsAt` to consider a new official window started.
    public static let rolloverMinShiftSeconds: TimeInterval = 30 * 60

    /// Compares a newly arrived observation against the previous stored observation for the same
    /// `(provider, accountID, period)`, updating `AccountResetMemory` and detecting scheduled rollovers
    /// or unexpected quota surges ("额度突然暴增").
    public static func recordObservation(
        previous: QuotaWindowObservation?,
        current: QuotaWindowObservation,
        memory existingMemory: AccountResetMemory?
    ) -> (memory: AccountResetMemory, event: QuotaResetEvent?) {
        var memory = existingMemory ?? AccountResetMemory()
        let period = current.period

        // Record latest known official reset anchor.
        defer {
            if let resetsAt = current.resetsAt {
                memory.setLastKnownResetAt(resetsAt, for: period)
            }
        }

        guard let previous else {
            return (memory, nil)
        }

        // Ignore duplicate or out-of-order replays.
        let dt = current.observedAt.timeIntervalSince(previous.observedAt)
        let resetsShiftedForward: Bool = {
            guard let oldR = previous.resetsAt, let newR = current.resetsAt else { return false }
            return newR.timeIntervalSince(oldR) >= rolloverMinShiftSeconds
        }()
        guard dt >= 10 || resetsShiftedForward else {
            return (memory, nil)
        }

        let delta = current.remainingPercent - previous.remainingPercent
        let isBigJump = (delta >= surgeMinDeltaWithHighFloor && current.remainingPercent >= surgeHighFloor)
            || delta >= surgeUnconditionalMinDelta

        let prevResetKnown = previous.resetsAt ?? memory.lastKnownResetAt(for: period)
        let scheduledResetPassed = prevResetKnown.map { current.observedAt >= $0.addingTimeInterval(-60) } ?? false
        let elapsedFullWindow = dt >= period.duration

        // Track observed weekly reset cadence when official reset timestamp rolls forward cleanly.
        if period == .weekly,
           let oldR = previous.resetsAt,
           let newR = current.resetsAt {
            let gap = newR.timeIntervalSince(oldR)
            if gap >= 6.5 * 86_400 && gap <= 7.5 * 86_400 {
                memory.observedWeeklyIntervals.append(gap)
                if memory.observedWeeklyIntervals.count > 6 {
                    memory.observedWeeklyIntervals = Array(memory.observedWeeklyIntervals.suffix(6))
                }
            }
        }

        var detected: QuotaResetEvent?

        if resetsShiftedForward || scheduledResetPassed {
            // Expected window rollover / scheduled reset.
            let inferredReset: Date
            if let newR = current.resetsAt {
                let candidate = newR.addingTimeInterval(-period.duration)
                if candidate >= previous.observedAt.addingTimeInterval(-3600) && candidate <= current.observedAt {
                    inferredReset = candidate
                } else {
                    inferredReset = prevResetKnown ?? current.observedAt
                }
            } else {
                inferredReset = prevResetKnown ?? current.observedAt
            }
            let kind: QuotaResetEventKind = resetsShiftedForward ? .windowRolledOver : .scheduledResetPassed
            detected = QuotaResetEvent(
                period: period,
                kind: kind,
                detectedAt: current.observedAt,
                estimatedResetAt: inferredReset,
                previousRemainingPercent: previous.remainingPercent,
                newRemainingPercent: current.remainingPercent,
                previousObservedAt: previous.observedAt,
                previousResetsAt: previous.resetsAt,
                newResetsAt: current.resetsAt
            )
            // If server rolled over cleanly, clear stale surge override or anchor if new resetsAt is nil.
            if current.resetsAt != nil {
                if let oldSurgeStart = memory.lastSurgeCycleStart(for: period), oldSurgeStart < inferredReset {
                    memory.setLastSurgeCycleStart(nil, for: period)
                }
            } else if isBigJump {
                // E.g. AGY returns 100% with resetsAt == nil right after reset: remember reset time for cycle start.
                memory.setLastSurgeCycleStart(inferredReset, for: period)
            }
        } else if isBigJump && !elapsedFullWindow {
            // Unexpected quota surge! Remaining jumped sharply BEFORE any known reset time!
            let inferredReset: Date
            if let newR = current.resetsAt {
                let candidate = newR.addingTimeInterval(-period.duration)
                inferredReset = (candidate > previous.observedAt && candidate <= current.observedAt)
                    ? candidate
                    : current.observedAt
            } else {
                inferredReset = current.observedAt
            }
            detected = QuotaResetEvent(
                period: period,
                kind: .quotaSurge,
                detectedAt: current.observedAt,
                estimatedResetAt: inferredReset,
                previousRemainingPercent: previous.remainingPercent,
                newRemainingPercent: current.remainingPercent,
                previousObservedAt: previous.observedAt,
                previousResetsAt: previous.resetsAt,
                newResetsAt: current.resetsAt
            )
            memory.setLastSurgeCycleStart(inferredReset, for: period)
        } else if isBigJump && elapsedFullWindow {
            // No previous resetsAt, > full window elapsed, and quota jumped back up.
            let inferredReset = previous.observedAt.addingTimeInterval(period.duration)
            detected = QuotaResetEvent(
                period: period,
                kind: .elapsedWindowInferred,
                detectedAt: current.observedAt,
                estimatedResetAt: min(inferredReset, current.observedAt),
                previousRemainingPercent: previous.remainingPercent,
                newRemainingPercent: current.remainingPercent,
                previousObservedAt: previous.observedAt,
                previousResetsAt: previous.resetsAt,
                newResetsAt: current.resetsAt
            )
        }

        if let detected {
            // Avoid appending duplicate events for the same transition within 2 minutes.
            let isDuplicate = memory.recentEvents.last.map { last in
                last.period == detected.period
                    && last.kind == detected.kind
                    && abs(last.detectedAt.timeIntervalSince(detected.detectedAt)) < 120
            } ?? false
            if !isDuplicate {
                memory.recentEvents.append(detected)
                if memory.recentEvents.count > 20 {
                    memory.recentEvents = Array(memory.recentEvents.suffix(20))
                }
            }
        }

        return (memory, detected)
    }

    /// Computes effective cycle start for spend & implied-max calculations, automatically advancing
    /// past pre-surge spend if an unexpected quota surge occurred within the official window.
    public static func effectiveCycleStart(
        officialStart: Date?,
        period: QuotaWindowPeriod,
        memory: AccountResetMemory?,
        now: Date = Date()
    ) -> Date? {
        guard let surgeStart = memory?.lastSurgeCycleStart(for: period),
              surgeStart <= now,
              now.timeIntervalSince(surgeStart) <= period.duration else {
            return officialStart
        }
        if let officialStart {
            return max(officialStart, surgeStart)
        }
        return surgeStart
    }

    /// Projects the effective quota status for any account (live active, offline cached, or history-only),
    /// transparently distinguishing live server readings from inferred resets and post-reset spend estimates.
    public static func project(
        observation: QuotaWindowObservation?,
        memory: AccountResetMemory?,
        period: QuotaWindowPeriod,
        isAccountLiveActive: Bool,
        lastLocalActivityAt: Date? = nil,
        postResetSpendUSD: Double? = nil,
        historicalImpliedMaxUSD: Double? = nil,
        now: Date = Date()
    ) -> QuotaWindowProjection {
        let cadence = memory?.effectiveDuration(for: period) ?? period.duration
        let recentSurge = memory?.latestSurge(for: period, within: 48 * 3600, now: now)

        // Case 1: We have a recorded quota observation for this account.
        if let obs = observation {
            // Only reuse memory's reset anchor if it belongs to this observation or newer.
            let memoryReset: Date? = {
                guard let m = memory?.lastKnownResetAt(for: period),
                      m >= obs.observedAt.addingTimeInterval(-60) else { return nil }
                return m
            }()
            let knownReset = obs.resetsAt ?? memoryReset

            // 1a. Known reset deadline has passed!
            if let resetAt = knownReset, resetAt <= now {
                // Grace window for an actively polling live account right at the reset boundary.
                if isAccountLiveActive && now.timeIntervalSince(obs.observedAt) < 120 && now.timeIntervalSince(resetAt) < 120 {
                    return liveProjection(obs: obs, recentSurge: recentSurge, now: now)
                }
                return buildInferredResetProjection(
                    period: period,
                    obs: obs,
                    inferredResetAt: resetAt,
                    cadence: cadence,
                    viaKnownReset: true,
                    lastLocalActivityAt: lastLocalActivityAt,
                    postResetSpendUSD: postResetSpendUSD,
                    historicalImpliedMaxUSD: historicalImpliedMaxUSD,
                    recentSurge: recentSurge,
                    now: now
                )
            }

            // 1b. No explicit future reset timestamp, and observation age >= full window duration (5h or 7d)!
            let age = now.timeIntervalSince(obs.observedAt)
            if knownReset == nil && age >= period.duration {
                // If active & already reported 100% recently, still show live; otherwise infer elapsed reset.
                if !isAccountLiveActive || obs.remainingPercent < 99.5 || age >= period.duration * 1.2 {
                    let inferredResetAt = obs.observedAt.addingTimeInterval(period.duration)
                    return buildInferredResetProjection(
                        period: period,
                        obs: obs,
                        inferredResetAt: min(inferredResetAt, now),
                        cadence: cadence,
                        viaKnownReset: false,
                        lastLocalActivityAt: lastLocalActivityAt,
                        postResetSpendUSD: postResetSpendUSD,
                        historicalImpliedMaxUSD: historicalImpliedMaxUSD,
                        recentSurge: recentSurge,
                        now: now
                    )
                }
            }

            // 1c. Still within the active window — authoritative observation!
            return liveProjection(obs: obs, recentSurge: recentSurge, now: now)
        }

        // Case 2: No quota snapshot ever cached for this account.
        // Never fabricate ~100% without a real logged-in quota observation or official reset anchor!
        if let knownReset = memory?.lastKnownResetAt(for: period), knownReset <= now {
            return buildInferredResetProjection(
                period: period,
                obs: nil,
                inferredResetAt: knownReset,
                cadence: cadence,
                viaKnownReset: true,
                lastLocalActivityAt: lastLocalActivityAt,
                postResetSpendUSD: postResetSpendUSD,
                historicalImpliedMaxUSD: historicalImpliedMaxUSD,
                recentSurge: recentSurge,
                now: now
            )
        }

        if let lastAct = lastLocalActivityAt {
            let lastDateText = formatShortDate(lastAct)
            let elapsed = now.timeIntervalSince(lastAct)
            if elapsed < period.duration {
                let latestPossibleReset = lastAct.addingTimeInterval(period.duration)
                let boundText = formatShortDate(latestPossibleReset)
                return QuotaWindowProjection(
                    period: period,
                    status: .unknownPending,
                    effectiveRemainingPercent: nil,
                    rawRemainingPercent: nil,
                    rawObservedAt: nil,
                    officialResetsAt: nil,
                    inferredResetAt: nil,
                    estimatedNextResetAt: latestPossibleReset,
                    nextResetIsEstimate: true,
                    recentSurge: recentSurge,
                    badgeText: "待同步",
                    resetCaption: "上次使用 \(lastDateText) · 待刷新",
                    detailExplanation: "该账号尚未采集过实时额度；本机上次使用于 \(lastDateText)（参考最晚重置 \(boundText)）。切回该号或点「刷新」后将读取真实额度。"
                )
            }
            return QuotaWindowProjection(
                period: period,
                status: .unknownPending,
                effectiveRemainingPercent: nil,
                rawRemainingPercent: nil,
                rawObservedAt: nil,
                officialResetsAt: nil,
                inferredResetAt: nil,
                estimatedNextResetAt: nil,
                nextResetIsEstimate: false,
                recentSurge: recentSurge,
                badgeText: "待同步",
                resetCaption: "本机上次使用 \(lastDateText) · 待登录校准",
                detailExplanation: "该账号尚未采集过实时额度快照（本机上次记录为 \(lastDateText)）。因无法确认其他设备上的使用情况，不猜测具体百分比；登录一次后即可自动跟踪重置周期。"
            )
        }

        return QuotaWindowProjection(
            period: period,
            status: .unknownPending,
            effectiveRemainingPercent: nil,
            rawRemainingPercent: nil,
            rawObservedAt: nil,
            officialResetsAt: nil,
            inferredResetAt: nil,
            estimatedNextResetAt: nil,
            nextResetIsEstimate: false,
            recentSurge: recentSurge,
            badgeText: nil,
            resetCaption: "待采集额度快照",
            detailExplanation: "尚未采集到该账号的额度与使用记录，切回该号后将自动同步。"
        )
    }

    // MARK: - Helpers

    private static func liveProjection(
        obs: QuotaWindowObservation,
        recentSurge: QuotaResetEvent?,
        now: Date
    ) -> QuotaWindowProjection {
        let badge: String?
        if let surge = recentSurge, let delta = surge.deltaPercent {
            badge = "突增 +\(Int(delta.rounded()))%"
        } else {
            badge = nil
        }

        let resetCaption: String
        if let resetsAt = obs.resetsAt {
            resetCaption = QuotaFormatters.countdown(until: resetsAt, now: now) + "后重置"
        } else if let surge = recentSurge {
            resetCaption = "已于 \(formatShortDate(surge.detectedAt)) 检测到重置"
        } else {
            resetCaption = obs.remainingPercent >= 99.5 ? "满额可用" : "周期进行中"
        }

        var detail = "官方快照（\(formatShortDate(obs.observedAt))）：剩余 \(QuotaSnapshot.formatQuotaPercent(obs.remainingPercent))%"
        if let resetsAt = obs.resetsAt {
            detail += "，预计重置于 \(formatShortDate(resetsAt))"
        }
        if let surge = recentSurge {
            detail += "。\(surge.summaryZh)（\(formatShortDate(surge.detectedAt))）。"
        }

        return QuotaWindowProjection(
            period: obs.period,
            status: .live,
            effectiveRemainingPercent: obs.remainingPercent,
            rawRemainingPercent: obs.remainingPercent,
            rawObservedAt: obs.observedAt,
            officialResetsAt: obs.resetsAt,
            inferredResetAt: recentSurge?.estimatedResetAt,
            estimatedNextResetAt: obs.resetsAt,
            nextResetIsEstimate: false,
            recentSurge: recentSurge,
            badgeText: badge,
            resetCaption: resetCaption,
            detailExplanation: detail
        )
    }

    private static func buildInferredResetProjection(
        period: QuotaWindowPeriod,
        obs: QuotaWindowObservation?,
        inferredResetAt: Date,
        cadence: TimeInterval,
        viaKnownReset: Bool,
        lastLocalActivityAt: Date?,
        postResetSpendUSD: Double?,
        historicalImpliedMaxUSD: Double?,
        recentSurge: QuotaResetEvent?,
        now: Date
    ) -> QuotaWindowProjection {
        let cyclesElapsed = max(1, Int(floor(now.timeIntervalSince(inferredResetAt) / cadence)) + 1)
        let projectedCadenceNext = inferredResetAt.addingTimeInterval(Double(cyclesElapsed) * cadence)

        let hasActivityAfterReset = lastLocalActivityAt.map { $0 > inferredResetAt.addingTimeInterval(60) } ?? false
        let hasSpendAfterReset = (postResetSpendUSD ?? 0) > 0.005
        let usedAfterReset = hasActivityAfterReset || hasSpendAfterReset

        let obsText: String = {
            guard let obs else { return "历史周期记录" }
            return "上次记录 \(formatShortDate(obs.observedAt)) 剩余 \(QuotaSnapshot.formatQuotaPercent(obs.remainingPercent))%"
        }()

        if usedAfterReset {
            let estimatedRemaining: Double?
            if let spend = postResetSpendUSD, spend > 0, let maxUSD = historicalImpliedMaxUSD, maxUSD > 1.0 {
                estimatedRemaining = max(0, min(100, (1.0 - spend / maxUSD) * 100.0))
            } else {
                estimatedRemaining = nil
            }
            let anchorNext = lastLocalActivityAt.map { $0.addingTimeInterval(period.duration) }
            let nextEst = (anchorNext != nil && anchorNext! > now) ? anchorNext! : projectedCadenceNext
            let spendText = postResetSpendUSD.map { QuotaFormatters.usd($0) } ?? "有新消耗"
            let caption: String
            if let est = estimatedRemaining {
                caption = "推算已重置 · 新周期约剩 \(Int(est.rounded()))%（\(spendText)）"
            } else {
                caption = "推算已重置 · 周期内已有新消耗（\(spendText)）"
            }
            let detail = "\(obsText)；\(viaKnownReset ? "已知重置点 \(formatShortDate(inferredResetAt)) 已过" : "距上次记录已满 \(period.zhTitle)")，但本机检测到重置后仍有消耗（\(spendText)）。预计下次重置约 \(formatShortDate(nextEst))，切回该号后自动校准。"
            return QuotaWindowProjection(
                period: period,
                status: .inferredResetWithLocalSpend,
                effectiveRemainingPercent: estimatedRemaining,
                rawRemainingPercent: obs?.remainingPercent,
                rawObservedAt: obs?.observedAt,
                officialResetsAt: obs?.resetsAt,
                inferredResetAt: inferredResetAt,
                estimatedNextResetAt: nextEst,
                nextResetIsEstimate: true,
                recentSurge: recentSurge,
                badgeText: "推算·有新消耗",
                resetCaption: caption,
                detailExplanation: detail
            )
        }

        // Zero local spend since inferredResetAt -> account is inferred reset to ~100%!
        let status: QuotaWindowProjection.Status = viaKnownReset ? .inferredResetPassed : .inferredResetElapsed
        let badge = viaKnownReset ? "推算已重置" : "超周期推算"
        let resetDateText = formatShortDate(inferredResetAt)
        let nextDateText = formatShortDate(projectedCadenceNext)

        let caption: String
        let detail: String
        if viaKnownReset {
            if period == .weekly {
                caption = "推算已重置 · 下次参考 \(nextDateText)"
            } else {
                caption = "推算已重置 · 启用后起算"
            }
            detail = "\(obsText)，已知重置点 \(resetDateText) 已过且之后无本机消耗，推算已满额重置（~100%）。按 \(period.zhTitle)节律下次参考 \(nextDateText)，切回该号将自动校准。"
        } else {
            let ageText = obs.map { formatElapsedZh(now.timeIntervalSince($0.observedAt)) } ?? period.zhTitle
            caption = "已过 \(ageText) · 推算已满额"
            detail = "\(obsText)，已超过 \(period.zhTitle)完整周期且无后续消耗，推算已满额重置（~100%）；切回该号将自动校准。"
        }

        return QuotaWindowProjection(
            period: period,
            status: status,
            effectiveRemainingPercent: 100.0,
            rawRemainingPercent: obs?.remainingPercent,
            rawObservedAt: obs?.observedAt,
            officialResetsAt: obs?.resetsAt,
            inferredResetAt: inferredResetAt,
            estimatedNextResetAt: period == .weekly && viaKnownReset ? projectedCadenceNext : nil,
            nextResetIsEstimate: true,
            recentSurge: recentSurge,
            badgeText: badge,
            resetCaption: caption,
            detailExplanation: detail
        )
    }

    private static func formatShortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter.string(from: date)
    }

    private static func formatElapsedZh(_ seconds: TimeInterval) -> String {
        let totalHours = max(1, Int(seconds / 3600))
        if totalHours >= 48 {
            return "\(totalHours / 24) 天"
        }
        return "\(totalHours) 小时"
    }
}
