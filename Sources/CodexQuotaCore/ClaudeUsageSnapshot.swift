import Foundation

public enum ClaudeQuotaPeriod: String, Codable, Sendable {
    case fiveHours = "5h"
    case weekly
}

public struct ClaudeUsageWindow: Codable, Equatable, Sendable {
    public let period: ClaudeQuotaPeriod
    public let scope: String?
    public let usedPercent: Double
    public let resetsAt: Date?

    public var remainingPercent: Double { max(0, 100 - usedPercent) }

    public func isCurrent(at now: Date) -> Bool {
        resetsAt.map { $0 > now } ?? true
    }
}

public struct ClaudeDesktopUsageSnapshot: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        case desktopCache
        case live

        public var label: String {
            switch self {
            case .desktopCache: return "桌面缓存"
            case .live: return "实时接口"
            }
        }
    }

    public let windows: [ClaudeUsageWindow]
    public let observedAt: Date
    public let source: Source
    public let extraUsage: ExtraUsage?
    public let accountIdentifier: String?
    public let accountEmail: String?

    public init(
        windows: [ClaudeUsageWindow],
        observedAt: Date,
        source: Source,
        extraUsage: ExtraUsage?,
        accountIdentifier: String? = nil,
        accountEmail: String? = nil
    ) {
        self.windows = windows
        self.observedAt = observedAt
        self.source = source
        self.extraUsage = extraUsage
        self.accountIdentifier = accountIdentifier
        self.accountEmail = accountEmail
    }

    public func withAccountIdentity(_ identity: AccountIdentity?) -> Self {
        guard let identity else { return self }
        return Self(
            windows: windows,
            observedAt: observedAt,
            source: source,
            extraUsage: extraUsage,
            accountIdentifier: accountIdentifier ?? identity.id,
            accountEmail: accountEmail ?? identity.email
        )
    }

    public struct ExtraUsage: Codable, Equatable, Sendable {
        public let enabled: Bool
        public let usedCredits: Double?

        enum CodingKeys: String, CodingKey {
            case enabled = "is_enabled"
            case usedCredits = "used_credits"
        }
    }

    public func allModels(_ period: ClaudeQuotaPeriod, at now: Date = Date()) -> ClaudeUsageWindow? {
        windows.first { $0.period == period && $0.scope == nil && $0.isCurrent(at: now) }
    }

    public func allModelsUnfiltered(_ period: ClaudeQuotaPeriod) -> ClaudeUsageWindow? {
        windows.first { $0.period == period && $0.scope == nil }
    }

    public func isFresh(at now: Date, within interval: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return age >= -10 && age < interval
    }

    // The Desktop cache and the live plan endpoint share Codenotch's single-decoder approach.
    public static func decode(
        from data: Data, observedAt: Date = Date(), source: Source = .live
    ) throws -> Self {
        let response = try JSONDecoder().decode(Response.self, from: data)
        var windows: [ClaudeUsageWindow] = []

        for limit in response.limits {
            // The desktop can report "is_active": false on a valid all-model window.
            guard let kind = limit.kind, !kind.isEmpty,
                  let percent = limit.percent, percent.isFinite, percent >= 0 else { continue }
            let period: ClaudeQuotaPeriod
            let scope: String?
            switch kind {
            case "session":
                period = .fiveHours
                scope = nil
            case "weekly_all":
                period = .weekly
                scope = nil
            default:
                guard limit.group == "weekly" || kind.hasPrefix("weekly_") else { continue }
                period = .weekly
                let name = limit.scope?.model?.displayName ?? limit.scope?.surface?.displayName
                let label = name?.trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = kind.hasPrefix("weekly_") ? String(kind.dropFirst("weekly_".count)) : kind
                scope = label.flatMap { $0.isEmpty ? nil : $0 } ?? (kind == "weekly_scoped" ? "专项" : fallback)
            }
            let resetsAt = limit.resetsAt.flatMap(QuotaFormatters.parseISO8601)
            guard limit.resetsAt == nil || resetsAt != nil else { continue }
            guard !windows.contains(where: { $0.period == period && $0.scope == scope }) else { continue }
            windows.append(ClaudeUsageWindow(period: period, scope: scope, usedPercent: percent, resetsAt: resetsAt))
        }

        // An explicit empty limits array is a valid account response. Never substitute historical counters.
        guard response.limits.isEmpty || !windows.isEmpty else { throw ClaudeDesktopUsageError.invalidResponse }
        return Self(windows: windows, observedAt: observedAt, source: source, extraUsage: response.extraUsage)
    }

    private struct Response: Decodable {
        let limits: [Limit]
        let extraUsage: ExtraUsage?

        enum CodingKeys: String, CodingKey {
            case limits
            case extraUsage = "extra_usage"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            limits = try fields.decode([Limit].self, forKey: .limits)
            extraUsage = try? fields.decode(ExtraUsage.self, forKey: .extraUsage)
        }
    }

    private struct Limit: Decodable {
        let kind: String?
        let group: String?
        let percent: Double?
        let resetsAt: String?
        let scope: Scope?

        enum CodingKeys: String, CodingKey {
            case kind, group, percent, scope
            case resetsAt = "resets_at"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            kind = try? fields.decode(String.self, forKey: .kind)
            group = try? fields.decode(String.self, forKey: .group)
            percent = try? fields.decode(Double.self, forKey: .percent)
            resetsAt = try fields.decodeIfPresent(String.self, forKey: .resetsAt)
            scope = try? fields.decode(Scope.self, forKey: .scope)
        }
    }

    private struct Scope: Decodable {
        let model: Name?
        let surface: Name?
    }

    private struct Name: Decodable {
        let displayName: String?

        enum CodingKeys: String, CodingKey {
            case displayName = "display_name"
        }
    }
}
