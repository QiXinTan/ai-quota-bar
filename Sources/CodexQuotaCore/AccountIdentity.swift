import Foundation

/// Non-secret identity metadata observed from local provider state or loopback RPCs.
public struct AccountIdentity: Codable, Equatable, Hashable, Sendable {
    /// Stable per-provider account identifier:
    /// - Codex: `tokens.account_id` UUID (matches `session_meta.creator_account_id` & SQLite `events.account_id`)
    /// - Antigravity (AGY): lowercased Google account email (from `GetUserStatus` RPC or `cli.log`)
    /// - Claude: lowercased `accountUuid` (or `organizationUuid`) from `~/.claude.json`
    public let id: String
    public let email: String?
    public let displayName: String?
    public let planType: String?
    /// Optional runtime surface for AGY (`"desktop"` or `"cli"`) since Desktop & CLI can sign into different accounts.
    public let surface: String?
    public let observedAt: Date

    public init(
        id: String,
        email: String? = nil,
        displayName: String? = nil,
        planType: String? = nil,
        surface: String? = nil,
        observedAt: Date = Date()
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.email = Self.clean(email)
        self.displayName = Self.clean(displayName)
        self.planType = Self.clean(planType)
        self.surface = Self.clean(surface)
        self.observedAt = observedAt
    }

    private static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// Persisted profile for a recognized account under a given provider (supports user-defined custom aliases).
public struct AccountProfile: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: String
    public var email: String?
    public var displayName: String?
    public var planType: String?
    /// Optional user-defined nickname (e.g. "主号", "小号", "工作").
    public var customAlias: String?
    public var lastSeenAt: Date
    /// Recent surfaces where this account was seen (e.g. ["desktop"], ["cli"]).
    public var lastSurfaces: [String]

    public init(
        id: String,
        email: String? = nil,
        displayName: String? = nil,
        planType: String? = nil,
        customAlias: String? = nil,
        lastSeenAt: Date = Date(),
        lastSurfaces: [String] = []
    ) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.planType = planType
        self.customAlias = customAlias
        self.lastSeenAt = lastSeenAt
        self.lastSurfaces = lastSurfaces
    }

    public mutating func merge(_ identity: AccountIdentity) {
        if let e = identity.email, !e.isEmpty { email = e }
        if let n = identity.displayName, !n.isEmpty { displayName = n }
        if let p = identity.planType, !p.isEmpty { planType = p }
        if identity.observedAt > lastSeenAt { lastSeenAt = identity.observedAt }
        if let surface = identity.surface, !surface.isEmpty, !lastSurfaces.contains(surface) {
            lastSurfaces.append(surface)
        }
    }

    /// Full readable title for tooltips, dropdowns, and detail headers.
    public var fullLabel: String {
        if let alias = trimmedAlias {
            if let email, !email.isEmpty { return "\(alias) (\(email))" }
            return alias
        }
        if let email, !email.isEmpty { return email }
        if let displayName, !displayName.isEmpty { return displayName }
        return Self.compactID(id)
    }

    /// Compact label disambiguated cleanly against peer accounts (handles shared email prefixes like `foo2023@` vs `fooofficial@`).
    public func shortLabel(among peers: [AccountProfile]) -> String {
        if let alias = trimmedAlias {
            return alias
        }
        if let local = emailLocalPart {
            let peerLocals = peers
                .filter { $0.id != id }
                .compactMap(\.emailLocalPart)
            if !peerLocals.isEmpty {
                let disambiguated = Self.disambiguate(local, against: peerLocals)
                if !disambiguated.isEmpty { return disambiguated }
            }
            return Self.truncate(local, maxLength: 10)
        }
        if let displayName, !displayName.isEmpty {
            return Self.truncate(displayName, maxLength: 10)
        }
        return Self.compactID(id)
    }

    /// Very short 2–5 char tag suitable for Desktop 2×2 Widget sub-badges.
    public func widgetTag(among peers: [AccountProfile]) -> String {
        if let alias = trimmedAlias {
            return Self.truncate(alias, maxLength: 5)
        }
        if let local = emailLocalPart {
            let peerLocals = peers
                .filter { $0.id != id }
                .compactMap(\.emailLocalPart)
            if let tail = Self.distinctiveSuffix(local, against: peerLocals) {
                return Self.truncate(tail, maxLength: 5)
            }
            return Self.truncate(local, maxLength: 5)
        }
        if let displayName, !displayName.isEmpty {
            return Self.truncate(displayName, maxLength: 5)
        }
        return String(id.prefix(4))
    }

    public var trimmedAlias: String? {
        guard let alias = customAlias?.trimmingCharacters(in: .whitespacesAndNewlines),
              !alias.isEmpty else { return nil }
        return alias
    }

    public var emailLocalPart: String? {
        guard let email, let at = email.firstIndex(of: "@") else { return nil }
        let local = String(email[..<at]).trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? nil : local
    }

    private static func compactID(_ raw: String) -> String {
        if raw.count <= 10 { return raw }
        return String(raw.prefix(6)) + "…"
    }

    private static func truncate(_ raw: String, maxLength: Int) -> String {
        guard raw.count > maxLength else { return raw }
        return String(raw.prefix(max(1, maxLength - 1))) + "…"
    }

    private static func disambiguate(_ local: String, against peers: [String]) -> String {
        let lowerLocal = local.lowercased()
        var maxCommonPrefix = 0
        for peer in peers {
            let common = commonPrefixLength(lowerLocal, peer.lowercased())
            if common > maxCommonPrefix { maxCommonPrefix = common }
        }
        // If accounts share a long prefix (e.g. `alice_work` vs `alice_personal`, or `user2023` vs `userofficial`),
        // highlight the distinctive suffix so both pills look unmistakably different even without custom aliases.
        if maxCommonPrefix >= 4, maxCommonPrefix < local.count {
            let suffixStart = local.index(local.startIndex, offsetBy: maxCommonPrefix)
            let suffix = String(local[suffixStart...]).trimmingCharacters(in: CharacterSet(charactersIn: "._-+"))
            let chosen = suffix.isEmpty ? String(local[suffixStart...]) : suffix
            if chosen.count <= 8 {
                return "·\(chosen)"
            }
            return "·\(chosen.suffix(7))"
        }
        return truncate(local, maxLength: 10)
    }

    private static func distinctiveSuffix(_ local: String, against peers: [String]) -> String? {
        guard !peers.isEmpty else { return nil }
        let lowerLocal = local.lowercased()
        var maxCommonPrefix = 0
        for peer in peers {
            let common = commonPrefixLength(lowerLocal, peer.lowercased())
            if common > maxCommonPrefix { maxCommonPrefix = common }
        }
        if maxCommonPrefix >= 3, maxCommonPrefix < local.count {
            let suffixStart = local.index(local.startIndex, offsetBy: maxCommonPrefix)
            let suffix = String(local[suffixStart...]).trimmingCharacters(in: CharacterSet(charactersIn: "._-+"))
            let chosen = suffix.isEmpty ? String(local[suffixStart...]) : suffix
            if chosen.count <= 5 { return chosen }
            return String(chosen.suffix(5))
        }
        return nil
    }

    private static func commonPrefixLength(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (a, b) in zip(lhs, rhs) {
            if a == b { count += 1 } else { break }
        }
        return count
    }
}

/// Ownership intervals mapping `(surface, [startEpoch, endEpoch))` to a specific account for providers
/// whose local transcripts don't embed an account ID on every step (Antigravity Desktop vs CLI, Claude).
public struct SurfaceAccountOwnership: Hashable, Codable, Sendable {
    public struct Interval: Hashable, Codable, Sendable {
        /// `"desktop"`, `"cli"`, or `"*"` (matches any surface).
        public let surface: String
        public let startEpoch: TimeInterval
        /// Upper bound (exclusive); use `Double.greatestFiniteMagnitude` for open-ended current ownership.
        public let endEpoch: TimeInterval

        public init(surface: String, startEpoch: TimeInterval, endEpoch: TimeInterval) {
            self.surface = surface
            self.startEpoch = startEpoch
            self.endEpoch = endEpoch
        }

        public func matches(surface eventSurface: String, timestamp: TimeInterval) -> Bool {
            let surfaceOK = (surface == "*" || surface == eventSurface)
            return surfaceOK && timestamp >= startEpoch && timestamp < endEpoch
        }
    }

    public let accountID: String
    public let intervals: [Interval]

    public init(accountID: String, intervals: [Interval]) {
        self.accountID = accountID
        self.intervals = intervals
    }

    public func matches(surface: String, timestamp: TimeInterval) -> Bool {
        intervals.contains { $0.matches(surface: surface, timestamp: timestamp) }
    }
}

/// Account-switch transition log persisted per provider so local cost scans can split spend across account switches.
public struct AccountSwitchEvent: Codable, Equatable, Hashable, Sendable {
    /// `"desktop"`, `"cli"`, or `"default"`.
    public let surface: String
    public let accountID: String
    public let timestamp: TimeInterval

    public init(surface: String, accountID: String, timestamp: TimeInterval) {
        self.surface = surface
        self.accountID = accountID
        self.timestamp = timestamp
    }

    /// Builds non-overlapping ownership intervals for `targetAccountID` across all surfaces observed in `events`.
    /// Historical activity before the earliest recorded switch on a surface is attributed to the first known account
    /// observed on that surface so single-account history stays intact.
    public static func ownership(
        for targetAccountID: String,
        from events: [AccountSwitchEvent],
        currentBySurface: [String: String] = [:]
    ) -> SurfaceAccountOwnership {
        var bySurface: [String: [AccountSwitchEvent]] = [:]
        for event in events where !event.accountID.isEmpty {
            bySurface[event.surface, default: []].append(event)
        }
        for (surface, currentID) in currentBySurface where !currentID.isEmpty {
            if bySurface[surface] == nil {
                bySurface[surface] = [AccountSwitchEvent(surface: surface, accountID: currentID, timestamp: 0)]
            }
        }

        var intervals: [SurfaceAccountOwnership.Interval] = []
        for (surface, rawList) in bySurface {
            let sorted = rawList.sorted { $0.timestamp < $1.timestamp }
            // Collapse consecutive duplicate account entries on the same surface.
            var deduped: [AccountSwitchEvent] = []
            for item in sorted {
                if deduped.last?.accountID == item.accountID { continue }
                deduped.append(item)
            }
            for idx in deduped.indices {
                let item = deduped[idx]
                guard item.accountID == targetAccountID else { continue }
                let start: TimeInterval = (idx == 0) ? 0 : item.timestamp
                let end: TimeInterval = (idx + 1 < deduped.count)
                    ? deduped[idx + 1].timestamp
                    : Double.greatestFiniteMagnitude
                if end > start {
                    intervals.append(.init(surface: surface, startEpoch: start, endEpoch: end))
                }
            }
        }
        return SurfaceAccountOwnership(accountID: targetAccountID, intervals: intervals)
    }
}

/// Optional account filter passed to `LocalUsageCostScanner` so cycle budgets & charts stay strictly per-account.
public enum CostAccountFilter: Hashable, Sendable {
    /// Include all local usage across every account.
    case all
    /// Exact Codex `account_id` filter (SQLite `events.account_id` + JSONL `session_meta.creator_account_id`).
    case codexAccount(String)
    /// Surface + transition-interval ownership filter (used for Antigravity Desktop/CLI and Claude).
    case surfaceOwnership(SurfaceAccountOwnership)

    public var cacheKeyFragment: String {
        switch self {
        case .all:
            return "all"
        case let .codexAccount(id):
            return "codex:\(id)"
        case let .surfaceOwnership(ownership):
            let parts = ownership.intervals.map { "\($0.surface):\(Int64($0.startEpoch))-\($0.endEpoch.isFinite && $0.endEpoch < 1e15 ? String(Int64($0.endEpoch)) : "inf")" }
            return "own:\(ownership.accountID):\(parts.joined(separator: ","))"
        }
    }
}
