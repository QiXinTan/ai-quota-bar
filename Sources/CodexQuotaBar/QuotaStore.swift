import AppKit
import CodexQuotaCore
import Combine
import Foundation
import OSLog

enum UsageProvider: String, CaseIterable, Codable {
    case codex
    case claude
    case agy

    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .agy: "Antigravity"
        }
    }

    var shortTitle: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .agy: "AGY"
        }
    }

    var costProvider: CostProvider {
        switch self {
        case .codex: .codex
        case .claude: .claude
        case .agy: .antigravity
        }
    }

    init?(bundleIdentifier: String?) {
        switch bundleIdentifier {
        case "com.openai.codex": self = .codex
        case "com.anthropic.claudefordesktop": self = .claude
        case "com.google.antigravity": self = .agy
        default: return nil
        }
    }
}

enum StatusQuotaPeriod: String, CaseIterable {
    case fiveHours = "5h"
    case weekly

    var title: String {
        self == .fiveHours ? "5 小时" : "一周"
    }

    var shortTitle: String {
        self == .fiveHours ? "5h" : "周"
    }
}

enum CodexQuotaMethod: String, CaseIterable {
    case preferred
    case appServer
    case localOnly

    var title: String {
        switch self {
        case .preferred: "账户接口优先（自动降级）"
        case .appServer: "App Server"
        case .localOnly: "仅本地日志（零网络）"
        }
    }
}

enum ClaudeQuotaMethod: String, CaseIterable {
    case preferred
    case live

    var title: String {
        self == .preferred ? "桌面缓存优先" : "实时接口"
    }
}

enum AGYQuotaMethod: String, CaseIterable {
    case cliPreferred
    case desktop
    case command

    var title: String {
        switch self {
        case .cliPreferred: "自动（本地优先，自动回退 CLI）"
        case .desktop: "仅运行中桌面版"
        case .command: "CLI 命令（agy usage）"
        }
    }
}

enum UsageCostScope: String, CaseIterable, Codable {
    case currentAccount
    case allAccounts

    var title: String {
        self == .currentAccount ? "当前账号" : "全部账号"
    }

    var shortTitle: String {
        self == .currentAccount ? "当前号" : "全部"
    }
}

struct AntigravityCache: Codable {
    struct Reading: Codable, Equatable {
        let groups: [AntigravityQuotaGroup]
        let checkedAt: Date
        let source: String
        let accountID: String?
        let accountEmail: String?
        let accountPlan: String?
        let surface: String?

        init(
            groups: [AntigravityQuotaGroup],
            checkedAt: Date,
            source: String,
            accountID: String? = nil,
            accountEmail: String? = nil,
            accountPlan: String? = nil,
            surface: String? = nil
        ) {
            self.groups = groups
            self.checkedAt = checkedAt
            self.source = source
            self.accountID = accountID
            self.accountEmail = accountEmail
            self.accountPlan = accountPlan
            self.surface = surface
        }

        func isValid(_ bucket: AntigravityQuotaGroup.Bucket, now: Date) -> Bool {
            guard AntigravityCache.isRecent(checkedAt, now: now) else { return false }
            if let reset = bucket.resetsAt, reset > checkedAt { return reset > now }
            return bucket.window != "5h" || now.timeIntervalSince(checkedAt) < 5 * 60 * 60
        }
    }

    private static let key = "antigravityQuotaCacheV1"
    var groups: [AntigravityQuotaGroup]?
    var quotaCheckedAt: Date?
    var quotaSource: String?
    var desktopQuota: Reading?
    var readingsByAccount: [String: Reading]?

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    func reading(desktop: Bool) -> Reading? {
        if desktop { return desktopQuota }
        guard let groups, let quotaCheckedAt else { return nil }
        return .init(groups: groups, checkedAt: quotaCheckedAt, source: quotaSource ?? "上次查询", surface: "cli")
    }

    func reading(forAccount accountID: String?) -> Reading? {
        if let accountID, !accountID.isEmpty {
            if let hit = readingsByAccount?[accountID] { return hit }
            if let desk = desktopQuota, desk.accountID == accountID { return desk }
            return nil
        }
        return freshestReading()
    }

    func freshestReading() -> Reading? {
        var candidates: [Reading] = []
        if let desk = desktopQuota { candidates.append(desk) }
        if let cli = reading(desktop: false) { candidates.append(cli) }
        if let map = readingsByAccount { candidates.append(contentsOf: map.values) }
        return candidates.max { $0.checkedAt < $1.checkedAt }
    }

    mutating func record(
        _ groups: [AntigravityQuotaGroup],
        source: String,
        desktop: Bool,
        account: AccountIdentity? = nil
    ) {
        let now = Date()
        let surface = desktop ? "desktop" : "cli"
        let reading = Reading(
            groups: groups,
            checkedAt: now,
            source: source,
            accountID: account?.id,
            accountEmail: account?.email,
            accountPlan: account?.planType,
            surface: surface
        )
        if desktop {
            desktopQuota = reading
        } else {
            self.groups = groups
            quotaCheckedAt = now
            quotaSource = source
        }
        if let accountID = account?.id, !accountID.isEmpty {
            var map = readingsByAccount ?? [:]
            map[accountID] = reading
            readingsByAccount = map
        }
    }

    static func isRecent(_ checkedAt: Date?, now: Date) -> Bool {
        guard let checkedAt else { return false }
        let age = now.timeIntervalSince(checkedAt)
        return age >= 0 && age < 24 * 60 * 60
    }
}

/// Central low-overhead reactive store for Codex, Claude, Antigravity quotas and on-demand 今日/一周/一月 usage analytics.
@MainActor
final class QuotaStore: ObservableObject {
    private static let codexBundleID = "com.openai.codex"
    private static let claudeBundleID = "com.anthropic.claudefordesktop"
    private static let agyBundleID = "com.google.antigravity"

    private static let codexCacheKey = "codexQuotaCacheV2"
    private static let codexByAccountCacheKey = "codexQuotaByAccountV1"
    private static let claudeCacheKey = "claudeQuotaCacheV1"
    private static let claudeByAccountCacheKey = "claudeQuotaByAccountV1"
    private static let accountProfilesKey = "accountProfilesByProviderV1"
    private static let accountSwitchTimelinesKey = "accountSwitchTimelinesV1"
    private static let accountResetMemoriesKey = "accountResetMemoriesV1"
    private static let dismissedSurgeAlertsKey = "dismissedSurgeAlertsV1"
    private static let costScopeKey = "usageCostScopeV1"
    private static let statusProviderKey = "menuBarQuotaProvider"
    private static let statusPeriodKey = "menuBarQuotaPeriod"
    private static let menuBarStyleKey = "menuBarDisplayStyleV1"
    private static let codexMethodKey = "codexQuotaMethod"
    private static let claudeMethodKey = "claudeQuotaMethod"
    private static let agyMethodKey = "agyQuotaMethod"
    private static let claudeShowUsedKey = "claudeShowUsedQuota"
    private static let cycleBudgetsKey = "cycleBudgetConfigsV1"
    private static let showDesktopWidgetKey = "showDesktopWidgetV1"
    private static let desktopWidgetFloatingKey = "desktopWidgetFloatingV1"
    private static let desktopWidgetSlotsKey = "desktopWidgetSlotsV1"
    private static let desktopWidgetLabelModeKey = "desktopWidgetLabelModeV1"
    private static let desktopWidgetValueModeKey = "desktopWidgetValueModeV1"
    private static let reminderAlarmsKey = "reminderAlarmsV1"

    private let logger = Logger(subsystem: "com.aiquotabar.app", category: "store")

    struct CostCacheKey: Hashable {
        let provider: CostProvider
        let range: UsageTimeRange
        let filterKey: String
    }

    struct CycleKey: Hashable {
        let provider: UsageProvider
        let accountID: String?
        let period: StatusQuotaPeriod

        var storageID: String {
            if let accountID, !accountID.isEmpty {
                return "\(provider.rawValue)_\(accountID)_\(period.rawValue)"
            }
            return "\(provider.rawValue)_\(period.rawValue)"
        }

        var legacyStorageID: String {
            "\(provider.rawValue)_\(period.rawValue)"
        }
    }

    struct CycleBudgetConfig: Codable, Equatable {
        /// Optional user-configured maximum USD budget for this quota cycle (nil = auto-estimate from usedUSD / used%).
        var maxUSD: Double?
        /// Additional USD spend outside local logs (computed as `desiredUsed - localUsed` when user edits "已用").
        /// Automatically resets to 0 once `resetsAt` rolls into a new cycle.
        var extraUsedUSD: Double = 0
        /// The `resetsAt` epoch timestamp for which `extraUsedUSD` was calibrated.
        var offsetCycleResetEpoch: TimeInterval?
        /// Optional user-configured start timestamp for THIS cycle only (e.g. mid-cycle reset or account switch).
        /// Automatically clears once `resetsAt` rolls over into the next cycle.
        var customStartEpoch: TimeInterval?
        var startCycleResetEpoch: TimeInterval?

        func effectiveExtraUsed(for resetsAt: Date?) -> Double {
            guard extraUsedUSD != 0 else { return 0 }
            guard let savedReset = offsetCycleResetEpoch, let currentReset = resetsAt?.timeIntervalSince1970 else {
                return extraUsedUSD
            }
            // If the window rolled over to a newer reset time (> 5 minutes newer), clear the prior cycle's offset.
            return (currentReset - savedReset) > 300 ? 0 : extraUsedUSD
        }

        func effectiveCustomStart(for resetsAt: Date?) -> Date? {
            guard let startEpoch = customStartEpoch else { return nil }
            if let savedReset = startCycleResetEpoch, let currentReset = resetsAt?.timeIntervalSince1970 {
                if (currentReset - savedReset) > 300 { return nil }
            }
            return Date(timeIntervalSince1970: startEpoch)
        }
    }

    struct CycleUsagePresentation: Equatable {
        let localUsedUSD: Double
        let extraUsedUSD: Double
        let totalUsedUSD: Double
        let totalTokens: Int64
        let impliedMaxUSD: Double?
        let configuredMaxUSD: Double?
        let effectiveMaxUSD: Double?
        let isMaxEstimated: Bool
        let remainingUSD: Double?
        let cycleStart: Date?
        let customCycleStart: Date?
        let resetsAt: Date?
    }

    // MARK: - User Preferences
    @Published var selectedStatusProvider: UsageProvider? {
        didSet {
            UserDefaults.standard.set(selectedStatusProvider?.rawValue, forKey: Self.statusProviderKey)
            notifyMenuBarChanged()
        }
    }
    @Published var selectedStatusPeriod: StatusQuotaPeriod {
        didSet {
            UserDefaults.standard.set(selectedStatusPeriod.rawValue, forKey: Self.statusPeriodKey)
            notifyMenuBarChanged()
        }
    }
    @Published var menuBarStyle: MenuBarStyle {
        didSet {
            UserDefaults.standard.set(menuBarStyle.rawValue, forKey: Self.menuBarStyleKey)
            notifyMenuBarChanged()
        }
    }
    @Published var codexMethod: CodexQuotaMethod {
        didSet {
            UserDefaults.standard.set(codexMethod.rawValue, forKey: Self.codexMethodKey)
            codexClient = nil
            codexRefreshState = QuotaRefreshState()
        }
    }
    @Published var claudeMethod: ClaudeQuotaMethod {
        didSet {
            UserDefaults.standard.set(claudeMethod.rawValue, forKey: Self.claudeMethodKey)
        }
    }
    @Published var agyMethod: AGYQuotaMethod {
        didSet {
            UserDefaults.standard.set(agyMethod.rawValue, forKey: Self.agyMethodKey)
            agyError = nil
            agyCommandRefreshState = Self.makeAGYCommandRefreshState()
            notifyMenuBarChanged()
        }
    }
    @Published var claudeShowUsed: Bool {
        didSet {
            UserDefaults.standard.set(claudeShowUsed, forKey: Self.claudeShowUsedKey)
            notifyMenuBarChanged()
        }
    }
    @Published var showDesktopWidget: Bool {
        didSet {
            UserDefaults.standard.set(showDesktopWidget, forKey: Self.showDesktopWidgetKey)
            onDesktopWidgetConfigChange?()
        }
    }
    @Published var desktopWidgetFloating: Bool {
        didSet {
            UserDefaults.standard.set(desktopWidgetFloating, forKey: Self.desktopWidgetFloatingKey)
            onDesktopWidgetConfigChange?()
        }
    }
    @Published var desktopWidgetSlots: [DesktopWidgetSlotSelection] {
        didSet {
            if let data = try? JSONEncoder().encode(desktopWidgetSlots) {
                UserDefaults.standard.set(data, forKey: Self.desktopWidgetSlotsKey)
            }
        }
    }
    @Published var desktopWidgetLabelMode: DesktopWidgetLabelMode {
        didSet {
            UserDefaults.standard.set(desktopWidgetLabelMode.rawValue, forKey: Self.desktopWidgetLabelModeKey)
        }
    }
    @Published var desktopWidgetValueMode: DesktopWidgetValueMode {
        didSet {
            UserDefaults.standard.set(desktopWidgetValueMode.rawValue, forKey: Self.desktopWidgetValueModeKey)
        }
    }

    // MARK: - Popover Interactive Selection
    @Published var selectedTabProvider: UsageProvider = .codex
    @Published var selectedUsageRange: UsageTimeRange = .currentCycle
    @Published var selectedCostScope: UsageCostScope {
        didSet {
            UserDefaults.standard.set(selectedCostScope.rawValue, forKey: Self.costScopeKey)
        }
    }

    // MARK: - Multi-Account Registry & Per-Account Caches
    @Published private(set) var accountProfiles: [UsageProvider: [AccountProfile]] = [:]
    @Published private(set) var activeAccountIDs: [UsageProvider: String] = [:]
    @Published private(set) var activeAGYDesktopAccountID: String?
    @Published private(set) var activeAGYCLIAccountID: String?
    @Published var viewingAccountIDs: [UsageProvider: String] = [:]
    @Published private(set) var accountSwitchTimelines: [UsageProvider: [AccountSwitchEvent]] = [:]
    @Published private(set) var accountResetMemories: [String: AccountResetMemory] = [:]
    @Published private(set) var dismissedSurgeEpochs: [String: TimeInterval] = [:]
    @Published private(set) var dismissedInferenceKeys: Set<String> = []
    @Published private(set) var lastLocalActivityByAccount: [UsageProvider: [String: Date]] = [:]

    @Published private(set) var codexSnapshotsByAccount: [String: QuotaSnapshot] = [:]
    @Published private(set) var claudeSnapshotsByAccount: [String: ClaudeDesktopUsageSnapshot] = [:]
    @Published private(set) var legacyCodexSnapshot: QuotaSnapshot?
    @Published private(set) var legacyClaudeSnapshot: ClaudeDesktopUsageSnapshot?
    @Published private(set) var antigravityCache: AntigravityCache

    /// Currently viewed account's Codex snapshot (used by Popover & active views).
    var codexSnapshot: QuotaSnapshot? {
        codexSnapshot(forAccount: effectiveViewingAccountID(for: .codex))
    }

    /// Currently viewed account's Claude snapshot.
    var claudeSnapshot: ClaudeDesktopUsageSnapshot? {
        claudeSnapshot(forAccount: effectiveViewingAccountID(for: .claude))
    }

    @Published private(set) var codexError: String?
    @Published private(set) var claudeError: String?
    @Published private(set) var agyError: String?
    @Published private(set) var claudeNeedsAuthorization = false

    @Published private(set) var isRefreshingCodex = false
    @Published private(set) var isRefreshingClaude = false
    @Published private(set) var isRefreshingAGY = false

    // Strictly on-demand usage & cost analytics keyed by (provider, range, accountFilterKey)
    @Published private(set) var costSummaries: [CostCacheKey: ProviderCostSummary] = [:]
    @Published private(set) var loadingCostKey: CostCacheKey?

    // Per-quota-cycle local spend & user budget configurations (strictly isolated per account)
    @Published private(set) var cycleUsages: [CycleKey: CycleWindowUsage] = [:]
    @Published private(set) var agyRoutedCycleUsages: [CycleKey: CycleWindowUsage] = [:]
    @Published private(set) var cycleBudgets: [String: CycleBudgetConfig] = [:]

    // User-connected external AI models / CLI harnesses (~/.config/ai-quota-bar/harnesses/*.json)
    @Published private(set) var customHarnesses: [CustomHarnessSnapshot] = []

    // User-configurable reminder alarms
    @Published private(set) var reminderAlarms: [ReminderAlarm] = []
    @Published private(set) var alarmDeliveryNotice: String?

    @Published private(set) var openingDashboard = false
    @Published private(set) var dashboardNotice: String?

    var onMenuBarStateChange: ((MenuBarRenderState) -> Void)?
    var onRequestClosePopover: (() -> Void)?
    var onDesktopWidgetConfigChange: (() -> Void)?
    var onDesktopWidgetResetPosition: (() -> Void)?

    // MARK: - Clients & Background Tasks
    private var codexClient: CodexQuotaClient?
    private let claudeClient = ClaudeDesktopUsageClient()
    private let agyClient = AntigravityQuotaClient()
    private let usageClient = CodexUsageClient()
    private let costScanner = LocalUsageCostScanner()
    private var dashboardServer: LocalDashboardServer?

    private static func makeAGYCommandRefreshState() -> QuotaRefreshState {
        QuotaRefreshState(refreshInterval: 5 * 60, initialFailureBackoff: 90, maxBackoffInterval: 10 * 60)
    }

    private var codexRefreshState = QuotaRefreshState(refreshInterval: 5 * 60)
    private var claudeRefreshState = QuotaRefreshState(refreshInterval: 5 * 60)
    private var agyCommandRefreshState = QuotaStore.makeAGYCommandRefreshState()
    private var lastAGYAutoFetchAt: Date?
    private var lastAGYCommandAttemptAt: Date?
    private var agyDesktopRPCLive = false
    private var agyDesktopIdentityLive = false
    private var lastHistoricalDiscoveryAt: Date?
    private var lastClaudeManualAttemptAt: Date?
    private var pendingSwitchRefresh: Set<UsageProvider> = []
    private var accountChangeWatcher: AccountChangeWatcher?

    private var codexTask: Task<Void, Never>?
    private var claudeTask: Task<Void, Never>?
    private var agyTask: Task<Void, Never>?
    private var activeCostTask: Task<Void, Never>?
    private var activeCycleTask: Task<Void, Never>?
    private var wakeRecoveryTask: Task<Void, Never>?
    private var backgroundTimer: Timer?
    private var nextAlarmTimer: Timer?
    private var isPopoverOpen = false
    private var isTerminating = false
    private var lastMenuBarState: MenuBarRenderState?

    init() {
        let defaults = UserDefaults.standard
        selectedStatusProvider = defaults.string(forKey: Self.statusProviderKey).flatMap(UsageProvider.init(rawValue:))
        selectedStatusPeriod = defaults.string(forKey: Self.statusPeriodKey).flatMap(StatusQuotaPeriod.init(rawValue:)) ?? .weekly
        menuBarStyle = defaults.string(forKey: Self.menuBarStyleKey).flatMap(MenuBarStyle.init(rawValue:)) ?? .iconAndPercent
        codexMethod = defaults.string(forKey: Self.codexMethodKey).flatMap(CodexQuotaMethod.init(rawValue:)) ?? .preferred
        claudeMethod = defaults.string(forKey: Self.claudeMethodKey).flatMap(ClaudeQuotaMethod.init(rawValue:)) ?? .preferred
        agyMethod = defaults.string(forKey: Self.agyMethodKey).flatMap(AGYQuotaMethod.init(rawValue:)) ?? .cliPreferred
        claudeShowUsed = defaults.bool(forKey: Self.claudeShowUsedKey)
        showDesktopWidget = defaults.bool(forKey: Self.showDesktopWidgetKey)
        desktopWidgetFloating = defaults.bool(forKey: Self.desktopWidgetFloatingKey)
        if let data = defaults.data(forKey: Self.desktopWidgetSlotsKey),
           let decoded = try? JSONDecoder().decode([DesktopWidgetSlotSelection].self, from: data),
           decoded.count == 4 {
            desktopWidgetSlots = decoded
        } else {
            desktopWidgetSlots = DesktopWidgetSlotSelection.defaultSlots
        }
        desktopWidgetLabelMode = defaults.string(forKey: Self.desktopWidgetLabelModeKey)
            .flatMap(DesktopWidgetLabelMode.init(rawValue:)) ?? .iconAndValue
        desktopWidgetValueMode = defaults.string(forKey: Self.desktopWidgetValueModeKey)
            .flatMap(DesktopWidgetValueMode.init(rawValue:)) ?? .remaining
        selectedCostScope = defaults.string(forKey: Self.costScopeKey)
            .flatMap(UsageCostScope.init(rawValue:)) ?? .currentAccount

        antigravityCache = AntigravityCache.load()
        if let data = defaults.data(forKey: Self.codexByAccountCacheKey),
           let decoded = try? JSONDecoder().decode([String: QuotaSnapshot].self, from: data) {
            codexSnapshotsByAccount = decoded
        }
        if let data = defaults.data(forKey: Self.codexCacheKey),
           let decoded = try? JSONDecoder().decode(QuotaSnapshot.self, from: data) {
            legacyCodexSnapshot = decoded
            if let aid = decoded.accountIdentifier, !aid.isEmpty, codexSnapshotsByAccount[aid] == nil {
                codexSnapshotsByAccount[aid] = decoded
            }
        }
        if let data = defaults.data(forKey: Self.claudeByAccountCacheKey),
           let decoded = try? JSONDecoder().decode([String: ClaudeDesktopUsageSnapshot].self, from: data) {
            claudeSnapshotsByAccount = decoded
        }
        if let data = defaults.data(forKey: Self.claudeCacheKey),
           let decoded = try? JSONDecoder().decode(ClaudeDesktopUsageSnapshot.self, from: data) {
            legacyClaudeSnapshot = decoded
            if let aid = decoded.accountIdentifier, !aid.isEmpty, claudeSnapshotsByAccount[aid] == nil {
                claudeSnapshotsByAccount[aid] = decoded
            }
        }
        if let data = defaults.data(forKey: Self.accountProfilesKey),
           let decoded = try? JSONDecoder().decode([String: [AccountProfile]].self, from: data) {
            var map: [UsageProvider: [AccountProfile]] = [:]
            var pruned = false
            for (k, v) in decoded {
                if let p = UsageProvider(rawValue: k) {
                    // For Codex, keep only accounts with a verified human-readable identity (email/name) or user alias
                    // so raw unverified hex UUIDs scraped from old historical SQLite rows never appear.
                    // For Claude & AGY, keep any non-empty ID (Claude Desktop-only switches may have UUID before CLI login).
                    let filtered: [AccountProfile]
                    if p == .codex {
                        filtered = v.filter {
                            ($0.email?.isEmpty == false) || ($0.displayName?.isEmpty == false) || ($0.trimmedAlias != nil)
                        }
                    } else {
                        filtered = v.filter { !$0.id.isEmpty }
                    }
                    if filtered.count != v.count { pruned = true }
                    map[p] = filtered
                }
            }
            accountProfiles = map
            if pruned {
                persistAccountProfiles()
            }
        }
        if let data = defaults.data(forKey: Self.accountSwitchTimelinesKey),
           let decoded = try? JSONDecoder().decode([String: [AccountSwitchEvent]].self, from: data) {
            var map: [UsageProvider: [AccountSwitchEvent]] = [:]
            for (k, v) in decoded {
                if let p = UsageProvider(rawValue: k) { map[p] = v }
            }
            accountSwitchTimelines = map
        }
        if let data = defaults.data(forKey: Self.accountResetMemoriesKey),
           let decoded = try? JSONDecoder().decode([String: AccountResetMemory].self, from: data) {
            accountResetMemories = decoded
        }
        if let data = defaults.data(forKey: Self.dismissedSurgeAlertsKey),
           let decoded = try? JSONDecoder().decode([String: TimeInterval].self, from: data) {
            dismissedSurgeEpochs = decoded
        }
        // Seed profiles only from cached snapshots that carry a real verified identity (email/name).
        for (aid, snap) in codexSnapshotsByAccount where !aid.isEmpty {
            let hasVerifiedIdentity = (snap.accountEmail?.isEmpty == false) || (snap.accountName?.isEmpty == false)
            guard hasVerifiedIdentity || (accountProfiles[.codex]?.contains(where: { $0.id == aid }) ?? false) else {
                continue
            }
            registerAccount(
                AccountIdentity(
                    id: aid,
                    email: snap.accountEmail,
                    displayName: snap.accountName,
                    planType: snap.planType,
                    observedAt: snap.observedAt
                ),
                for: .codex,
                setAsActive: false,
                persist: false
            )
        }
        for (aid, snap) in claudeSnapshotsByAccount where !aid.isEmpty {
            registerAccount(
                AccountIdentity(
                    id: aid,
                    email: snap.accountEmail,
                    observedAt: snap.observedAt
                ),
                for: .claude,
                setAsActive: false,
                persist: false
            )
        }
        if let agyMap = antigravityCache.readingsByAccount {
            for (aid, reading) in agyMap where !aid.isEmpty {
                registerAccount(
                    AccountIdentity(
                        id: aid,
                        email: reading.accountEmail ?? aid,
                        planType: reading.accountPlan,
                        surface: reading.surface,
                        observedAt: reading.checkedAt
                    ),
                    for: .agy,
                    setAsActive: false,
                    persist: false
                )
            }
        }
        // Seed initial active AGY desktop account from live app_storage.json first (works on AGY v2.41+ without --csrf_token),
        // falling back to persisted desktopQuota only if it is recent (<24h) and Desktop is currently running.
        if let liveDesk = AntigravityQuotaClient.readDesktopAccount() {
            registerAccount(liveDesk, for: .agy, setAsActive: true, surface: "desktop", persist: false)
            agyDesktopIdentityLive = Self.isAGYDesktopRunning
        } else if let desk = antigravityCache.desktopQuota,
                  let deskID = desk.accountID, !deskID.isEmpty,
                  Self.isAGYDesktopRunning,
                  Date().timeIntervalSince(desk.checkedAt) < 24 * 60 * 60 {
            activeAGYDesktopAccountID = deskID
            activeAccountIDs[.agy] = deskID
        }
        if let data = defaults.data(forKey: Self.cycleBudgetsKey),
           let decoded = try? JSONDecoder().decode([String: CycleBudgetConfig].self, from: data) {
            cycleBudgets = decoded
        }
        if let data = defaults.data(forKey: Self.reminderAlarmsKey),
           let decoded = try? JSONDecoder().decode([ReminderAlarm].self, from: data) {
            reminderAlarms = decoded
        }
        selectedTabProvider = effectiveStatusProvider
    }

    // MARK: - Lifecycle

    func start() {
        syncLiveLocalIdentities(triggerSwitchRefresh: false)
        // Fire active provider refresh immediately (especially localhost AGY RPC) without blocking on disk scans.
        refreshActiveMenuBarProvider(force: false)
        Task { [weak self] in
            await self?.discoverHistoricalAccounts(force: true)
            await self?.hydrateLocalCodexBaseline()
            self?.notifyMenuBarChanged()
        }

        // Low-frequency 5-minute timer with 30s tolerance -> near-zero idle wakeups.
        let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.handleBackgroundTimer()
            }
        }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        backgroundTimer = timer

        let watcher = AccountChangeWatcher { [weak self] providers in
            Task { @MainActor [weak self] in
                self?.handleWatchedAccountFilesChanged(providers)
            }
        }
        watcher.start()
        accountChangeWatcher = watcher

        evaluateDueAlarmsAndScheduleNext()
        refreshCustomHarnesses()
        notifyMenuBarChanged()
    }

    func prepareForTermination() async {
        isTerminating = true
        backgroundTimer?.invalidate()
        backgroundTimer = nil
        nextAlarmTimer?.invalidate()
        nextAlarmTimer = nil
        accountChangeWatcher?.stop()
        accountChangeWatcher = nil
        wakeRecoveryTask?.cancel()
        cancelCostScan()
        dashboardServer?.stop()
        dashboardServer = nil

        let workers = [codexTask, claudeTask, agyTask].compactMap { $0 }
        for worker in workers { worker.cancel() }
        for worker in workers { await worker.value }
    }

    func handleSystemWake() {
        logger.info("wake: recovering active provider while preserving cached snapshots")
        codexTask?.cancel()
        claudeTask?.cancel()
        agyTask?.cancel()
        wakeRecoveryTask?.cancel()
        codexClient = nil
        wakeRecoveryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.syncLiveLocalIdentities(triggerSwitchRefresh: true)
            self?.refreshActiveMenuBarProvider(force: true)
            self?.evaluateDueAlarmsAndScheduleNext()
        }
    }

    func handleProviderAppActivity(_ provider: UsageProvider) {
        guard !isTerminating else { return }
        let switched = syncLiveLocalIdentities(triggerSwitchRefresh: true)
        if !switched.isEmpty {
            notifyMenuBarChanged()
            if isPopoverOpen && switched.contains(selectedTabProvider) {
                loadCycleUsagesForSelectedProvider(force: false)
                loadSelectedCostOnDemand(force: false)
            }
        }
    }

    private func handleWatchedAccountFilesChanged(_ providers: Set<UsageProvider>) {
        guard !isTerminating, !providers.isEmpty else { return }
        let switched = syncLiveLocalIdentities(triggerSwitchRefresh: true)
        if !switched.isEmpty {
            logger.info("watcher: detected account switch for \(switched.map(\.rawValue).joined(separator: ","), privacy: .public)")
            notifyMenuBarChanged()
            if isPopoverOpen && switched.contains(selectedTabProvider) {
                loadCycleUsagesForSelectedProvider(force: false)
                loadSelectedCostOnDemand(force: false)
            }
        }
    }

    // MARK: - Popover Open / Close (Strictly On-Demand Computation)

    func popoverDidOpen(preferredProvider: UsageProvider? = nil, preferredAccountID: String? = nil) {
        isPopoverOpen = true
        dashboardNotice = nil
        alarmDeliveryNotice = nil
        let switchedLive = syncLiveLocalIdentities(triggerSwitchRefresh: false).union(pendingSwitchRefresh)
        pendingSwitchRefresh.removeAll()
        selectedTabProvider = preferredProvider ?? effectiveStatusProvider
        if let preferredProvider, let preferredAccountID, !preferredAccountID.isEmpty {
            if preferredAccountID == activeAccountID(for: preferredProvider) {
                viewingAccountIDs.removeValue(forKey: preferredProvider)
            } else {
                viewingAccountIDs[preferredProvider] = preferredAccountID
            }
        } else {
            // Opening from menu bar or generic widget ring always starts on each provider's live active account.
            viewingAccountIDs.removeAll()
        }
        refreshCustomHarnesses()
        loadSelectedCostOnDemand(force: false)
        loadCycleUsagesForSelectedProvider(force: false)

        // Immediately query running Antigravity localhost RPC (~15ms) instead of waiting behind heavy disk scans.
        refreshAGYAutoIfRunning(force: switchedLive.contains(.agy), minInterval: 10, fromUserOpen: true)
        refreshCodex(force: switchedLive.contains(.codex))
        refreshClaude(manual: false, live: false, force: switchedLive.contains(.claude))

        Task { [weak self] in
            await self?.discoverHistoricalAccounts()
            await self?.hydrateLocalCodexBaseline()
        }
    }

    func popoverDidClose() {
        isPopoverOpen = false
        cancelCostScan()
    }

    func selectTab(_ provider: UsageProvider) {
        guard selectedTabProvider != provider else { return }
        selectedTabProvider = provider
        if provider == .agy {
            refreshAGYAutoIfRunning(force: false, minInterval: 10, fromUserOpen: true)
        }
        loadSelectedCostOnDemand(force: false)
        loadCycleUsagesForSelectedProvider(force: false)
    }

    func selectProviderAndAccount(_ provider: UsageProvider, accountID: String?) {
        selectedTabProvider = provider
        if let accountID, !accountID.isEmpty {
            if accountID == activeAccountID(for: provider) {
                viewingAccountIDs.removeValue(forKey: provider)
            } else {
                viewingAccountIDs[provider] = accountID
            }
        }
        loadSelectedCostOnDemand(force: false)
        loadCycleUsagesForSelectedProvider(force: false)
    }

    func selectViewingAccount(_ accountID: String, for provider: UsageProvider) {
        guard effectiveViewingAccountID(for: provider) != accountID else { return }
        if accountID == activeAccountID(for: provider) {
            viewingAccountIDs.removeValue(forKey: provider)
        } else {
            viewingAccountIDs[provider] = accountID
        }
        if provider == selectedTabProvider {
            loadSelectedCostOnDemand(force: false)
            loadCycleUsagesForSelectedProvider(force: false)
        }
    }

    func selectCostScope(_ scope: UsageCostScope) {
        guard selectedCostScope != scope else { return }
        selectedCostScope = scope
        loadSelectedCostOnDemand(force: false)
    }

    func selectUsageRange(_ range: UsageTimeRange) {
        guard selectedUsageRange != range else { return }
        selectedUsageRange = range
        loadSelectedCostOnDemand(force: false)
    }

    func currentCostSummary(
        for provider: UsageProvider,
        range: UsageTimeRange,
        accountID: String? = nil,
        scopeOverride: UsageCostScope? = nil
    ) -> ProviderCostSummary? {
        let resolvedAccount = accountID ?? effectiveViewingAccountID(for: provider)
        let filter = costAccountFilter(
            for: provider,
            accountID: resolvedAccount,
            forceSingleAccount: range == .currentCycle,
            scopeOverride: scopeOverride
        )
        return costSummaries[CostCacheKey(provider: provider.costProvider, range: range, filterKey: filter.cacheKeyFragment)]
    }

    var isLoadingCurrentCost: Bool {
        let filter = costAccountFilter(
            for: selectedTabProvider,
            accountID: effectiveViewingAccountID(for: selectedTabProvider),
            forceSingleAccount: selectedUsageRange == .currentCycle
        )
        return loadingCostKey == CostCacheKey(
            provider: selectedTabProvider.costProvider,
            range: selectedUsageRange,
            filterKey: filter.cacheKeyFragment
        )
    }

    // MARK: - Multi-Account Management & Identity Helpers

    func orderedAccounts(for provider: UsageProvider) -> [AccountProfile] {
        let list = accountProfiles[provider] ?? []
        return list.sorted { lhs, rhs in
            let lActive = isAccountActive(lhs.id, for: provider)
            let rActive = isAccountActive(rhs.id, for: provider)
            if lActive != rActive { return lActive && !rActive }
            return lhs.lastSeenAt > rhs.lastSeenAt
        }
    }

    func hasMultipleAccounts(for provider: UsageProvider) -> Bool {
        (accountProfiles[provider]?.count ?? 0) >= 2
    }

    func activeAccountID(for provider: UsageProvider) -> String? {
        if provider == .agy {
            switch agyMethod {
            case .desktop:
                return activeAGYDesktopAccountID ?? activeAccountIDs[.agy] ?? activeAGYCLIAccountID
            case .command:
                return activeAGYCLIAccountID ?? activeAccountIDs[.agy] ?? activeAGYDesktopAccountID
            case .cliPreferred:
                return activeAccountIDs[.agy] ?? activeAGYDesktopAccountID ?? activeAGYCLIAccountID
            }
        }
        return activeAccountIDs[provider]
    }

    func effectiveViewingAccountID(for provider: UsageProvider) -> String? {
        if let chosen = viewingAccountIDs[provider], !chosen.isEmpty {
            return chosen
        }
        if let active = activeAccountID(for: provider), !active.isEmpty {
            return active
        }
        return orderedAccounts(for: provider).first?.id
    }

    func isAccountActive(_ accountID: String, for provider: UsageProvider) -> Bool {
        if provider == .agy {
            let deskActive = Self.isAGYDesktopRunning
                && (agyDesktopRPCLive || agyDesktopIdentityLive)
                && accountID == activeAGYDesktopAccountID
            let cliActive = agyClient.isAvailable && accountID == activeAGYCLIAccountID
            return deskActive || cliActive || accountID == activeAccountIDs[.agy]
        }
        return accountID == activeAccountIDs[provider]
    }

    func accountSurfaceBadge(_ accountID: String, for provider: UsageProvider) -> String? {
        guard provider == .agy else { return nil }
        let onDesk = accountID == activeAGYDesktopAccountID
            && Self.isAGYDesktopRunning
            && (agyDesktopRPCLive || agyDesktopIdentityLive)
        let onCLI = agyClient.isAvailable && accountID == activeAGYCLIAccountID
        if onDesk && onCLI { return "桌面+CLI" }
        if onDesk { return "桌面" }
        if onCLI { return "CLI" }
        return nil
    }

    func accountProfile(for accountID: String?, provider: UsageProvider) -> AccountProfile? {
        guard let accountID, !accountID.isEmpty else { return nil }
        return accountProfiles[provider]?.first(where: { $0.id == accountID })
    }

    func accountShortLabel(_ accountID: String?, for provider: UsageProvider) -> String {
        guard let accountID, !accountID.isEmpty else { return provider.shortTitle }
        let peers = accountProfiles[provider] ?? []
        if let profile = peers.first(where: { $0.id == accountID }) {
            return profile.shortLabel(among: peers)
        }
        return AccountProfile(id: accountID).shortLabel(among: peers)
    }

    func accountWidgetTag(_ accountID: String?, for provider: UsageProvider) -> String {
        guard let accountID, !accountID.isEmpty else { return provider.shortTitle }
        let peers = accountProfiles[provider] ?? []
        if let profile = peers.first(where: { $0.id == accountID }) {
            return profile.widgetTag(among: peers)
        }
        return String(accountID.prefix(4))
    }

    func setAccountAlias(_ alias: String?, for accountID: String, provider: UsageProvider) {
        let cleaned = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalAlias = (cleaned?.isEmpty == false) ? cleaned : nil
        var list = accountProfiles[provider] ?? []
        if let idx = list.firstIndex(where: { $0.id == accountID }) {
            list[idx].customAlias = finalAlias
        } else {
            list.append(AccountProfile(id: accountID, customAlias: finalAlias))
        }
        accountProfiles[provider] = list
        persistAccountProfiles()
    }

    func removeCachedAccount(_ accountID: String, for provider: UsageProvider) {
        guard !isAccountActive(accountID, for: provider) else { return }
        accountProfiles[provider]?.removeAll { $0.id == accountID }
        if viewingAccountIDs[provider] == accountID {
            viewingAccountIDs.removeValue(forKey: provider)
        }
        switch provider {
        case .codex:
            codexSnapshotsByAccount.removeValue(forKey: accountID)
            persistCodexSnapshotsByAccount()
        case .claude:
            claudeSnapshotsByAccount.removeValue(forKey: accountID)
            persistClaudeSnapshotsByAccount()
        case .agy:
            antigravityCache.readingsByAccount?.removeValue(forKey: accountID)
            antigravityCache.save()
        }
        accountResetMemories.removeValue(forKey: resetMemoryKey(provider: provider, accountID: accountID))
        persistAccountResetMemories()
        persistAccountProfiles()
        if provider == selectedTabProvider {
            loadSelectedCostOnDemand(force: false)
            loadCycleUsagesForSelectedProvider(force: false)
        }
    }

    func costAccountFilter(
        for provider: UsageProvider,
        accountID: String?,
        forceSingleAccount: Bool,
        scopeOverride: UsageCostScope? = nil
    ) -> CostAccountFilter {
        let scope = forceSingleAccount ? .currentAccount : (scopeOverride ?? selectedCostScope)
        guard scope == .currentAccount, let accountID, !accountID.isEmpty else {
            return .all
        }
        switch provider {
        case .codex:
            return .codexAccount(accountID)
        case .agy:
            let count = accountProfiles[.agy]?.count ?? 0
            let hasSplitSurfaces = activeAGYDesktopAccountID != nil && activeAGYCLIAccountID != nil
                && activeAGYDesktopAccountID != activeAGYCLIAccountID
            guard count >= 2 || hasSplitSurfaces else { return .all }
            var currentBySurface: [String: String] = [:]
            if let desk = activeAGYDesktopAccountID { currentBySurface["desktop"] = desk }
            if let cli = activeAGYCLIAccountID { currentBySurface["cli"] = cli }
            let timeline = accountSwitchTimelines[.agy] ?? []
            if timeline.isEmpty && currentBySurface.isEmpty { return .all }
            let ownership = AccountSwitchEvent.ownership(
                for: accountID,
                from: timeline,
                currentBySurface: currentBySurface
            )
            return .surfaceOwnership(ownership)
        case .claude:
            let count = accountProfiles[.claude]?.count ?? 0
            guard count >= 2 else { return .all }
            var currentBySurface: [String: String] = [:]
            if let active = activeAccountIDs[.claude] { currentBySurface["default"] = active }
            let timeline = accountSwitchTimelines[.claude] ?? []
            if timeline.isEmpty && currentBySurface.isEmpty { return .all }
            let ownership = AccountSwitchEvent.ownership(
                for: accountID,
                from: timeline,
                currentBySurface: currentBySurface
            )
            return .surfaceOwnership(ownership)
        }
    }

    @discardableResult
    private func registerAccount(
        _ identity: AccountIdentity,
        for provider: UsageProvider,
        setAsActive: Bool,
        surface: String? = nil,
        promotePrimary: Bool = true,
        persist: Bool = true
    ) -> Bool {
        guard !identity.id.isEmpty else { return false }
        var list = accountProfiles[provider] ?? []
        if let idx = list.firstIndex(where: { $0.id == identity.id }) {
            list[idx].merge(identity)
        } else {
            var profile = AccountProfile(
                id: identity.id,
                email: identity.email,
                displayName: identity.displayName,
                planType: identity.planType,
                lastSeenAt: identity.observedAt
            )
            if let s = surface ?? identity.surface, !s.isEmpty {
                profile.lastSurfaces = [s]
            }
            list.append(profile)
        }
        accountProfiles[provider] = list

        var accountSwitched = false
        if setAsActive {
            let resolvedSurface = surface ?? identity.surface ?? "default"
            if provider == .agy {
                if resolvedSurface == "desktop" {
                    if activeAGYDesktopAccountID != nil && activeAGYDesktopAccountID != identity.id {
                        accountSwitched = true
                    }
                    activeAGYDesktopAccountID = identity.id
                    recordAccountSwitch(provider: .agy, surface: "desktop", accountID: identity.id, at: identity.observedAt)
                } else if resolvedSurface == "cli" {
                    if activeAGYCLIAccountID != nil && activeAGYCLIAccountID != identity.id {
                        accountSwitched = true
                    }
                    activeAGYCLIAccountID = identity.id
                    recordAccountSwitch(provider: .agy, surface: "cli", accountID: identity.id, at: identity.observedAt)
                }
                let prevPrimary = activeAccountIDs[.agy]
                if promotePrimary && (resolvedSurface == "desktop" || activeAGYDesktopAccountID == nil || !agyDesktopRPCLive) {
                    if prevPrimary != nil && prevPrimary != identity.id { accountSwitched = true }
                    activeAccountIDs[.agy] = identity.id
                } else if prevPrimary == nil {
                    activeAccountIDs[.agy] = identity.id
                }
            } else {
                let prev = activeAccountIDs[provider]
                if prev != nil && prev != identity.id {
                    accountSwitched = true
                }
                activeAccountIDs[provider] = identity.id
                recordAccountSwitch(provider: provider, surface: resolvedSurface, accountID: identity.id, at: identity.observedAt)
            }
            // Never pin viewingAccountIDs during passive/cached account registration — nil means "follow live active account".
            // When a live account switch occurs, release any prior manual pin so the UI follows the newly logged-in account.
            if accountSwitched {
                viewingAccountIDs.removeValue(forKey: provider)
            }
        }

        if persist {
            persistAccountProfiles()
        }
        return accountSwitched
    }

    private func recordAccountSwitch(provider: UsageProvider, surface: String, accountID: String, at date: Date) {
        var events = accountSwitchTimelines[provider] ?? []
        let lastOnSurface = events.filter { $0.surface == surface }.max { $0.timestamp < $1.timestamp }
        if lastOnSurface?.accountID == accountID { return }
        events.append(AccountSwitchEvent(surface: surface, accountID: accountID, timestamp: date.timeIntervalSince1970))
        if events.count > 120 {
            events = Array(events.suffix(120))
        }
        accountSwitchTimelines[provider] = events
        persistAccountSwitchTimelines()
    }

    @discardableResult
    func syncLiveLocalIdentities(triggerSwitchRefresh: Bool) -> Set<UsageProvider> {
        var switched: Set<UsageProvider> = []
        if let codexID = CodexQuotaClient.currentAccountIdentity() {
            if registerAccount(codexID, for: .codex, setAsActive: true) {
                switched.insert(.codex)
                codexRefreshState = QuotaRefreshState(refreshInterval: 5 * 60)
            }
        }
        if let claudeID = ClaudeDesktopUsageClient.currentAccountIdentity() {
            if registerAccount(claudeID, for: .claude, setAsActive: true) {
                switched.insert(.claude)
                claudeRefreshState = QuotaRefreshState(refreshInterval: 5 * 60)
            }
        }
        let agyDesk = AntigravityQuotaClient.readDesktopAccount()
        if let agyDesk {
            let desktopRunning = Self.isAGYDesktopRunning
            agyDesktopIdentityLive = desktopRunning
            let desktopSwitched = activeAGYDesktopAccountID != nil && activeAGYDesktopAccountID != agyDesk.id
            // If Desktop RPC is unavailable and CLI is live on a different account, avoid stealing primary view on
            // passive re-syncs unless Desktop just switched or matches CLI.
            let shouldPromotePrimary = desktopSwitched
                || activeAccountIDs[.agy] == nil
                || agyDesktopRPCLive
                || activeAGYCLIAccountID == nil
                || agyDesk.id == activeAGYCLIAccountID
            if registerAccount(
                agyDesk,
                for: .agy,
                setAsActive: true,
                surface: "desktop",
                promotePrimary: shouldPromotePrimary
            ) || desktopSwitched {
                switched.insert(.agy)
                agyCommandRefreshState = Self.makeAGYCommandRefreshState()
                lastAGYAutoFetchAt = nil
                lastAGYCommandAttemptAt = nil
            }
        } else if !agyDesktopRPCLive {
            agyDesktopIdentityLive = false
        }
        if let latestCLI = AntigravityQuotaClient.readLatestCLIAccount() {
            let latestRecordedCLITime = (accountSwitchTimelines[.agy] ?? [])
                .filter { $0.surface == "cli" }
                .map(\.timestamp)
                .max() ?? 0
            let lastCLIQuotaTime = antigravityCache.quotaCheckedAt?.timeIntervalSince1970 ?? 0
            let desktopObservedTime = agyDesk?.observedAt.timeIntervalSince1970 ?? 0
            let cliTime = latestCLI.observedAt.timeIntervalSince1970
            let isFresherThanRecorded = cliTime > max(latestRecordedCLITime, lastCLIQuotaTime) + 1
            // Never let a stale cli.log (older than Desktop's app_storage.json) hijack activeAGYCLIAccountID on startup;
            // let the atomic `agy usage --json` invocation log establish the live CLI account instead.
            let allowInitialCLIAdopt = activeAGYCLIAccountID == nil
                && (agyDesk == nil || latestCLI.id == agyDesk?.id || cliTime >= desktopObservedTime)
            if isFresherThanRecorded || allowInitialCLIAdopt {
                let promoteFromCLI = activeAccountIDs[.agy] == nil
                    || (!agyDesktopRPCLive && cliTime > desktopObservedTime)
                if registerAccount(
                    latestCLI,
                    for: .agy,
                    setAsActive: true,
                    surface: "cli",
                    promotePrimary: promoteFromCLI
                ) {
                    switched.insert(.agy)
                    agyCommandRefreshState = Self.makeAGYCommandRefreshState()
                    lastAGYAutoFetchAt = nil
                    lastAGYCommandAttemptAt = nil
                }
            }
        }

        if triggerSwitchRefresh {
            for provider in switched {
                pendingSwitchRefresh.remove(provider)
                switch provider {
                case .codex:
                    refreshCodex(force: true)
                case .claude:
                    refreshClaude(manual: false, live: false, force: true)
                case .agy:
                    refreshAGYAutoIfRunning(force: true, minInterval: 0)
                }
            }
        } else if !switched.isEmpty {
            pendingSwitchRefresh.formUnion(switched)
        }
        return switched
    }

    private func discoverHistoricalAccounts(force: Bool = false) async {
        let now = Date()
        if !force, let last = lastHistoricalDiscoveryAt, now.timeIntervalSince(last) < 300 {
            return
        }
        lastHistoricalDiscoveryAt = now

        let discovered = await Task.detached(priority: .utility) {
            let codexActivity = LocalUsageCostScanner.discoverCodexAccountsWithLastActivity()
            let agyCLITimeline = AntigravityQuotaClient.readCLIAuthTimeline()
            return (codexActivity, agyCLITimeline)
        }.value

        var changedProfiles = false
        // Record last local activity per Codex account_id for verified accounts, WITHOUT auto-adding
        // unverified raw hex UUIDs (accounts without email/login) into the Account Switcher Pill Bar!
        var codexActivityMap = lastLocalActivityByAccount[.codex] ?? [:]
        for (aid, lastDate) in discovered.0 where !aid.isEmpty {
            codexActivityMap[aid] = max(codexActivityMap[aid] ?? .distantPast, lastDate)
        }
        if !codexActivityMap.isEmpty {
            lastLocalActivityByAccount[.codex] = codexActivityMap
        }

        if !discovered.1.isEmpty {
            var existing = accountSwitchTimelines[.agy] ?? []
            var timelineChanged = false
            for ev in discovered.1 {
                if !existing.contains(where: { $0.surface == ev.surface && $0.accountID == ev.accountID && abs($0.timestamp - ev.timestamp) < 120 }) {
                    existing.append(ev)
                    timelineChanged = true
                }
                if !(accountProfiles[.agy]?.contains(where: { $0.id == ev.accountID }) ?? false) {
                    registerAccount(
                        AccountIdentity(
                            id: ev.accountID,
                            email: ev.accountID,
                            surface: "cli",
                            observedAt: Date(timeIntervalSince1970: ev.timestamp)
                        ),
                        for: .agy,
                        setAsActive: false,
                        surface: "cli",
                        persist: false
                    )
                    changedProfiles = true
                }
            }
            if timelineChanged {
                let sorted = existing.sorted { $0.timestamp < $1.timestamp }
                accountSwitchTimelines[.agy] = sorted
                persistAccountSwitchTimelines()
                let lastCLIQuotaTime = antigravityCache.quotaCheckedAt?.timeIntervalSince1970 ?? 0
                let deskTime = AntigravityQuotaClient.readDesktopAccount()?.observedAt.timeIntervalSince1970 ?? 0
                if let newestCLI = sorted.last(where: { $0.surface == "cli" }),
                   newestCLI.timestamp > max(lastCLIQuotaTime, deskTime) {
                    activeAGYCLIAccountID = newestCLI.accountID
                    if activeAccountIDs[.agy] == nil {
                        activeAccountIDs[.agy] = newestCLI.accountID
                    }
                }
            } else if let latestCLI = discovered.1.last, activeAGYCLIAccountID == nil {
                let desk = AntigravityQuotaClient.readDesktopAccount()
                if desk == nil || latestCLI.accountID == desk?.id || latestCLI.timestamp >= (desk?.observedAt.timeIntervalSince1970 ?? 0) {
                    activeAGYCLIAccountID = latestCLI.accountID
                    if activeAccountIDs[.agy] == nil {
                        activeAccountIDs[.agy] = latestCLI.accountID
                    }
                }
            }
        }
        if changedProfiles {
            persistAccountProfiles()
        }

        // Fast stat-only lookup of last local usage timestamp per AGY / Claude account for offline reset inference.
        let agyQueries: [(String, CostAccountFilter)] = (accountProfiles[.agy] ?? []).map { prof in
            (prof.id, costAccountFilter(for: .agy, accountID: prof.id, forceSingleAccount: true))
        }
        let claudeQueries: [(String, CostAccountFilter)] = (accountProfiles[.claude] ?? []).map { prof in
            (prof.id, costAccountFilter(for: .claude, accountID: prof.id, forceSingleAccount: true))
        }
        if !agyQueries.isEmpty || !claudeQueries.isEmpty {
            let activityResults = await Task.detached(priority: .utility) {
                var agyMap: [String: Date] = [:]
                for (aid, filter) in agyQueries {
                    if let d = LocalUsageCostScanner.latestActivityDate(for: .antigravity, accountFilter: filter) {
                        agyMap[aid] = d
                    }
                }
                var claudeMap: [String: Date] = [:]
                for (aid, filter) in claudeQueries {
                    if let d = LocalUsageCostScanner.latestActivityDate(for: .claude, accountFilter: filter) {
                        claudeMap[aid] = d
                    }
                }
                return (agyMap, claudeMap)
            }.value
            if !activityResults.0.isEmpty {
                var merged = lastLocalActivityByAccount[.agy] ?? [:]
                for (aid, d) in activityResults.0 { merged[aid] = max(merged[aid] ?? .distantPast, d) }
                lastLocalActivityByAccount[.agy] = merged
            }
            if !activityResults.1.isEmpty {
                var merged = lastLocalActivityByAccount[.claude] ?? [:]
                for (aid, d) in activityResults.1 { merged[aid] = max(merged[aid] ?? .distantPast, d) }
                lastLocalActivityByAccount[.claude] = merged
            }
        }
    }

    // MARK: - Per-Account Snapshot Accessors

    func codexSnapshot(forAccount accountID: String?) -> QuotaSnapshot? {
        if let accountID, !accountID.isEmpty {
            if let hit = codexSnapshotsByAccount[accountID] { return hit }
            if let legacy = legacyCodexSnapshot, legacy.accountIdentifier == accountID { return legacy }
            return nil
        }
        if let active = activeAccountID(for: .codex), let hit = codexSnapshotsByAccount[active] {
            return hit
        }
        return legacyCodexSnapshot ?? codexSnapshotsByAccount.values.max { $0.observedAt < $1.observedAt }
    }

    func claudeSnapshot(forAccount accountID: String?) -> ClaudeDesktopUsageSnapshot? {
        if let accountID, !accountID.isEmpty {
            if let hit = claudeSnapshotsByAccount[accountID] { return hit }
            if let legacy = legacyClaudeSnapshot {
                if legacy.accountIdentifier == accountID { return legacy }
                if legacy.accountIdentifier == nil && (accountProfiles[.claude]?.count ?? 0) <= 1 {
                    return legacy
                }
            }
            return nil
        }
        if let active = activeAccountID(for: .claude), let hit = claudeSnapshotsByAccount[active] {
            return hit
        }
        return legacyClaudeSnapshot ?? claudeSnapshotsByAccount.values.max { $0.observedAt < $1.observedAt }
    }

    func rawAGYReading(forAccount accountID: String?) -> AntigravityCache.Reading? {
        if let accountID, !accountID.isEmpty {
            if let hit = antigravityCache.reading(forAccount: accountID) { return hit }
            // If only 1 account exists and legacy reading has nil accountID, allow fallback.
            if (accountProfiles[.agy]?.count ?? 0) <= 1,
               let fallback = antigravityCache.freshestReading(),
               fallback.accountID == nil {
                return fallback
            }
            return nil
        }
        switch agyMethod {
        case .desktop:
            return antigravityCache.reading(desktop: true) ?? antigravityCache.reading(desktop: false)
        case .command:
            return antigravityCache.reading(desktop: false) ?? antigravityCache.reading(desktop: true)
        case .cliPreferred:
            return antigravityCache.freshestReading()
        }
    }

    func agyReading(forAccount accountID: String?, routedOnly: Bool = false) -> AntigravityCache.Reading? {
        guard let raw = rawAGYReading(forAccount: accountID) else { return nil }
        let filtered = routedOnly
            ? AntigravityQuotaGroup.routedGroupsOnly(raw.groups)
            : AntigravityQuotaGroup.nativeGroupsOnly(raw.groups)
        guard !filtered.isEmpty else { return nil }
        return AntigravityCache.Reading(
            groups: filtered,
            checkedAt: raw.checkedAt,
            source: raw.source,
            accountID: raw.accountID,
            accountEmail: raw.accountEmail,
            accountPlan: raw.accountPlan,
            surface: raw.surface
        )
    }

    // MARK: - Quota Reset Inference, Surge Detection & Offline Projections

    private func resetMemoryKey(provider: UsageProvider, accountID: String) -> String {
        "\(provider.rawValue)|\(accountID)"
    }

    func resetMemory(for provider: UsageProvider, accountID: String?) -> AccountResetMemory? {
        guard let accountID, !accountID.isEmpty else { return nil }
        return accountResetMemories[resetMemoryKey(provider: provider, accountID: accountID)]
    }

    func lastLocalActivity(for provider: UsageProvider, accountID: String?) -> Date? {
        guard let accountID, !accountID.isEmpty else { return nil }
        return lastLocalActivityByAccount[provider]?[accountID]
    }

    func recentSurgeEvent(for provider: UsageProvider, accountID: String? = nil, now: Date = Date()) -> QuotaResetEvent? {
        let resolved = accountID ?? effectiveViewingAccountID(for: provider)
        guard let resolved, !resolved.isEmpty,
              let memory = resetMemory(for: provider, accountID: resolved) else { return nil }
        let key = resetMemoryKey(provider: provider, accountID: resolved)
        let dismissedAt = dismissedSurgeEpochs[key] ?? 0
        let five = memory.latestSurge(for: .fiveHours, within: 48 * 3600, now: now)
            .flatMap { $0.detectedAt.timeIntervalSince1970 > dismissedAt + 1 ? $0 : nil }
        let week = memory.latestSurge(for: .weekly, within: 48 * 3600, now: now)
            .flatMap { $0.detectedAt.timeIntervalSince1970 > dismissedAt + 1 ? $0 : nil }
        switch (five, week) {
        case let (a?, b?): return a.detectedAt >= b.detectedAt ? a : b
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    func isSurgeAlertDismissed(for provider: UsageProvider, accountID: String?, event: QuotaResetEvent?) -> Bool {
        guard let accountID, !accountID.isEmpty, let event else { return false }
        let key = resetMemoryKey(provider: provider, accountID: accountID)
        return event.detectedAt.timeIntervalSince1970 <= (dismissedSurgeEpochs[key] ?? 0) + 1
    }

    func dismissSurgeAlert(for provider: UsageProvider, accountID: String? = nil, upTo detectedAt: Date = Date()) {
        guard let resolved = accountID ?? effectiveViewingAccountID(for: provider), !resolved.isEmpty else { return }
        let key = resetMemoryKey(provider: provider, accountID: resolved)
        dismissedSurgeEpochs[key] = max(dismissedSurgeEpochs[key] ?? 0, detectedAt.timeIntervalSince1970)
        if let data = try? JSONEncoder().encode(dismissedSurgeEpochs) {
            UserDefaults.standard.set(data, forKey: Self.dismissedSurgeAlertsKey)
        }
    }

    func isInferenceNoticeDismissed(for provider: UsageProvider, accountID: String? = nil) -> Bool {
        guard let resolved = accountID ?? effectiveViewingAccountID(for: provider), !resolved.isEmpty else { return false }
        return dismissedInferenceKeys.contains(resetMemoryKey(provider: provider, accountID: resolved))
    }

    func dismissInferenceNotice(for provider: UsageProvider, accountID: String? = nil) {
        guard let resolved = accountID ?? effectiveViewingAccountID(for: provider), !resolved.isEmpty else { return }
        dismissedInferenceKeys.insert(resetMemoryKey(provider: provider, accountID: resolved))
    }

    func dismissDashboardNotice() {
        dashboardNotice = nil
    }

    func dismissAlarmDeliveryNotice() {
        alarmDeliveryNotice = nil
    }

    private func recordResetTransitions(
        provider: UsageProvider,
        accountID: String?,
        previousFiveHour: QuotaWindowObservation?,
        currentFiveHour: QuotaWindowObservation?,
        previousWeekly: QuotaWindowObservation?,
        currentWeekly: QuotaWindowObservation?
    ) {
        guard let accountID, !accountID.isEmpty else { return }
        let key = resetMemoryKey(provider: provider, accountID: accountID)
        dismissedInferenceKeys.remove(key)
        let original = accountResetMemories[key]
        var memory = original ?? AccountResetMemory()

        if let currentFiveHour {
            let res = QuotaResetInference.recordObservation(
                previous: previousFiveHour,
                current: currentFiveHour,
                memory: memory
            )
            memory = res.memory
            if let ev = res.event {
                logger.info("reset-detect [\(provider.rawValue)/\(accountID.prefix(8))] \(ev.summaryZh)")
            }
        }
        if let currentWeekly {
            let res = QuotaResetInference.recordObservation(
                previous: previousWeekly,
                current: currentWeekly,
                memory: memory
            )
            memory = res.memory
            if let ev = res.event {
                logger.info("reset-detect [\(provider.rawValue)/\(accountID.prefix(8))] \(ev.summaryZh)")
            }
        }

        if memory != original {
            accountResetMemories[key] = memory
            persistAccountResetMemories()
        }
    }

    private static func agyNativeWindowObservation(
        from groups: [AntigravityQuotaGroup],
        checkedAt: Date,
        period: QuotaWindowPeriod
    ) -> QuotaWindowObservation? {
        let targetWindow = period == .fiveHours ? "5h" : "weekly"
        let buckets = AntigravityQuotaGroup.nativeGroupsOnly(groups)
            .flatMap(\.activeBuckets)
            .filter { $0.window == targetWindow }
        guard let minRemaining = buckets.compactMap(\.remainingPercent).min() else { return nil }
        let earliestReset = buckets.compactMap(\.resetsAt).min()
        return QuotaWindowObservation(
            period: period,
            remainingPercent: minRemaining,
            observedAt: checkedAt,
            resetsAt: earliestReset
        )
    }

    private func postResetSpendAndMax(
        for provider: UsageProvider,
        accountID: String?,
        period: QuotaWindowPeriod,
        inferredResetAt: Date?
    ) -> (spendUSD: Double?, maxUSD: Double?) {
        let statusPeriod: StatusQuotaPeriod = period == .fiveHours ? .fiveHours : .weekly
        let key = CycleKey(provider: provider, accountID: accountID, period: statusPeriod)
        let config = cycleBudgetConfig(for: provider, period: statusPeriod, accountID: accountID)
        let maxUSD = config.maxUSD
        if let usage = cycleUsages[key] {
            if let inferredResetAt, usage.start >= inferredResetAt.addingTimeInterval(-120) {
                return (usage.usd, maxUSD)
            }
        }
        return (nil, maxUSD)
    }

    func codexProjection(
        forAccount accountID: String? = nil,
        period: QuotaWindowPeriod,
        now: Date = Date()
    ) -> QuotaWindowProjection {
        let resolved = accountID ?? effectiveViewingAccountID(for: .codex)
        let snap = codexSnapshot(forAccount: resolved)
        let obs: QuotaWindowObservation? = snap.flatMap { s in
            let rem = period == .fiveHours ? s.fiveHourRemainingPercent : s.weeklyRemainingPercent
            let rst = period == .fiveHours ? s.fiveHourResetsAt : s.weeklyResetsAt
            guard let rem else { return nil }
            return QuotaWindowObservation(period: period, remainingPercent: rem, observedAt: s.observedAt, resetsAt: rst)
        }
        let memory = resetMemory(for: .codex, accountID: resolved)
        let isLive = resolved.map { isAccountActive($0, for: .codex) } ?? true
        let lastAct = lastLocalActivity(for: .codex, accountID: resolved)
        let inferredResetRef = obs?.resetsAt ?? memory?.lastKnownResetAt(for: period)
        let (postSpend, maxUSD) = postResetSpendAndMax(for: .codex, accountID: resolved, period: period, inferredResetAt: inferredResetRef)
        return QuotaResetInference.project(
            observation: obs,
            memory: memory,
            period: period,
            isAccountLiveActive: isLive,
            lastLocalActivityAt: lastAct,
            postResetSpendUSD: postSpend,
            historicalImpliedMaxUSD: maxUSD,
            now: now
        )
    }

    func claudeProjection(
        forAccount accountID: String? = nil,
        period: QuotaWindowPeriod,
        now: Date = Date()
    ) -> QuotaWindowProjection {
        let resolved = accountID ?? effectiveViewingAccountID(for: .claude)
        let snap = claudeSnapshot(forAccount: resolved)
        let cPeriod: ClaudeQuotaPeriod = period == .fiveHours ? .fiveHours : .weekly
        let obs: QuotaWindowObservation? = snap.flatMap { s in
            guard let w = s.allModelsUnfiltered(cPeriod) else { return nil }
            return QuotaWindowObservation(period: period, remainingPercent: w.remainingPercent, observedAt: s.observedAt, resetsAt: w.resetsAt)
        }
        let memory = resetMemory(for: .claude, accountID: resolved)
        let isLive = resolved.map { isAccountActive($0, for: .claude) } ?? true
        let lastAct = lastLocalActivity(for: .claude, accountID: resolved)
        let inferredResetRef = obs?.resetsAt ?? memory?.lastKnownResetAt(for: period)
        let (postSpend, maxUSD) = postResetSpendAndMax(for: .claude, accountID: resolved, period: period, inferredResetAt: inferredResetRef)
        return QuotaResetInference.project(
            observation: obs,
            memory: memory,
            period: period,
            isAccountLiveActive: isLive,
            lastLocalActivityAt: lastAct,
            postResetSpendUSD: postSpend,
            historicalImpliedMaxUSD: maxUSD,
            now: now
        )
    }

    func agyProjection(
        forAccount accountID: String? = nil,
        period: QuotaWindowPeriod,
        now: Date = Date()
    ) -> QuotaWindowProjection {
        let resolved = accountID ?? effectiveViewingAccountID(for: .agy)
        let reading = agyReading(forAccount: resolved, routedOnly: false)
        let obs = reading.flatMap { Self.agyNativeWindowObservation(from: $0.groups, checkedAt: $0.checkedAt, period: period) }
        let memory = resetMemory(for: .agy, accountID: resolved)
        let isLive: Bool = {
            guard let resolved else { return false }
            if resolved == activeAGYDesktopAccountID && Self.isAGYDesktopRunning && (agyDesktopRPCLive || agyDesktopIdentityLive) { return true }
            if resolved == activeAGYCLIAccountID && agyClient.isAvailable { return true }
            if resolved == activeAccountIDs[.agy] && (agyClient.isAvailable || agyDesktopRPCLive || agyDesktopIdentityLive) { return true }
            return false
        }()
        let lastAct = lastLocalActivity(for: .agy, accountID: resolved)
        let inferredResetRef = obs?.resetsAt ?? memory?.lastKnownResetAt(for: period)
        let (postSpend, maxUSD) = postResetSpendAndMax(for: .agy, accountID: resolved, period: period, inferredResetAt: inferredResetRef)
        return QuotaResetInference.project(
            observation: obs,
            memory: memory,
            period: period,
            isAccountLiveActive: isLive,
            lastLocalActivityAt: lastAct,
            postResetSpendUSD: postSpend,
            historicalImpliedMaxUSD: maxUSD,
            now: now
        )
    }

    /// Best single headline projection (prefers weekly when available, else 5h) for account switcher pills & badges.
    func primaryRemainingProjection(
        for provider: UsageProvider,
        accountID: String?,
        now: Date = Date()
    ) -> QuotaWindowProjection {
        let weekly: QuotaWindowProjection
        let five: QuotaWindowProjection
        switch provider {
        case .codex:
            weekly = codexProjection(forAccount: accountID, period: .weekly, now: now)
            five = codexProjection(forAccount: accountID, period: .fiveHours, now: now)
        case .claude:
            weekly = claudeProjection(forAccount: accountID, period: .weekly, now: now)
            five = claudeProjection(forAccount: accountID, period: .fiveHours, now: now)
        case .agy:
            weekly = agyProjection(forAccount: accountID, period: .weekly, now: now)
            five = agyProjection(forAccount: accountID, period: .fiveHours, now: now)
        }
        if weekly.effectiveRemainingPercent != nil {
            return weekly
        }
        if five.effectiveRemainingPercent != nil {
            return five
        }
        return weekly.estimatedNextResetAt != nil ? weekly : five
    }

    // MARK: - Derived Status Properties

    static var isCodexAppRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: codexBundleID).isEmpty
    }

    static var isClaudeAppRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundleID).isEmpty
    }

    static var isAGYDesktopRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: agyBundleID).isEmpty
    }

    var effectiveStatusProvider: UsageProvider {
        if let selectedStatusProvider { return selectedStatusProvider }
        if Self.isCodexAppRunning { return .codex }
        if Self.isClaudeAppRunning { return .claude }
        if Self.isAGYDesktopRunning { return .agy }
        return .codex
    }

    var showsAntigravity: Bool {
        agyClient.isAvailable || agyClient.isDesktopAvailable
    }

    /// Native AGY model groups only (e.g. "Gemini Models") for the currently viewed AGY account.
    var currentAGYReading: AntigravityCache.Reading? {
        agyReading(forAccount: effectiveViewingAccountID(for: .agy), routedOnly: false)
    }

    /// Third-party routed AGY model groups (e.g. "Claude and GPT models") for the currently viewed AGY account.
    var currentAGYRoutedReading: AntigravityCache.Reading? {
        agyReading(forAccount: effectiveViewingAccountID(for: .agy), routedOnly: true)
    }

    var isRefreshingCurrentTab: Bool {
        switch selectedTabProvider {
        case .codex: isRefreshingCodex
        case .claude: isRefreshingClaude
        case .agy: isRefreshingAGY
        }
    }

    func headlinePercent(
        for provider: UsageProvider,
        accountID: String? = nil,
        period: StatusQuotaPeriod? = nil,
        now: Date = Date()
    ) -> Double? {
        let resolvedPeriod = period ?? selectedStatusPeriod
        let resolvedAccount = accountID ?? effectiveViewingAccountID(for: provider)
        switch provider {
        case .codex:
            guard let snap = codexSnapshot(forAccount: resolvedAccount) else { return nil }
            let five = snap.isFiveHourActive(at: now) ? snap.fiveHourRemainingPercent : nil
            let week = snap.isWeeklyActive(at: now) ? snap.weeklyRemainingPercent : nil
            return resolvedPeriod == .fiveHours ? (five ?? week) : (week ?? five)
        case .claude:
            guard let snap = claudeSnapshot(forAccount: resolvedAccount) else { return nil }
            let five = snap.allModels(.fiveHours, at: now)
            let week = snap.allModels(.weekly, at: now)
            let target = resolvedPeriod == .fiveHours ? (five ?? week) : (week ?? five)
            return target.map { claudeShowUsed ? $0.usedPercent : $0.remainingPercent }
        case .agy:
            guard let reading = agyReading(forAccount: resolvedAccount, routedOnly: false) else { return nil }
            let five = reading.groups.flatMap(\.activeBuckets)
                .filter { $0.window == "5h" && reading.isValid($0, now: now) }
                .compactMap(\.remainingPercent).min()
            let week = reading.groups.flatMap(\.activeBuckets)
                .filter { $0.window == "weekly" && reading.isValid($0, now: now) }
                .compactMap(\.remainingPercent).min()
            return resolvedPeriod == .fiveHours ? (five ?? week) : (week ?? five)
        }
    }

    // MARK: - Manual Actions

    func refreshSelectedProviderManual() {
        switch selectedTabProvider {
        case .codex: refreshCodex(force: true)
        case .claude: refreshClaude(manual: true, live: true)
        case .agy: refreshAGYManual()
        }
        loadSelectedCostOnDemand(force: true)
        loadCycleUsagesForSelectedProvider(force: true)
        refreshCustomHarnesses()
    }

    func refreshAllManual() {
        refreshCodex(force: true)
        refreshClaude(manual: true, live: claudeMethod == .live)
        refreshAGYManual()
        loadSelectedCostOnDemand(force: true)
        loadCycleUsagesForSelectedProvider(force: true)
        refreshCustomHarnesses()
    }

    func pinProviderToMenuBar(_ provider: UsageProvider) {
        selectedStatusProvider = (selectedStatusProvider == provider) ? nil : provider
        refreshActiveMenuBarProvider(force: false)
    }

    func authorizeClaude() {
        guard claudeNeedsAuthorization, claudeTask == nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        refreshClaude(manual: true, live: true, allowKeychainInteraction: true)
    }

    func openDetailedUsageInBrowser() {
        guard !openingDashboard else { return }
        openingDashboard = true
        dashboardNotice = "正在打开多平台详细看板…"
        let server: LocalDashboardServer
        if let existing = dashboardServer {
            server = existing
        } else {
            let created = LocalDashboardServer(store: self, costScanner: costScanner, legacyUsageClient: usageClient)
            dashboardServer = created
            server = created
        }
        let rangeRaw = selectedUsageRange.rawValue
        Task { [weak self] in
            defer { self?.openingDashboard = false }
            do {
                let baseURL = try await server.ensureStarted(initialTab: "overview")
                var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
                comps?.queryItems = [
                    URLQueryItem(name: "tab", value: "overview"),
                    URLQueryItem(name: "range", value: rangeRaw),
                ]
                let target = comps?.url ?? baseURL
                self?.dashboardNotice = nil
                self?.onRequestClosePopover?()

                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.open(target, configuration: config) { _, openError in
                    guard openError != nil else { return }
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    process.arguments = [target.absoluteString]
                    try? process.run()
                }
            } catch {
                self?.dashboardNotice = "无法打开详细用量：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Background Timer

    private func handleBackgroundTimer() {
        guard !isTerminating else { return }
        let switched = syncLiveLocalIdentities(triggerSwitchRefresh: false).union(pendingSwitchRefresh)
        pendingSwitchRefresh.removeAll()
        if isPopoverOpen {
            refreshCodex(force: switched.contains(.codex))
            refreshClaude(manual: false, live: false, force: switched.contains(.claude))
            refreshAGYAutoIfRunning(force: switched.contains(.agy))
        } else {
            let statusProvider = effectiveStatusProvider
            refreshActiveMenuBarProvider(force: switched.contains(statusProvider))
            // Also refresh any non-menubar provider that switched accounts so Desktop Widget & cache stay live.
            for provider in switched where provider != statusProvider {
                switch provider {
                case .codex: refreshCodex(force: true)
                case .claude: refreshClaude(manual: false, live: false, force: true)
                case .agy: refreshAGYAutoIfRunning(force: true, minInterval: 0)
                }
            }
        }
        evaluateDueAlarmsAndScheduleNext()
        refreshCustomHarnesses()
        notifyMenuBarChanged()
    }

    private func refreshActiveMenuBarProvider(force: Bool) {
        switch effectiveStatusProvider {
        case .codex:
            Task { [weak self] in
                await self?.hydrateLocalCodexBaseline()
                self?.refreshCodex(force: force)
            }
        case .claude:
            refreshClaude(manual: force, live: force && claudeMethod == .live)
        case .agy:
            refreshAGYAutoIfRunning(force: force)
        }
    }

    // MARK: - Codex Refresh (Multi-Account Isolated)

    private func storeCodexSnapshot(_ snapshot: QuotaSnapshot, setAsActive: Bool) {
        if let aid = snapshot.accountIdentifier, !aid.isEmpty {
            let prev = codexSnapshotsByAccount[aid]
            recordResetTransitions(
                provider: .codex,
                accountID: aid,
                previousFiveHour: prev?.fiveHourRemainingPercent.map {
                    QuotaWindowObservation(period: .fiveHours, remainingPercent: $0, observedAt: prev!.observedAt, resetsAt: prev!.fiveHourResetsAt)
                },
                currentFiveHour: snapshot.fiveHourRemainingPercent.map {
                    QuotaWindowObservation(period: .fiveHours, remainingPercent: $0, observedAt: snapshot.observedAt, resetsAt: snapshot.fiveHourResetsAt)
                },
                previousWeekly: prev?.weeklyRemainingPercent.map {
                    QuotaWindowObservation(period: .weekly, remainingPercent: $0, observedAt: prev!.observedAt, resetsAt: prev!.weeklyResetsAt)
                },
                currentWeekly: snapshot.weeklyRemainingPercent.map {
                    QuotaWindowObservation(period: .weekly, remainingPercent: $0, observedAt: snapshot.observedAt, resetsAt: snapshot.weeklyResetsAt)
                }
            )
            codexSnapshotsByAccount[aid] = snapshot
            persistCodexSnapshotsByAccount()
            registerAccount(
                AccountIdentity(
                    id: aid,
                    email: snapshot.accountEmail,
                    displayName: snapshot.accountName,
                    planType: snapshot.planType,
                    observedAt: snapshot.observedAt
                ),
                for: .codex,
                setAsActive: setAsActive
            )
            if setAsActive || activeAccountID(for: .codex) == aid {
                legacyCodexSnapshot = snapshot
                persistCodexSnapshot(snapshot)
            }
        } else {
            legacyCodexSnapshot = snapshot
            persistCodexSnapshot(snapshot)
        }
    }

    private func hydrateLocalCodexBaseline() async {
        let verifiedIDs = Set((accountProfiles[.codex] ?? []).map(\.id))
        let liveID = CodexQuotaClient.currentAccountIdentity()?.id
        var targets = verifiedIDs
        if let liveID, !liveID.isEmpty { targets.insert(liveID) }
        guard !targets.isEmpty else { return }

        let localByAccount = await Task.detached(priority: .utility) {
            CodexQuotaClient.readLatestLocalSnapshotsByAccount(targetAccountIDs: targets)
        }.value
        guard !localByAccount.isEmpty else { return }
        var anyChanged = false
        for (aid, local) in localByAccount where targets.contains(aid) {
            let existing = codexSnapshotsByAccount[aid]
            if existing == nil || local.observedAt > existing!.observedAt {
                storeCodexSnapshot(local, setAsActive: aid == liveID)
                anyChanged = true
            }
        }
        if anyChanged {
            notifyMenuBarChanged()
            if isPopoverOpen && selectedTabProvider == .codex {
                loadCycleUsagesForSelectedProvider(force: false)
                if selectedUsageRange == .currentCycle {
                    loadSelectedCostOnDemand(force: false)
                }
            }
        }
    }

    func refreshCodex(force: Bool) {
        guard !isTerminating, codexTask == nil else { return }
        let now = Date()
        let liveIdentity = CodexQuotaClient.currentAccountIdentity()
        var accountJustSwitched = false
        if let liveIdentity {
            accountJustSwitched = registerAccount(liveIdentity, for: .codex, setAsActive: true)
            if accountJustSwitched {
                codexRefreshState = QuotaRefreshState(refreshInterval: 5 * 60)
            }
        }
        let activeSnap = codexSnapshot(forAccount: liveIdentity?.id ?? activeAccountID(for: .codex))

        if codexMethod == .localOnly {
            isRefreshingCodex = true
            let expectedID = liveIdentity?.id
            codexTask = Task { [weak self] in
                defer {
                    self?.codexTask = nil
                    self?.isRefreshingCodex = false
                }
                let local = await Task.detached(priority: .utility) {
                    CodexQuotaClient.readLocalSessionSnapshot(expectedAccountID: expectedID)
                }.value
                guard !Task.isCancelled else { return }
                if let local {
                    self?.storeCodexSnapshot(local, setAsActive: true)
                    self?.codexError = nil
                } else if activeSnap == nil {
                    self?.codexError = "未找到本机 Codex 日志"
                }
                self?.notifyMenuBarChanged()
            }
            return
        }

        let needsResetRefresh = activeSnap.map {
            ($0.fiveHourResetsAt.map { $0 <= now } ?? false) || ($0.weeklyResetsAt.map { $0 <= now } ?? false)
        } ?? true

        let effectiveForce = force || accountJustSwitched
        if !effectiveForce && !needsResetRefresh && !codexRefreshState.shouldRefresh(now: now) { return }
        if !effectiveForce, let snap = activeSnap, snap.source != .localSession,
           now.timeIntervalSince(snap.observedAt) < 180, !needsResetRefresh {
            return
        }

        codexRefreshState.recordAttempt(now: now)
        if codexClient == nil {
            do {
                codexClient = try CodexQuotaClient(preferAccountAPI: codexMethod == .preferred)
            } catch {
                codexError = error.localizedDescription
                codexRefreshState.recordFailure(now: now)
                notifyMenuBarChanged()
                return
            }
        }
        guard let client = codexClient else { return }
        isRefreshingCodex = true

        codexTask = Task { [weak self] in
            defer {
                self?.codexTask = nil
                self?.isRefreshingCodex = false
            }
            do {
                let snapshot = try await client.fetch()
                guard !Task.isCancelled else { return }
                self?.storeCodexSnapshot(snapshot, setAsActive: true)
                self?.codexError = nil
                self?.codexRefreshState.recordSuccess(value: snapshot.displayValue)
                self?.notifyMenuBarChanged()
                if self?.isPopoverOpen == true, self?.selectedTabProvider == .codex {
                    self?.loadCycleUsagesForSelectedProvider(force: false)
                    if self?.selectedUsageRange == .currentCycle {
                        self?.loadSelectedCostOnDemand(force: false)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let expectedID = CodexQuotaClient.currentAccountIdentity()?.id
                let local = await Task.detached(priority: .utility) {
                    CodexQuotaClient.readLocalSessionSnapshot(expectedAccountID: expectedID)
                }.value
                if let local {
                    let prev = self?.codexSnapshot(forAccount: local.accountIdentifier)
                    if prev == nil || local.observedAt > prev!.observedAt {
                        self?.storeCodexSnapshot(local, setAsActive: local.accountIdentifier == expectedID)
                    }
                }
                self?.codexError = error.localizedDescription
                self?.codexRefreshState.recordFailure()
                self?.notifyMenuBarChanged()
            }
        }
    }

    // MARK: - Claude Refresh (Multi-Account Isolated)

    private func storeClaudeSnapshot(_ snapshot: ClaudeDesktopUsageSnapshot) {
        if let aid = snapshot.accountIdentifier, !aid.isEmpty {
            let prev = claudeSnapshotsByAccount[aid]
            recordResetTransitions(
                provider: .claude,
                accountID: aid,
                previousFiveHour: prev?.allModelsUnfiltered(.fiveHours).map {
                    QuotaWindowObservation(period: .fiveHours, remainingPercent: $0.remainingPercent, observedAt: prev!.observedAt, resetsAt: $0.resetsAt)
                },
                currentFiveHour: snapshot.allModelsUnfiltered(.fiveHours).map {
                    QuotaWindowObservation(period: .fiveHours, remainingPercent: $0.remainingPercent, observedAt: snapshot.observedAt, resetsAt: $0.resetsAt)
                },
                previousWeekly: prev?.allModelsUnfiltered(.weekly).map {
                    QuotaWindowObservation(period: .weekly, remainingPercent: $0.remainingPercent, observedAt: prev!.observedAt, resetsAt: $0.resetsAt)
                },
                currentWeekly: snapshot.allModelsUnfiltered(.weekly).map {
                    QuotaWindowObservation(period: .weekly, remainingPercent: $0.remainingPercent, observedAt: snapshot.observedAt, resetsAt: $0.resetsAt)
                }
            )
            claudeSnapshotsByAccount[aid] = snapshot
            persistClaudeSnapshotsByAccount()
            registerAccount(
                AccountIdentity(
                    id: aid,
                    email: snapshot.accountEmail,
                    observedAt: snapshot.observedAt
                ),
                for: .claude,
                setAsActive: true
            )
        }
        legacyClaudeSnapshot = snapshot
        persistClaudeSnapshot(snapshot)
    }

    func refreshClaude(manual: Bool, live: Bool, force: Bool = false, allowKeychainInteraction: Bool = false) {
        guard !isTerminating, claudeTask == nil else { return }
        let now = Date()
        let liveIdentity = ClaudeDesktopUsageClient.currentAccountIdentity()
        var accountJustSwitched = false
        if let liveIdentity {
            accountJustSwitched = registerAccount(liveIdentity, for: .claude, setAsActive: true)
            if accountJustSwitched {
                claudeRefreshState = QuotaRefreshState(refreshInterval: 5 * 60)
            }
        }
        let activeSnap = claudeSnapshot(forAccount: liveIdentity?.id ?? activeAccountID(for: .claude))
        let effectiveForce = force || accountJustSwitched

        if manual {
            if !allowKeychainInteraction, !effectiveForce, let last = lastClaudeManualAttemptAt, now.timeIntervalSince(last) < 10 {
                return
            }
        } else if !effectiveForce {
            if !claudeRefreshState.shouldRefresh(now: now) { return }
            if let snap = activeSnap, now.timeIntervalSince(snap.observedAt) < 180 { return }
        }

        let preferCache = claudeMethod == .preferred && !live
        let previousObserved = (live || effectiveForce) ? nil : activeSnap?.observedAt
        claudeRefreshState.recordAttempt(now: now)
        if manual { lastClaudeManualAttemptAt = now }
        isRefreshingClaude = true

        claudeTask = Task { [weak self, claudeClient] in
            defer {
                self?.claudeTask = nil
                self?.isRefreshingClaude = false
            }
            do {
                let snapshot = try await claudeClient.fetch(
                    preferCache: preferCache,
                    notOlderThan: previousObserved,
                    allowKeychainInteraction: allowKeychainInteraction,
                    cacheFreshness: manual ? 120 : 5 * 60
                )
                guard !Task.isCancelled else { return }
                let prev = self?.claudeSnapshot(forAccount: snapshot.accountIdentifier)
                let changed = prev != snapshot
                self?.storeClaudeSnapshot(snapshot)
                self?.claudeError = nil
                self?.claudeNeedsAuthorization = false
                self?.claudeRefreshState.recordSuccess(now: snapshot.observedAt)
                if changed { self?.publishClaudeBillingAsync(snapshot) }
                self?.notifyMenuBarChanged()
                if self?.isPopoverOpen == true, self?.selectedTabProvider == .claude {
                    self?.loadCycleUsagesForSelectedProvider(force: false)
                    if self?.selectedUsageRange == .currentCycle {
                        self?.loadSelectedCostOnDemand(force: false)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                // Never wipe claudeSnapshot on transient error!
                self?.claudeError = error.localizedDescription
                self?.claudeRefreshState.recordFailure()
                if case ClaudeDesktopUsageError.keychainAccess = error {
                    self?.claudeNeedsAuthorization = true
                } else {
                    self?.claudeNeedsAuthorization = false
                }
                self?.notifyMenuBarChanged()
            }
        }
    }

    // MARK: - Antigravity Refresh (Dual-Surface Desktop + CLI Multi-Account Aware)

    @discardableResult
    private func recordAGYResult(_ result: AntigravityQuotaResult, source: String) -> Bool {
        let surface = result.isDesktop ? "desktop" : "cli"
        let accountID = result.account?.id
        let prev = accountID.flatMap { antigravityCache.reading(forAccount: $0) }
        let quotaChanged = prev?.groups != result.groups
        let now = Date()
        if let accountID, !accountID.isEmpty {
            recordResetTransitions(
                provider: .agy,
                accountID: accountID,
                previousFiveHour: prev.flatMap { Self.agyNativeWindowObservation(from: $0.groups, checkedAt: $0.checkedAt, period: .fiveHours) },
                currentFiveHour: Self.agyNativeWindowObservation(from: result.groups, checkedAt: now, period: .fiveHours),
                previousWeekly: prev.flatMap { Self.agyNativeWindowObservation(from: $0.groups, checkedAt: $0.checkedAt, period: .weekly) },
                currentWeekly: Self.agyNativeWindowObservation(from: result.groups, checkedAt: now, period: .weekly)
            )
        }
        antigravityCache.record(result.groups, source: source, desktop: result.isDesktop, account: result.account)
        antigravityCache.save()
        if let account = result.account {
            registerAccount(account, for: .agy, setAsActive: true, surface: surface)
        }
        return quotaChanged
    }

    private func shouldRunAGYCommandAuto(force: Bool, fromUserOpen: Bool = false, now: Date) -> Bool {
        guard agyClient.isAvailable, agyMethod != .desktop else { return false }
        if force { return true }
        let minRetryGap: TimeInterval = fromUserOpen ? 20 : 60
        if let lastAttempt = lastAGYCommandAttemptAt, now.timeIntervalSince(lastAttempt) < minRetryGap {
            return false
        }
        let activeID = activeAccountID(for: .agy) ?? activeAGYCLIAccountID
        let current = activeID != nil
            ? rawAGYReading(forAccount: activeID)
            : antigravityCache.freshestReading()
        let needsResetRefresh = current.map { reading in
            reading.groups.flatMap(\.activeBuckets).contains { bucket in
                bucket.resetsAt.map { $0 <= now } ?? false
            }
        } ?? true
        // When the user explicitly opens the popover or switches to the AGY tab, bypass background failure backoff
        // (while still honoring the 20s anti-spam guard) if the last attempt failed, a reset passed, or cache is >= 3m old.
        if fromUserOpen {
            if agyError != nil || needsResetRefresh { return true }
            if let current, now.timeIntervalSince(current.checkedAt) >= 3 * 60 { return true }
        }
        if agyError != nil && !agyCommandRefreshState.shouldRefresh(now: now) {
            return false
        }
        // Grant a 35s scheduling grace window on the 5-minute background timer (which has 30s tolerance)
        // and use a 4m15s freshness floor so 15–35s CLI runs never cause every second 5-minute tick to skip.
        let timerGrace: TimeInterval = 35
        if !needsResetRefresh && !agyCommandRefreshState.shouldRefresh(now: now.addingTimeInterval(timerGrace)) {
            return false
        }
        if let current, !needsResetRefresh, now.timeIntervalSince(current.checkedAt) < (4 * 60 + 15) {
            return false
        }
        return true
    }

    private func refreshAGYAutoIfRunning(
        force: Bool = false,
        minInterval: TimeInterval = 120,
        fromUserOpen: Bool = false
    ) {
        guard !isTerminating, agyTask == nil, showsAntigravity else { return }
        let now = Date()
        let method = agyMethod
        let desktopRunning = Self.isAGYDesktopRunning
        guard desktopRunning || agyClient.isAvailable else { return }

        let wantsCLIAutoFallback = shouldRunAGYCommandAuto(force: force, fromUserOpen: fromUserOpen, now: now)
        if method == .command {
            guard wantsCLIAutoFallback else { return }
        } else {
            if !force && !wantsCLIAutoFallback,
               let last = lastAGYAutoFetchAt,
               now.timeIntervalSince(last) < minInterval {
                return
            }
        }

        lastAGYAutoFetchAt = now
        isRefreshingAGY = true
        agyTask = Task { [weak self, agyClient] in
            defer {
                self?.agyTask = nil
                self?.isRefreshingAGY = false
            }
            var results: [(AntigravityQuotaResult, String)] = []
            var localError: Error?
            var commandError: Error?
            var desktopSucceeded = false

            // 1. Try running Desktop / CLI localhost RPC when not restricted to CLI command mode.
            if method != .command {
                if desktopRunning {
                    do {
                        let desk = try await agyClient.fetchRunningQuotaWithIdentity(desktop: true)
                        desktopSucceeded = true
                        results.append((desk, "桌面实时"))
                    } catch is CancellationError {
                        return
                    } catch {
                        localError = error
                    }
                }
                if method == .cliPreferred && agyClient.isAvailable {
                    if let cli = try? await agyClient.fetchRunningQuotaWithIdentity(desktop: false) {
                        results.append((cli, "CLI 本地"))
                    }
                }
            }

            // 2. If local RPC isn't available (e.g. Antigravity Desktop v2.41+ removed --csrf_token) or CLI mode is selected,
            // fall back automatically to the official `agy usage --json` CLI command with 5-minute / backoff throttling.
            if results.isEmpty, let self, self.shouldRunAGYCommandAuto(force: force, fromUserOpen: fromUserOpen, now: Date()) {
                let attemptNow = Date()
                self.lastAGYCommandAttemptAt = attemptNow
                self.agyCommandRefreshState.recordAttempt(now: attemptNow)
                do {
                    let cmd = try await agyClient.fetchWithIdentity()
                    results.append((cmd, "CLI 实时"))
                    // Anchor next refresh window to attempt start so slow CLI calls don't drift past the next 5-minute timer tick.
                    self.agyCommandRefreshState.recordSuccess(now: attemptNow)
                } catch is CancellationError {
                    return
                } catch {
                    self.agyCommandRefreshState.recordFailure(now: Date())
                    commandError = error
                }
            }

            guard !Task.isCancelled else { return }
            self?.agyDesktopRPCLive = desktopSucceeded
            if desktopSucceeded { self?.agyDesktopIdentityLive = true }
            if !results.isEmpty {
                // Record CLI first, Desktop second so Desktop stays primary when both are active.
                var anyQuotaChanged = false
                for (res, src) in results.reversed() {
                    if self?.recordAGYResult(res, source: src) == true {
                        anyQuotaChanged = true
                    }
                }
                self?.agyError = nil
                self?.notifyMenuBarChanged()
                if self?.isPopoverOpen == true, self?.selectedTabProvider == .agy {
                    self?.loadCycleUsagesForSelectedProvider(force: anyQuotaChanged)
                    if anyQuotaChanged || self?.selectedUsageRange == .currentCycle {
                        self?.loadSelectedCostOnDemand(force: anyQuotaChanged)
                    }
                }
            } else if let commandError {
                self?.agyError = commandError.localizedDescription
                self?.notifyMenuBarChanged()
            } else if method == .desktop, let localError {
                self?.agyError = localError.localizedDescription
                self?.notifyMenuBarChanged()
            } else if let localError, self?.currentAGYReading == nil {
                self?.agyError = localError.localizedDescription
                self?.notifyMenuBarChanged()
            }
        }
    }

    func refreshAGYManual() {
        guard !isTerminating, agyTask == nil, showsAntigravity else { return }
        syncLiveLocalIdentities(triggerSwitchRefresh: false)
        let method = agyMethod
        let hasDistinctCLIAccount = activeAGYCLIAccountID != nil
            && activeAGYCLIAccountID != activeAGYDesktopAccountID
        let wantsCLI = hasDistinctCLIAccount && (
            effectiveViewingAccountID(for: .agy) == activeAGYCLIAccountID
                || rawAGYReading(forAccount: activeAGYCLIAccountID) == nil
        )
        isRefreshingAGY = true
        agyError = nil

        agyTask = Task { [weak self, agyClient] in
            defer {
                self?.agyTask = nil
                self?.isRefreshingAGY = false
            }
            var desktopSucceeded = false
            do {
                var results: [(AntigravityQuotaResult, String)] = []
                switch method {
                case .desktop:
                    let desk = try await agyClient.fetchRunningQuotaWithIdentity(desktop: true)
                    desktopSucceeded = true
                    results.append((desk, "桌面实时"))
                case .cliPreferred:
                    if let desk = try? await agyClient.fetchRunningQuotaWithIdentity(desktop: true) {
                        desktopSucceeded = true
                        results.append((desk, "桌面实时"))
                    }
                    if let local = try? await agyClient.fetchRunningQuotaWithIdentity(desktop: false) {
                        results.append((local, "CLI 本地"))
                    } else if results.isEmpty {
                        let attemptNow = Date()
                        self?.lastAGYCommandAttemptAt = attemptNow
                        self?.agyCommandRefreshState.recordAttempt(now: attemptNow)
                        let cmd = try await agyClient.fetchWithIdentity()
                        self?.agyCommandRefreshState.recordSuccess(now: attemptNow)
                        results.append((cmd, "CLI 实时"))
                    } else if wantsCLI && agyClient.isAvailable {
                        let attemptNow = Date()
                        self?.lastAGYCommandAttemptAt = attemptNow
                        self?.agyCommandRefreshState.recordAttempt(now: attemptNow)
                        if let cmd = try? await agyClient.fetchWithIdentity() {
                            self?.agyCommandRefreshState.recordSuccess(now: attemptNow)
                            results.append((cmd, "CLI 实时"))
                        }
                    }
                case .command:
                    let attemptNow = Date()
                    self?.lastAGYCommandAttemptAt = attemptNow
                    self?.agyCommandRefreshState.recordAttempt(now: attemptNow)
                    let cmd = try await agyClient.fetchWithIdentity()
                    self?.agyCommandRefreshState.recordSuccess(now: attemptNow)
                    results.append((cmd, "CLI 实时"))
                }
                guard !Task.isCancelled else { return }
                self?.agyDesktopRPCLive = desktopSucceeded
                for (res, src) in results.reversed() {
                    self?.recordAGYResult(res, source: src)
                }
                self?.agyError = nil
                self?.lastAGYAutoFetchAt = Date()
                self?.notifyMenuBarChanged()
                if self?.isPopoverOpen == true, self?.selectedTabProvider == .agy {
                    self?.loadCycleUsagesForSelectedProvider(force: true)
                    self?.loadSelectedCostOnDemand(force: true)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.agyDesktopRPCLive = desktopSucceeded
                if method != .desktop {
                    self?.agyCommandRefreshState.recordFailure(now: Date())
                }
                self?.agyError = error.localizedDescription
                self?.notifyMenuBarChanged()
            }
        }
    }

    // MARK: - On-Demand Usage & Cost Analytics (Only Active Provider + Selected Account/Scope + Range)

    func currentCycleBounds(
        for provider: UsageProvider,
        accountID: String? = nil,
        now: Date = Date()
    ) -> (start: Date, resetsAt: Date, period: StatusQuotaPeriod)? {
        let primary = selectedStatusPeriod
        let fallback: StatusQuotaPeriod = primary == .weekly ? .fiveHours : .weekly
        if let bounds = cycleWindowBounds(for: provider, period: primary, accountID: accountID, now: now) {
            return (bounds.start, bounds.resetsAt, primary)
        }
        if let bounds = cycleWindowBounds(for: provider, period: fallback, accountID: accountID, now: now) {
            return (bounds.start, bounds.resetsAt, fallback)
        }
        return nil
    }

    func loadSelectedCostOnDemand(force: Bool) {
        let uiProvider = selectedTabProvider
        let provider = uiProvider.costProvider
        let range = selectedUsageRange
        let accountID = effectiveViewingAccountID(for: uiProvider)
        let filter = costAccountFilter(
            for: uiProvider,
            accountID: accountID,
            forceSingleAccount: range == .currentCycle
        )
        let key = CostCacheKey(provider: provider, range: range, filterKey: filter.cacheKeyFragment)

        let customStart: Date?
        if range == .currentCycle {
            guard let bounds = currentCycleBounds(for: uiProvider, accountID: accountID) else {
                activeCostTask?.cancel()
                activeCostTask = nil
                if loadingCostKey == key { loadingCostKey = nil }
                costSummaries.removeValue(forKey: key)
                return
            }
            customStart = bounds.start
        } else {
            customStart = nil
        }

        let ttl: TimeInterval = range == .all ? 300 : 60
        if !force, let cached = costSummaries[key], Date().timeIntervalSince(cached.computedAt) < ttl {
            if range != .currentCycle || cached.periodStart == customStart {
                return
            }
        }

        activeCostTask?.cancel()
        loadingCostKey = key
        activeCostTask = Task { [weak self, costScanner] in
            defer {
                if self?.loadingCostKey == key {
                    self?.loadingCostKey = nil
                }
            }
            do {
                let summary = try await costScanner.scanProvider(
                    provider,
                    range: range,
                    customStart: customStart,
                    ttl: ttl,
                    force: force,
                    accountFilter: filter
                )
                guard !Task.isCancelled else { return }
                self?.costSummaries[key] = summary
            } catch {
                // Cancellation or missing logs are non-fatal.
            }
        }
    }

    private func cancelCostScan() {
        activeCostTask?.cancel()
        activeCostTask = nil
        activeCycleTask?.cancel()
        activeCycleTask = nil
        loadingCostKey = nil
    }

    // MARK: - Per-Account Quota-Cycle Usage & User Budget Calibration

    func cycleBudgetConfig(
        for provider: UsageProvider,
        period: StatusQuotaPeriod,
        accountID: String? = nil
    ) -> CycleBudgetConfig {
        let resolvedAccount = accountID ?? effectiveViewingAccountID(for: provider)
        let key = CycleKey(provider: provider, accountID: resolvedAccount, period: period)
        if let hit = cycleBudgets[key.storageID] { return hit }
        // Seamless single-account legacy migration fallback.
        if !hasMultipleAccounts(for: provider), let legacy = cycleBudgets[key.legacyStorageID] {
            return legacy
        }
        return CycleBudgetConfig()
    }

    func updateCycleBudget(
        for provider: UsageProvider,
        period: StatusQuotaPeriod,
        desiredUsedUSD: Double?,
        maxUSD: Double?,
        customStartDate: Date? = nil,
        resetsAt: Date?,
        accountID: String? = nil
    ) {
        let resolvedAccount = accountID ?? effectiveViewingAccountID(for: provider)
        let key = CycleKey(provider: provider, accountID: resolvedAccount, period: period)
        let prevStart = cycleBudgetConfig(for: provider, period: period, accountID: resolvedAccount).effectiveCustomStart(for: resetsAt)
        let localUSD = cycleUsages[key]?.usd ?? 0
        var config = CycleBudgetConfig()
        if let maxUSD, maxUSD.isFinite, maxUSD > 0 {
            config.maxUSD = maxUSD
        }
        if let desiredUsedUSD, desiredUsedUSD.isFinite, desiredUsedUSD >= 0 {
            let delta = desiredUsedUSD - localUSD
            if abs(delta) >= 0.005 {
                config.extraUsedUSD = delta
                config.offsetCycleResetEpoch = resetsAt?.timeIntervalSince1970
            }
        }
        if let customStartDate {
            config.customStartEpoch = customStartDate.timeIntervalSince1970
            config.startCycleResetEpoch = resetsAt?.timeIntervalSince1970
        }
        if config.maxUSD == nil && config.extraUsedUSD == 0 && config.customStartEpoch == nil {
            cycleBudgets.removeValue(forKey: key.storageID)
        } else {
            cycleBudgets[key.storageID] = config
        }
        persistCycleBudgets()

        let startChanged = (prevStart?.timeIntervalSince1970 != customStartDate?.timeIntervalSince1970)
        if startChanged {
            cycleUsages.removeValue(forKey: key)
            let filter = costAccountFilter(for: provider, accountID: resolvedAccount, forceSingleAccount: true)
            costSummaries.removeValue(forKey: CostCacheKey(provider: provider.costProvider, range: .currentCycle, filterKey: filter.cacheKeyFragment))
            if provider == selectedTabProvider {
                loadCycleUsagesForSelectedProvider(force: true)
                if selectedUsageRange == .currentCycle {
                    loadSelectedCostOnDemand(force: true)
                }
            }
        }
    }

    func resetCycleBudget(
        for provider: UsageProvider,
        period: StatusQuotaPeriod,
        accountID: String? = nil
    ) {
        let resolvedAccount = accountID ?? effectiveViewingAccountID(for: provider)
        let key = CycleKey(provider: provider, accountID: resolvedAccount, period: period)
        let hadCustomStart = (cycleBudgets[key.storageID]?.customStartEpoch ?? cycleBudgets[key.legacyStorageID]?.customStartEpoch) != nil
        cycleBudgets.removeValue(forKey: key.storageID)
        if !hasMultipleAccounts(for: provider) {
            cycleBudgets.removeValue(forKey: key.legacyStorageID)
        }
        persistCycleBudgets()
        if hadCustomStart {
            cycleUsages.removeValue(forKey: key)
            let filter = costAccountFilter(for: provider, accountID: resolvedAccount, forceSingleAccount: true)
            costSummaries.removeValue(forKey: CostCacheKey(provider: provider.costProvider, range: .currentCycle, filterKey: filter.cacheKeyFragment))
            if provider == selectedTabProvider {
                loadCycleUsagesForSelectedProvider(force: true)
                if selectedUsageRange == .currentCycle {
                    loadSelectedCostOnDemand(force: true)
                }
            }
        }
    }

    func hasCustomCycleStart(for provider: UsageProvider, accountID: String? = nil, now: Date = Date()) -> Bool {
        let resolvedAccount = accountID ?? effectiveViewingAccountID(for: provider)
        guard let bounds = currentCycleBounds(for: provider, accountID: resolvedAccount, now: now) else { return false }
        return cycleBudgetConfig(for: provider, period: bounds.period, accountID: resolvedAccount).effectiveCustomStart(for: bounds.resetsAt) != nil
    }

    func cycleWindowBounds(
        for provider: UsageProvider,
        period: StatusQuotaPeriod,
        accountID: String? = nil,
        now: Date = Date()
    ) -> (start: Date, resetsAt: Date)? {
        let resolvedAccount = accountID ?? effectiveViewingAccountID(for: provider)
        let duration: TimeInterval = period == .fiveHours ? 5 * 60 * 60 : 7 * 24 * 60 * 60
        let resetsAt: Date?
        switch provider {
        case .codex:
            let snap = codexSnapshot(forAccount: resolvedAccount)
            resetsAt = period == .fiveHours ? snap?.fiveHourResetsAt : snap?.weeklyResetsAt
        case .claude:
            let p: ClaudeQuotaPeriod = period == .fiveHours ? .fiveHours : .weekly
            resetsAt = claudeSnapshot(forAccount: resolvedAccount)?.allModelsUnfiltered(p)?.resetsAt
        case .agy:
            let targetWindow = period == .fiveHours ? "5h" : "weekly"
            resetsAt = agyReading(forAccount: resolvedAccount, routedOnly: false)?.groups
                .flatMap(\.activeBuckets)
                .filter { $0.window == targetWindow }
                .compactMap(\.resetsAt)
                .filter { $0 > now }
                .min()
        }
        let config = cycleBudgetConfig(for: provider, period: period, accountID: resolvedAccount)
        if let customStart = config.effectiveCustomStart(for: resetsAt), customStart <= now {
            let effectiveReset = resetsAt ?? customStart.addingTimeInterval(duration)
            return (customStart, effectiveReset)
        }
        let qPeriod: QuotaWindowPeriod = period == .fiveHours ? .fiveHours : .weekly
        let memory = resetMemory(for: provider, accountID: resolvedAccount)
        if let resetsAt {
            let officialStart = resetsAt.addingTimeInterval(-duration)
            let adjustedStart = QuotaResetInference.effectiveCycleStart(
                officialStart: officialStart,
                period: qPeriod,
                memory: memory,
                now: now
            ) ?? officialStart
            if adjustedStart <= now {
                return (adjustedStart, resetsAt)
            }
        }
        // Fallback for offline/inferred-reset accounts or surge-anchored cycles without an active future resetsAt.
        let proj: QuotaWindowProjection
        switch provider {
        case .codex: proj = codexProjection(forAccount: resolvedAccount, period: qPeriod, now: now)
        case .claude: proj = claudeProjection(forAccount: resolvedAccount, period: qPeriod, now: now)
        case .agy: proj = agyProjection(forAccount: resolvedAccount, period: qPeriod, now: now)
        }
        if let inferredStart = proj.inferredResetAt, inferredStart <= now {
            let inferredEnd = proj.estimatedNextResetAt ?? inferredStart.addingTimeInterval(duration)
            return (inferredStart, inferredEnd)
        }
        if let surgeStart = QuotaResetInference.effectiveCycleStart(officialStart: nil, period: qPeriod, memory: memory, now: now),
           surgeStart <= now {
            return (surgeStart, surgeStart.addingTimeInterval(duration))
        }
        return nil
    }

    func cyclePresentation(
        for provider: UsageProvider,
        period: StatusQuotaPeriod,
        usedPercent: Double?,
        resetsAt: Date?,
        accountID: String? = nil,
        now: Date = Date()
    ) -> CycleUsagePresentation {
        let resolvedAccount = accountID ?? effectiveViewingAccountID(for: provider)
        let key = CycleKey(provider: provider, accountID: resolvedAccount, period: period)
        let usage = cycleUsages[key]
        let config = cycleBudgetConfig(for: provider, period: period, accountID: resolvedAccount)
        let customStart = config.effectiveCustomStart(for: resetsAt)
        let localUSD = usage?.usd ?? 0
        let extraUSD = config.effectiveExtraUsed(for: resetsAt)
        let totalUsed = max(0, localUSD + extraUSD)

        let impliedMax: Double?
        if let usedPercent, usedPercent >= 2.0, totalUsed > 0.01 {
            impliedMax = totalUsed / (usedPercent / 100.0)
        } else {
            impliedMax = nil
        }

        let effectiveMax = config.maxUSD ?? impliedMax
        let remaining = effectiveMax.map { max(0, $0 - totalUsed) }
        let duration: TimeInterval = period == .fiveHours ? 5 * 60 * 60 : 7 * 24 * 60 * 60
        let start = usage?.start ?? customStart ?? resetsAt?.addingTimeInterval(-duration)

        return CycleUsagePresentation(
            localUsedUSD: localUSD,
            extraUsedUSD: extraUSD,
            totalUsedUSD: totalUsed,
            totalTokens: usage?.totalTokens ?? 0,
            impliedMaxUSD: impliedMax,
            configuredMaxUSD: config.maxUSD,
            effectiveMaxUSD: effectiveMax,
            isMaxEstimated: config.maxUSD == nil && impliedMax != nil,
            remainingUSD: remaining,
            cycleStart: start,
            customCycleStart: customStart,
            resetsAt: resetsAt
        )
    }

    func agyRoutedCycleBounds(
        period: StatusQuotaPeriod,
        accountID: String? = nil,
        now: Date = Date()
    ) -> (start: Date, resetsAt: Date?)? {
        let resolvedAccount = accountID ?? effectiveViewingAccountID(for: .agy)
        guard let reading = agyReading(forAccount: resolvedAccount, routedOnly: true), !reading.groups.isEmpty else { return nil }
        let duration: TimeInterval = period == .fiveHours ? 5 * 60 * 60 : 7 * 24 * 60 * 60
        let targetWindow = period == .fiveHours ? "5h" : "weekly"
        let resetsAt = reading.groups
            .flatMap(\.buckets)
            .filter { $0.window == targetWindow }
            .compactMap(\.resetsAt)
            .filter { $0 > now }
            .min()
        if let resetsAt {
            let start = resetsAt.addingTimeInterval(-duration)
            if start <= now { return (start, resetsAt) }
        }
        return (now.addingTimeInterval(-duration), resetsAt)
    }

    func agyRoutedCycleNote(
        period: StatusQuotaPeriod,
        bucket: AntigravityQuotaGroup.Bucket?,
        accountID: String? = nil
    ) -> String? {
        let resolvedAccount = accountID ?? effectiveViewingAccountID(for: .agy)
        let key = CycleKey(provider: .agy, accountID: resolvedAccount, period: period)
        guard let usage = agyRoutedCycleUsages[key] else { return nil }
        if bucket?.isActive == true,
           let rem = bucket?.remainingPercent {
            let usedPct = max(0, min(100, 100 - rem))
            if usedPct >= 2.0, usedPct < 99.5, usage.usd > 0.01 {
                let implied = usage.usd / (usedPct / 100.0)
                return "\(QuotaFormatters.usd(usage.usd)) / ~\(QuotaFormatters.usd(implied))"
            }
        }
        return "已用 \(QuotaFormatters.usd(usage.usd))"
    }

    func loadCycleUsagesForSelectedProvider(force: Bool) {
        let provider = selectedTabProvider
        let accountID = effectiveViewingAccountID(for: provider)
        let filter = costAccountFilter(for: provider, accountID: accountID, forceSingleAccount: true)
        let now = Date()
        let fiveBounds = cycleWindowBounds(for: provider, period: .fiveHours, accountID: accountID, now: now)
        let weekBounds = cycleWindowBounds(for: provider, period: .weekly, accountID: accountID, now: now)
        let routedFiveBounds = provider == .agy ? agyRoutedCycleBounds(period: .fiveHours, accountID: accountID, now: now) : nil
        let routedWeekBounds = provider == .agy ? agyRoutedCycleBounds(period: .weekly, accountID: accountID, now: now) : nil
        guard fiveBounds != nil || weekBounds != nil || routedFiveBounds != nil || routedWeekBounds != nil else { return }

        activeCycleTask?.cancel()
        activeCycleTask = Task { [weak self, costScanner] in
            if let fiveBounds {
                if let usage = try? await costScanner.scanWindow(
                    provider.costProvider, start: fiveBounds.start, end: now, ttl: 60, force: force, accountFilter: filter
                ), !Task.isCancelled {
                    self?.cycleUsages[CycleKey(provider: provider, accountID: accountID, period: .fiveHours)] = usage
                }
            }
            guard !Task.isCancelled else { return }
            if let weekBounds {
                if let usage = try? await costScanner.scanWindow(
                    provider.costProvider, start: weekBounds.start, end: now, ttl: 60, force: force, accountFilter: filter
                ), !Task.isCancelled {
                    self?.cycleUsages[CycleKey(provider: provider, accountID: accountID, period: .weekly)] = usage
                }
            }
            guard !Task.isCancelled else { return }
            if let routedFiveBounds {
                if let usage = try? await costScanner.scanWindow(
                    .antigravity, start: routedFiveBounds.start, end: now, ttl: 60, force: force, routedOnly: true, accountFilter: filter
                ), !Task.isCancelled {
                    self?.agyRoutedCycleUsages[CycleKey(provider: .agy, accountID: accountID, period: .fiveHours)] = usage
                }
            }
            guard !Task.isCancelled else { return }
            if let routedWeekBounds {
                if let usage = try? await costScanner.scanWindow(
                    .antigravity, start: routedWeekBounds.start, end: now, ttl: 60, force: force, routedOnly: true, accountFilter: filter
                ), !Task.isCancelled {
                    self?.agyRoutedCycleUsages[CycleKey(provider: .agy, accountID: accountID, period: .weekly)] = usage
                }
            }
        }
    }

    private func persistCycleBudgets() {
        if let data = try? JSONEncoder().encode(cycleBudgets) {
            UserDefaults.standard.set(data, forKey: Self.cycleBudgetsKey)
        }
    }

    // MARK: - Desktop Widget Customization & Custom Harness Plugins

    func setDesktopWidgetSlot(_ selection: DesktopWidgetSlotSelection, at index: Int) {
        guard (0..<4).contains(index) else { return }
        var updated = desktopWidgetSlots
        while updated.count < 4 {
            updated.append(DesktopWidgetSlotSelection.defaultSlots[updated.count])
        }
        updated[index] = selection
        desktopWidgetSlots = updated
    }

    func resetDesktopWidgetSlots() {
        desktopWidgetSlots = DesktopWidgetSlotSelection.defaultSlots
    }

    func resetDesktopWidgetPosition() {
        onDesktopWidgetResetPosition?()
    }

    func slotDisplayTitle(_ selection: DesktopWidgetSlotSelection) -> String {
        switch selection {
        case let .builtin(slot):
            return slot.title
        case let .customHarness(id):
            if let match = customHarnesses.first(where: { $0.id == id }) {
                return "\(match.name)（外部接入）"
            }
            return "外部接入：\(id)"
        case let .accountSlot(providerRaw, accountID, metric):
            let provider = UsageProvider(rawValue: providerRaw)
            let pTitle = provider?.shortTitle ?? providerRaw
            let label = provider.map { accountShortLabel(accountID, for: $0) } ?? String(accountID.prefix(6))
            return "\(pTitle) [\(label)] · \(metric.title)"
        }
    }

    func slotShortTag(_ selection: DesktopWidgetSlotSelection) -> String {
        switch selection {
        case let .builtin(slot):
            return slot.shortTag
        case let .customHarness(id):
            return customHarnesses.first(where: { $0.id == id })?.displayShortName ?? id
        case let .accountSlot(providerRaw, accountID, metric):
            let provider = UsageProvider(rawValue: providerRaw)
            let tag = provider.map { accountWidgetTag(accountID, for: $0) } ?? String(accountID.prefix(4))
            return metric == .weekly ? tag : "\(tag)·\(metric.shortSuffix)"
        }
    }

    /// All per-account widget slot options across recognized providers (shown when >= 2 accounts exist or any account is known).
    func availableAccountWidgetSlots() -> [DesktopWidgetSlotSelection] {
        var list: [DesktopWidgetSlotSelection] = []
        for provider in [UsageProvider.codex, .agy, .claude] {
            let accounts = orderedAccounts(for: provider)
            guard accounts.count >= 2 else { continue }
            for profile in accounts {
                list.append(.accountSlot(providerRaw: provider.rawValue, accountID: profile.id, metric: .weekly))
                list.append(.accountSlot(providerRaw: provider.rawValue, accountID: profile.id, metric: .fiveHours))
            }
        }
        return list
    }

    func refreshCustomHarnesses() {
        Task.detached(priority: .utility) {
            let loaded = CustomHarnessLoader.loadAll()
            await MainActor.run { [weak self] in
                guard let self, self.customHarnesses != loaded else { return }
                self.customHarnesses = loaded
            }
        }
    }

    func openCustomHarnessesFolder() {
        let dir = CustomHarnessLoader.harnessesDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.isEmpty ?? true {
            _ = try? CustomHarnessLoader.writeExampleTemplate(into: dir)
        }
        NSWorkspace.shared.open(dir)
        refreshCustomHarnesses()
    }

    // MARK: - Reminder Alarm Clock Manager

    var nearestUpcomingAlarm: (alarm: ReminderAlarm, fireDate: Date)? {
        let now = Date()
        return reminderAlarms
            .compactMap { alarm -> (ReminderAlarm, Date)? in
                guard let fireDate = alarm.nextFireDate(after: now) else { return nil }
                return (alarm, fireDate)
            }
            .min { $0.1 < $1.1 }
    }

    func upsertAlarm(_ alarm: ReminderAlarm) {
        var clean = alarm
        clean.title = clean.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.title.isEmpty { clean.title = "定时提醒" }
        clean.lastTriggeredKey = nil

        if let idx = reminderAlarms.firstIndex(where: { $0.id == clean.id }) {
            reminderAlarms[idx] = clean
        } else {
            reminderAlarms.append(clean)
        }
        sortAndPersistAlarms()
        evaluateDueAlarmsAndScheduleNext()
    }

    func toggleAlarm(id: UUID) {
        guard let idx = reminderAlarms.firstIndex(where: { $0.id == id }) else { return }
        reminderAlarms[idx].isEnabled.toggle()
        if reminderAlarms[idx].isEnabled && reminderAlarms[idx].repeatRule == .once {
            reminderAlarms[idx].lastTriggeredKey = nil
        }
        sortAndPersistAlarms()
        evaluateDueAlarmsAndScheduleNext()
    }

    func deleteAlarm(id: UUID) {
        reminderAlarms.removeAll { $0.id == id }
        sortAndPersistAlarms()
        evaluateDueAlarmsAndScheduleNext()
    }

    func sendTestAlarmNotification(_ alarm: ReminderAlarm) {
        Task { [weak self] in
            let outcome = await AlarmNotifier.shared.sendAlarmNotification(alarm: alarm, now: Date(), isTest: true)
            self?.alarmDeliveryNotice = outcome.statusText
        }
    }

    private func sortAndPersistAlarms() {
        let now = Date()
        reminderAlarms.sort { lhs, rhs in
            if lhs.isEnabled != rhs.isEnabled { return lhs.isEnabled && !rhs.isEnabled }
            let ld = lhs.nextFireDate(after: now) ?? lhs.targetDate
            let rd = rhs.nextFireDate(after: now) ?? rhs.targetDate
            return ld < rd
        }
        if let data = try? JSONEncoder().encode(reminderAlarms) {
            UserDefaults.standard.set(data, forKey: Self.reminderAlarmsKey)
        }
    }

    private func evaluateDueAlarmsAndScheduleNext(now: Date = Date()) {
        guard !isTerminating else { return }

        var changed = false
        var dueAlarms: [ReminderAlarm] = []
        for idx in reminderAlarms.indices {
            if let key = reminderAlarms[idx].dueTriggerKey(at: now) {
                reminderAlarms[idx].lastTriggeredKey = key
                if reminderAlarms[idx].repeatRule == .once {
                    reminderAlarms[idx].isEnabled = false
                }
                dueAlarms.append(reminderAlarms[idx])
                changed = true
            }
        }
        if changed {
            sortAndPersistAlarms()
        }

        for alarm in dueAlarms {
            logger.info("alarm firing: title=\(alarm.title, privacy: .public) rule=\(alarm.repeatRule.rawValue, privacy: .public)")
            Task { [weak self] in
                let outcome = await AlarmNotifier.shared.sendAlarmNotification(alarm: alarm, now: now, isTest: false)
                self?.alarmDeliveryNotice = outcome.statusText
            }
        }

        nextAlarmTimer?.invalidate()
        nextAlarmTimer = nil
        guard let next = nearestUpcomingAlarm else { return }
        let fireAt = max(next.fireDate, now.addingTimeInterval(1))
        let timer = Timer(fireAt: fireAt, interval: 0, target: self, selector: #selector(handleScheduledAlarmTimer), userInfo: nil, repeats: false)
        timer.tolerance = 1.0
        RunLoop.main.add(timer, forMode: .common)
        nextAlarmTimer = timer
    }

    @objc private func handleScheduledAlarmTimer() {
        evaluateDueAlarmsAndScheduleNext()
    }

    // MARK: - Persistence Helpers

    private func persistCodexSnapshot(_ snapshot: QuotaSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.codexCacheKey)
        }
    }

    private func persistCodexSnapshotsByAccount() {
        if let data = try? JSONEncoder().encode(codexSnapshotsByAccount) {
            UserDefaults.standard.set(data, forKey: Self.codexByAccountCacheKey)
        }
    }

    private func persistClaudeSnapshot(_ snapshot: ClaudeDesktopUsageSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.claudeCacheKey)
        }
    }

    private func persistClaudeSnapshotsByAccount() {
        if let data = try? JSONEncoder().encode(claudeSnapshotsByAccount) {
            UserDefaults.standard.set(data, forKey: Self.claudeByAccountCacheKey)
        }
    }

    private func persistAccountProfiles() {
        var raw: [String: [AccountProfile]] = [:]
        for (provider, list) in accountProfiles {
            raw[provider.rawValue] = list
        }
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: Self.accountProfilesKey)
        }
    }

    private func persistAccountSwitchTimelines() {
        var raw: [String: [AccountSwitchEvent]] = [:]
        for (provider, list) in accountSwitchTimelines {
            raw[provider.rawValue] = list
        }
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: Self.accountSwitchTimelinesKey)
        }
    }

    private func persistAccountResetMemories() {
        if let data = try? JSONEncoder().encode(accountResetMemories) {
            UserDefaults.standard.set(data, forKey: Self.accountResetMemoriesKey)
        }
    }

    private func publishClaudeBillingAsync(_ snapshot: ClaudeDesktopUsageSnapshot) {
        Task.detached(priority: .background) {
            struct BillingSnapshot: Encodable {
                let checkedAt: Date
                let extraUsage: ClaudeDesktopUsageSnapshot.ExtraUsage?
            }
            let directory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".codex-usage/provider-billing", isDirectory: true)
            let file = directory.appendingPathComponent("claude.json")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            if let data = try? encoder.encode(BillingSnapshot(checkedAt: snapshot.observedAt, extraUsage: snapshot.extraUsage)) {
                try? data.write(to: file, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        }
    }

    // MARK: - Menu Bar Render State Builder

    func buildMenuBarState(now: Date = Date()) -> MenuBarRenderState {
        let provider = effectiveStatusProvider
        let period = selectedStatusPeriod

        switch provider {
        case .codex:
            let activeCodexID = activeAccountID(for: .codex)
            if let snap = codexSnapshot(forAccount: activeCodexID) {
                let fiveActive = snap.isFiveHourActive(at: now)
                let weekActive = snap.isWeeklyActive(at: now)
                let fiveRem = fiveActive ? snap.fiveHourRemainingPercent.map { $0 / 100.0 } : nil
                let weekRem = weekActive ? snap.weeklyRemainingPercent.map { $0 / 100.0 } : nil
                let selectedRem = period == .fiveHours ? (fiveRem ?? weekRem) : (weekRem ?? fiveRem)
                let stale = codexError != nil || now.timeIntervalSince(snap.observedAt) > 20 * 60
                let text = selectedRem.map { QuotaFormatters.compactPercentNumber($0 * 100) } ?? "—"

                let acctTag = activeCodexID.map { " · \(accountShortLabel($0, for: .codex))" } ?? ""
                var tooltipParts = ["Codex\(acctTag) (\(snap.source.label) · \(QuotaFormatters.relativeAge(since: snap.observedAt, now: now)))"]
                if let f = snap.fiveHourRemainingPercent, fiveActive {
                    let r = snap.fiveHourResetsAt.map { " · \(QuotaFormatters.countdown(until: $0, now: now))后重置" } ?? ""
                    tooltipParts.append("5 小时剩余 \(QuotaFormatters.percent(f))\(r)")
                }
                if let w = snap.weeklyRemainingPercent, weekActive {
                    let r = snap.weeklyResetsAt.map { " · \(QuotaFormatters.countdown(until: $0, now: now))后重置" } ?? ""
                    tooltipParts.append("每周剩余 \(QuotaFormatters.percent(w))\(r)")
                }
                if let err = codexError { tooltipParts.append("上次刷新失败：\(err)") }

                return MenuBarRenderState(
                    style: menuBarStyle,
                    fiveHourRemaining: fiveRem,
                    weeklyRemaining: weekRem,
                    fiveHourFill: fiveRem,
                    weeklyFill: weekRem,
                    percentText: text,
                    isStale: stale,
                    isLoading: isRefreshingCodex,
                    accessibilityLabel: "Codex \(period.title)剩余 \(text)",
                    tooltip: tooltipParts.joined(separator: "\n")
                )
            }
            return MenuBarRenderState(
                style: menuBarStyle,
                fiveHourRemaining: nil,
                weeklyRemaining: nil,
                fiveHourFill: nil,
                weeklyFill: nil,
                percentText: isRefreshingCodex ? "…" : "—",
                isStale: true,
                isLoading: isRefreshingCodex,
                accessibilityLabel: "Codex 额度暂无数据",
                tooltip: codexError.map { "Codex · \($0)" } ?? "正在读取 Codex 额度…"
            )

        case .claude:
            let activeClaudeID = activeAccountID(for: .claude)
            if let snap = claudeSnapshot(forAccount: activeClaudeID) {
                let fiveWin = snap.allModels(.fiveHours, at: now)
                let weekWin = snap.allModels(.weekly, at: now)
                let fiveRem = fiveWin.map { $0.remainingPercent / 100.0 }
                let weekRem = weekWin.map { $0.remainingPercent / 100.0 }
                let fiveFill = fiveWin.map { (claudeShowUsed ? $0.usedPercent : $0.remainingPercent) / 100.0 }
                let weekFill = weekWin.map { (claudeShowUsed ? $0.usedPercent : $0.remainingPercent) / 100.0 }
                let selectedWin = period == .fiveHours ? (fiveWin ?? weekWin) : (weekWin ?? fiveWin)
                let selectedPct = selectedWin.map { claudeShowUsed ? $0.usedPercent : $0.remainingPercent }
                let text = selectedPct.map { QuotaFormatters.compactPercentNumber($0) } ?? "—"
                let stale = claudeError != nil || now.timeIntervalSince(snap.observedAt) > 15 * 60

                let acctTag = activeClaudeID.map { " · \(accountShortLabel($0, for: .claude))" } ?? ""
                var tooltipParts = ["Claude\(acctTag) (\(snap.source.label) · \(QuotaFormatters.relativeAge(since: snap.observedAt, now: now)))"]
                if let fiveWin {
                    let v = claudeShowUsed ? "已用 \(QuotaFormatters.percent(fiveWin.usedPercent))" : "剩余 \(QuotaFormatters.percent(fiveWin.remainingPercent))"
                    tooltipParts.append("5 小时 \(v)")
                }
                if let weekWin {
                    let v = claudeShowUsed ? "已用 \(QuotaFormatters.percent(weekWin.usedPercent))" : "剩余 \(QuotaFormatters.percent(weekWin.remainingPercent))"
                    tooltipParts.append("每周 \(v)")
                }
                if let err = claudeError { tooltipParts.append("上次刷新失败：\(err)") }

                return MenuBarRenderState(
                    style: menuBarStyle,
                    fiveHourRemaining: fiveRem,
                    weeklyRemaining: weekRem,
                    fiveHourFill: fiveFill,
                    weeklyFill: weekFill,
                    percentText: text,
                    isStale: stale,
                    isLoading: isRefreshingClaude,
                    accessibilityLabel: "Claude \(period.title)\(claudeShowUsed ? "已用" : "剩余") \(text)",
                    tooltip: tooltipParts.joined(separator: "\n")
                )
            }
            return MenuBarRenderState(
                style: menuBarStyle,
                fiveHourRemaining: nil,
                weeklyRemaining: nil,
                fiveHourFill: nil,
                weeklyFill: nil,
                percentText: isRefreshingClaude ? "…" : "—",
                isStale: true,
                isLoading: isRefreshingClaude,
                accessibilityLabel: "Claude 额度暂无数据",
                tooltip: claudeError.map { "Claude · \($0)" } ?? "Claude 额度待读取"
            )

        case .agy:
            let activeAGYID = activeAccountID(for: .agy)
            if let reading = agyReading(forAccount: activeAGYID, routedOnly: false) {
                let fiveMin = reading.groups.flatMap(\.activeBuckets)
                    .filter { $0.window == "5h" && reading.isValid($0, now: now) }
                    .compactMap(\.remainingPercent).min()
                let weekMin = reading.groups.flatMap(\.activeBuckets)
                    .filter { $0.window == "weekly" && reading.isValid($0, now: now) }
                    .compactMap(\.remainingPercent).min()
                let fiveRem = fiveMin.map { $0 / 100.0 }
                let weekRem = weekMin.map { $0 / 100.0 }
                let selectedRem = period == .fiveHours ? (fiveRem ?? weekRem) : (weekRem ?? fiveRem)
                let text = selectedRem.map { QuotaFormatters.compactPercentNumber($0 * 100) } ?? "—"
                let stale = agyError != nil || now.timeIntervalSince(reading.checkedAt) > 30 * 60

                let acctTag = (reading.accountID ?? activeAGYID).map { " · \(accountShortLabel($0, for: .agy))" } ?? ""
                var tooltipParts = ["Antigravity\(acctTag) (\(reading.source) · \(QuotaFormatters.relativeAge(since: reading.checkedAt, now: now)))"]
                if let f = fiveMin { tooltipParts.append("Gemini 5 小时剩余 \(QuotaFormatters.percent(f))") }
                if let w = weekMin { tooltipParts.append("Gemini 每周剩余 \(QuotaFormatters.percent(w))") }
                if let err = agyError { tooltipParts.append("刷新失败：\(err)") }

                return MenuBarRenderState(
                    style: menuBarStyle,
                    fiveHourRemaining: fiveRem,
                    weeklyRemaining: weekRem,
                    fiveHourFill: fiveRem,
                    weeklyFill: weekRem,
                    percentText: text,
                    isStale: stale,
                    isLoading: isRefreshingAGY,
                    accessibilityLabel: "Antigravity \(period.title)剩余 \(text)",
                    tooltip: tooltipParts.joined(separator: "\n")
                )
            }
            return MenuBarRenderState(
                style: menuBarStyle,
                fiveHourRemaining: nil,
                weeklyRemaining: nil,
                fiveHourFill: nil,
                weeklyFill: nil,
                percentText: isRefreshingAGY ? "…" : "—",
                isStale: true,
                isLoading: isRefreshingAGY,
                accessibilityLabel: "Antigravity 额度暂无数据",
                tooltip: agyError.map { "Antigravity · \($0)" } ?? "点击菜单栏刷新 Antigravity 额度"
            )
        }
    }

    func notifyMenuBarChanged() {
        let next = buildMenuBarState()
        guard next != lastMenuBarState else { return }
        lastMenuBarState = next
        onMenuBarStateChange?(next)
    }
}
