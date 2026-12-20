import Foundation

public struct QuotaSnapshot: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Equatable, Sendable {
        case appServer
        case accountAPI
        case localSession

        public var label: String {
            switch self {
            case .accountAPI: return "账户接口"
            case .appServer: return "App Server"
            case .localSession: return "本地日志"
            }
        }
    }

    public let remainingPercent: Double
    private let isExhausted: Bool
    public let fiveHourRemainingPercent: Double?
    public let fiveHourResetsAt: Date?
    public let weeklyUsedPercent: Double?
    public let remainingCredits: Double?
    public let resetsAt: Date?
    public let windowStart: Date?
    public let weeklyResetsAt: Date?
    public let weeklyWindowStart: Date?
    public let accountIdentifier: String?
    public let accountEmail: String?
    public let accountName: String?
    public let planType: String?
    public let observedAt: Date
    public let source: Source

    public init(
        remainingPercent: Double,
        isExhausted: Bool,
        fiveHourRemainingPercent: Double?,
        fiveHourResetsAt: Date?,
        weeklyUsedPercent: Double?,
        remainingCredits: Double?,
        resetsAt: Date?,
        windowStart: Date?,
        weeklyResetsAt: Date?,
        weeklyWindowStart: Date?,
        accountIdentifier: String?,
        accountEmail: String? = nil,
        accountName: String? = nil,
        planType: String? = nil,
        observedAt: Date = Date(),
        source: Source
    ) {
        self.remainingPercent = remainingPercent
        self.isExhausted = isExhausted
        self.fiveHourRemainingPercent = fiveHourRemainingPercent
        self.fiveHourResetsAt = fiveHourResetsAt
        self.weeklyUsedPercent = weeklyUsedPercent
        self.remainingCredits = remainingCredits
        self.resetsAt = resetsAt
        self.windowStart = windowStart
        self.weeklyResetsAt = weeklyResetsAt
        self.weeklyWindowStart = weeklyWindowStart
        self.accountIdentifier = accountIdentifier
        self.accountEmail = accountEmail
        self.accountName = accountName
        self.planType = planType
        self.observedAt = observedAt
        self.source = source
    }

    public func withAccountIdentity(_ identity: AccountIdentity?) -> QuotaSnapshot {
        guard let identity else { return self }
        return QuotaSnapshot(
            remainingPercent: remainingPercent,
            isExhausted: isExhausted,
            fiveHourRemainingPercent: fiveHourRemainingPercent,
            fiveHourResetsAt: fiveHourResetsAt,
            weeklyUsedPercent: weeklyUsedPercent,
            remainingCredits: remainingCredits,
            resetsAt: resetsAt,
            windowStart: windowStart,
            weeklyResetsAt: weeklyResetsAt,
            weeklyWindowStart: weeklyWindowStart,
            accountIdentifier: accountIdentifier ?? identity.id,
            accountEmail: accountEmail ?? identity.email,
            accountName: accountName ?? identity.displayName,
            planType: planType ?? identity.planType,
            observedAt: observedAt,
            source: source
        )
    }

    public var weeklyRemainingPercent: Double? {
        weeklyUsedPercent.map(Self.remainingPercent(after:))
    }

    public var displayValue: String {
        guard isDisplayingCredits, let remainingCredits else {
            return Self.formatQuotaPercent(remainingPercent)
        }
        return Self.formatDecimal(remainingCredits)
    }

    public static func formatQuotaPercent(_ value: Double) -> String {
        QuotaFormatters.exactDecimal(value)
    }

    public var isDisplayingCredits: Bool {
        isExhausted && remainingCredits != nil
    }

    public var creditsDisplayValue: String? {
        guard let remainingCredits else { return nil }
        return Self.formatDecimal(remainingCredits)
    }

    public func isFiveHourActive(at now: Date = Date()) -> Bool {
        guard fiveHourRemainingPercent != nil else { return false }
        return fiveHourResetsAt.map { $0 > now } ?? true
    }

    public func isWeeklyActive(at now: Date = Date()) -> Bool {
        guard weeklyRemainingPercent != nil else { return false }
        return weeklyResetsAt.map { $0 > now } ?? true
    }

    public static func decode(
        from data: Data,
        accountIdentifier: String? = nil,
        observedAt: Date = Date()
    ) throws -> QuotaSnapshot {
        guard
            let message = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let result = message["result"] as? [String: Any],
            let limits = result["rateLimits"] as? [String: Any]
        else {
            throw QuotaError.invalidResponse
        }
        return try decodeLimits(limits, accountIdentifier: accountIdentifier, observedAt: observedAt, source: .appServer)
    }

    // The account API used by Codenotch reports the same windows in seconds.
    public static func decodeAccountUsage(
        from data: Data,
        accountIdentifier: String,
        observedAt: Date = Date()
    ) throws -> QuotaSnapshot {
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QuotaError.invalidResponse
        }
        var limits: [String: Any] = [:]
        if let planType = response["plan_type"] as? String {
            limits["planType"] = planType
        }
        if let rateLimits = response["rate_limit"] as? [String: Any] {
            for name in ["primary", "secondary"] {
                guard let window = rateLimits["\(name)_window"] as? [String: Any] else { continue }
                var fields: [String: Double] = [:]
                fields["usedPercent"] = number(window["used_percent"])
                fields["resetsAt"] = number(window["reset_at"])
                fields["windowDurationMins"] = number(window["limit_window_seconds"]).map { $0 / 60 }
                limits[name] = fields
            }
        }
        if let credits = response["credits"] as? [String: Any] {
            limits["credits"] = [
                "hasCredits": credits["has_credits"] as? Bool ?? false,
                "balance": credits["balance"] ?? NSNull(),
            ]
        }
        return try decodeLimits(limits, accountIdentifier: accountIdentifier, observedAt: observedAt, source: .accountAPI)
    }

    /// Decodes the official `rate_limits` payload written by Codex CLI / Desktop into `~/.codex/sessions/**/*.jsonl`.
    public static func decodeLocalRateLimits(
        _ rateLimits: [String: Any],
        observedAt: Date,
        accountIdentifier: String? = nil
    ) throws -> QuotaSnapshot {
        var limits: [String: Any] = [:]
        if let planType = rateLimits["plan_type"] as? String {
            limits["planType"] = planType
        }
        for name in ["primary", "secondary"] {
            guard let window = rateLimits[name] as? [String: Any] else { continue }
            var fields: [String: Double] = [:]
            fields["usedPercent"] = number(window["used_percent"] ?? window["usedPercent"])
            fields["resetsAt"] = number(window["resets_at"] ?? window["reset_at"] ?? window["resetsAt"])
            if let mins = number(window["window_minutes"] ?? window["windowDurationMins"]) {
                fields["windowDurationMins"] = mins
            } else if let secs = number(window["limit_window_seconds"]) {
                fields["windowDurationMins"] = secs / 60
            }
            limits[name] = fields
        }
        if let credits = rateLimits["credits"] as? [String: Any] {
            limits["credits"] = [
                "hasCredits": credits["has_credits"] as? Bool ?? credits["hasCredits"] as? Bool ?? false,
                "balance": credits["balance"] ?? NSNull(),
            ]
        }
        return try decodeLimits(limits, accountIdentifier: accountIdentifier, observedAt: observedAt, source: .localSession)
    }

    private static func decodeLimits(
        _ limits: [String: Any],
        accountIdentifier: String?,
        observedAt: Date,
        source: Source
    ) throws -> QuotaSnapshot {
        let windows = [limits["primary"], limits["secondary"]]
            .compactMap { $0 as? [String: Any] }

        guard !windows.isEmpty else {
            throw QuotaError.missingWindow
        }

        let validWindows = windows.filter { number($0["usedPercent"]) != nil }
        let remainingValues = validWindows.compactMap { window in
            number(window["usedPercent"]).map(Self.remainingPercent(after:))
        }

        guard let remaining = remainingValues.min() else {
            throw QuotaError.missingUsage
        }

        let limitingWindow = validWindows.min { lhs, rhs in
            (number(lhs["usedPercent"]) ?? 0) > (number(rhs["usedPercent"]) ?? 0)
        }
        let resetSeconds = limitingWindow.flatMap { number($0["resetsAt"]) }
        let durationMinutes = limitingWindow.flatMap { number($0["windowDurationMins"]) }
        let windowStart: Date? = if let resetSeconds, let durationMinutes, durationMinutes > 0 {
            Date(timeIntervalSince1970: resetSeconds - durationMinutes * 60)
        } else {
            nil
        }
        let fiveHourWindow = validWindows.first { number($0["windowDurationMins"]) == 300 }
        let weeklyWindow = validWindows.first { number($0["windowDurationMins"]) == 10_080 }
        let weeklyUsedPercent = weeklyWindow
            .flatMap { number($0["usedPercent"]) }
            .map { max(0, min(100, $0)) }
        let weeklyResetSeconds = weeklyWindow.flatMap { number($0["resetsAt"]) }
        let weeklyDurationMinutes = weeklyWindow.flatMap { number($0["windowDurationMins"]) }
        let weeklyWindowStart: Date? = if let reset = weeklyResetSeconds, let duration = weeklyDurationMinutes {
            Date(timeIntervalSince1970: reset - duration * 60)
        } else {
            nil
        }
        let credits = limits["credits"] as? [String: Any]
        let hasCredits = credits?["hasCredits"] as? Bool ?? false
        let remainingCredits = hasCredits
            ? number(credits?["balance"]).map { max(0, $0) }
            : nil
        let planType = (limits["planType"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        return QuotaSnapshot(
            remainingPercent: remaining,
            isExhausted: (limitingWindow.flatMap { number($0["usedPercent"]) } ?? 0) >= 100,
            fiveHourRemainingPercent: fiveHourWindow.flatMap { number($0["usedPercent"]) }.map(Self.remainingPercent(after:)),
            fiveHourResetsAt: fiveHourWindow.flatMap { number($0["resetsAt"]) }.map(Date.init(timeIntervalSince1970:)),
            weeklyUsedPercent: weeklyUsedPercent,
            remainingCredits: remainingCredits,
            resetsAt: resetSeconds.map(Date.init(timeIntervalSince1970:)),
            windowStart: windowStart,
            weeklyResetsAt: weeklyResetSeconds.map(Date.init(timeIntervalSince1970:)),
            weeklyWindowStart: weeklyWindowStart,
            accountIdentifier: accountIdentifier,
            planType: planType,
            observedAt: observedAt,
            source: source
        )
    }

    private static func remainingPercent(after usedPercent: Double) -> Double {
        // Keep fractional limits such as 99.6% used precise when taking the complement.
        let clampedUsed = max(0, min(100, usedPercent))
        return NSDecimalNumber(decimal: 100 - NSDecimalNumber(string: String(clampedUsed)).decimalValue)
            .doubleValue
    }

    private static func formatDecimal(_ value: Double) -> String {
        QuotaFormatters.floorTwoDecimals(value)
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber:
            return number.doubleValue.isFinite ? number.doubleValue : nil
        case let string as String:
            guard let number = Double(string), number.isFinite else { return nil }
            return number
        default:
            return nil
        }
    }
}

public enum QuotaError: LocalizedError {
    case codexNotFound
    case invalidResponse
    case missingWindow
    case missingUsage
    case server(String)
    case timeout

    public var errorDescription: String? {
        switch self {
        case .codexNotFound:
            return "找不到 codex 命令"
        case .invalidResponse:
            return "Codex 返回了无法识别的数据"
        case .missingWindow:
            return "Codex 没有返回额度周期"
        case .missingUsage:
            return "Codex 没有返回已用额度"
        case let .server(message):
            return message
        case .timeout:
            return "读取额度超时"
        }
    }
}
