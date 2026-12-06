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
        case .cliPreferred: "自动（桌面/CLI 本地优先）"
        case .desktop: "运行中桌面版"
        case .command: "CLI 命令"
        }
    }
}

struct AntigravityCache: Codable {
    struct Reading: Codable, Equatable {
        let groups: [AntigravityQuotaGroup]
        let checkedAt: Date
        let source: String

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
        return .init(groups: groups, checkedAt: quotaCheckedAt, source: quotaSource ?? "上次查询")
    }

    func freshestReading() -> Reading? {
        let desk = desktopQuota
        let cli = reading(desktop: false)
        switch (desk, cli) {
        case let (d?, c?): return d.checkedAt >= c.checkedAt ? d : c
        case let (d?, nil): return d
        case let (nil, c?): return c
        case (nil, nil): return nil
        }
    }

    mutating func record(_ groups: [AntigravityQuotaGroup], source: String, desktop: Bool) {
        let now = Date()
        if desktop {
            desktopQuota = Reading(groups: groups, checkedAt: now, source: source)
        } else {
            self.groups = groups
            quotaCheckedAt = now
            quotaSource = source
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
    private static let claudeCacheKey = "claudeQuotaCacheV1"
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
    }

    struct CycleKey: Hashable {
        let provider: UsageProvider
        let period: StatusQuotaPeriod

        var storageID: String { "\(provider.rawValue)_\(period.rawValue)" }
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

    // MARK: - Snapshots & UI State
    @Published private(set) var codexSnapshot: QuotaSnapshot?
    @Published private(set) var claudeSnapshot: ClaudeDesktopUsageSnapshot?
    @Published private(set) var antigravityCache: AntigravityCache

    @Published private(set) var codexError: String?
    @Published private(set) var claudeError: String?
    @Published private(set) var agyError: String?
    @Published private(set) var claudeNeedsAuthorization = false

    @Published private(set) var isRefreshingCodex = false
    @Published private(set) var isRefreshingClaude = false
    @Published private(set) var isRefreshingAGY = false

    // Strictly on-demand usage & cost analytics keyed by (provider, range)
    @Published private(set) var costSummaries: [CostCacheKey: ProviderCostSummary] = [:]
    @Published private(set) var loadingCostKey: CostCacheKey?

    // Per-quota-cycle local spend & user budget configurations
    @Published private(set) var cycleUsages: [CycleKey: CycleWindowUsage] = [:]
    @Published private(set) var agyRoutedCycleUsages: [StatusQuotaPeriod: CycleWindowUsage] = [:]
    @Published private(set) var cycleBudgets: [String: CycleBudgetConfig] = [:]

    // User-configurable reminder alarms
    @Published private(set) var reminderAlarms: [ReminderAlarm] = []
    @Published private(set) var alarmDeliveryNotice: String?

    // User-connected external AI models / CLI harnesses (~/.config/ai-quota-bar/harnesses/*.json)
    @Published private(set) var customHarnesses: [CustomHarnessSnapshot] = []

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

    private var codexRefreshState = QuotaRefreshState(refreshInterval: 5 * 60)
    private var claudeRefreshState = QuotaRefreshState(refreshInterval: 5 * 60)
    private var lastAGYAutoFetchAt: Date?
    private var lastClaudeManualAttemptAt: Date?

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

        antigravityCache = AntigravityCache.load()
        if let data = defaults.data(forKey: Self.codexCacheKey) {
            codexSnapshot = try? JSONDecoder().decode(QuotaSnapshot.self, from: data)
        }
        if let data = defaults.data(forKey: Self.claudeCacheKey) {
            claudeSnapshot = try? JSONDecoder().decode(ClaudeDesktopUsageSnapshot.self, from: data)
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
        Task { [weak self] in
            await self?.hydrateLocalCodexBaseline()
            self?.refreshActiveMenuBarProvider(force: false)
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
            self?.refreshActiveMenuBarProvider(force: true)
            self?.evaluateDueAlarmsAndScheduleNext()
        }
    }

    // MARK: - Popover Open / Close (Strictly On-Demand Computation)

    func popoverDidOpen() {
        isPopoverOpen = true
        dashboardNotice = nil
        alarmDeliveryNotice = nil
        selectedTabProvider = effectiveStatusProvider
        refreshCustomHarnesses()
        loadSelectedCostOnDemand(force: false)
        loadCycleUsagesForSelectedProvider(force: false)

        Task { [weak self] in
            await self?.hydrateLocalCodexBaseline()
            self?.refreshCodex(force: false)
            self?.refreshClaude(manual: false, live: false)
            self?.refreshAGYAutoIfRunning(force: false)
        }
    }

    func popoverDidClose() {
        isPopoverOpen = false
        cancelCostScan()
    }

    func selectTab(_ provider: UsageProvider) {
        guard selectedTabProvider != provider else { return }
        selectedTabProvider = provider
        loadSelectedCostOnDemand(force: false)
        loadCycleUsagesForSelectedProvider(force: false)
    }

    func selectUsageRange(_ range: UsageTimeRange) {
        guard selectedUsageRange != range else { return }
        selectedUsageRange = range
        loadSelectedCostOnDemand(force: false)
    }

    func currentCostSummary(for provider: UsageProvider, range: UsageTimeRange) -> ProviderCostSummary? {
        costSummaries[CostCacheKey(provider: provider.costProvider, range: range)]
    }

    var isLoadingCurrentCost: Bool {
        loadingCostKey == CostCacheKey(provider: selectedTabProvider.costProvider, range: selectedUsageRange)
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

    var hasLocalUsageDashboard: Bool {
        true
    }

    private var rawAGYReading: AntigravityCache.Reading? {
        switch agyMethod {
        case .desktop:
            antigravityCache.reading(desktop: true) ?? antigravityCache.reading(desktop: false)
        case .command:
            antigravityCache.reading(desktop: false) ?? antigravityCache.reading(desktop: true)
        case .cliPreferred:
            antigravityCache.freshestReading()
        }
    }

    /// Native AGY model groups only (e.g. "Gemini Models") used for menu bar, widget, cycle budget, and headline totals.
    var currentAGYReading: AntigravityCache.Reading? {
        guard let raw = rawAGYReading else { return nil }
        let nativeGroups = AntigravityQuotaGroup.nativeGroupsOnly(raw.groups)
        guard !nativeGroups.isEmpty else { return nil }
        return AntigravityCache.Reading(groups: nativeGroups, checkedAt: raw.checkedAt, source: raw.source)
    }

    /// Third-party routed AGY model groups (e.g. "Claude and GPT models") displayed separately in AGY detail views only.
    var currentAGYRoutedReading: AntigravityCache.Reading? {
        guard let raw = rawAGYReading else { return nil }
        let routedGroups = AntigravityQuotaGroup.routedGroupsOnly(raw.groups)
        guard !routedGroups.isEmpty else { return nil }
        return AntigravityCache.Reading(groups: routedGroups, checkedAt: raw.checkedAt, source: raw.source)
    }

    var isRefreshingCurrentTab: Bool {
        switch selectedTabProvider {
        case .codex: isRefreshingCodex
        case .claude: isRefreshingClaude
        case .agy: isRefreshingAGY
        }
    }

    func headlinePercent(for provider: UsageProvider, now: Date = Date()) -> Double? {
        let period = selectedStatusPeriod
        switch provider {
        case .codex:
            guard let snap = codexSnapshot else { return nil }
            let five = snap.isFiveHourActive(at: now) ? snap.fiveHourRemainingPercent : nil
            let week = snap.isWeeklyActive(at: now) ? snap.weeklyRemainingPercent : nil
            return period == .fiveHours ? (five ?? week) : (week ?? five)
        case .claude:
            guard let snap = claudeSnapshot else { return nil }
            let five = snap.allModels(.fiveHours, at: now)
            let week = snap.allModels(.weekly, at: now)
            let target = period == .fiveHours ? (five ?? week) : (week ?? five)
            return target.map { claudeShowUsed ? $0.usedPercent : $0.remainingPercent }
        case .agy:
            guard let reading = currentAGYReading else { return nil }
            let five = reading.groups.flatMap(\.activeBuckets)
                .filter { $0.window == "5h" && reading.isValid($0, now: now) }
                .compactMap(\.remainingPercent).min()
            let week = reading.groups.flatMap(\.activeBuckets)
                .filter { $0.window == "weekly" && reading.isValid($0, now: now) }
                .compactMap(\.remainingPercent).min()
            return period == .fiveHours ? (five ?? week) : (week ?? five)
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
        if isPopoverOpen {
            refreshCodex(force: false)
            refreshClaude(manual: false, live: false)
            refreshAGYAutoIfRunning(force: false)
        } else {
            refreshActiveMenuBarProvider(force: false)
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

    // MARK: - Codex Refresh

    private func hydrateLocalCodexBaseline() async {
        let local = await Task.detached(priority: .utility) {
            CodexQuotaClient.readLocalSessionSnapshot()
        }.value
        guard let local else { return }
        if codexSnapshot == nil || local.observedAt > codexSnapshot!.observedAt {
            codexSnapshot = local
            persistCodexSnapshot(local)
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

        if codexMethod == .localOnly {
            isRefreshingCodex = true
            codexTask = Task { [weak self] in
                defer {
                    self?.codexTask = nil
                    self?.isRefreshingCodex = false
                }
                let local = await Task.detached(priority: .utility) {
                    CodexQuotaClient.readLocalSessionSnapshot()
                }.value
                guard !Task.isCancelled else { return }
                if let local {
                    self?.codexSnapshot = local
                    self?.codexError = nil
                    self?.persistCodexSnapshot(local)
                } else if self?.codexSnapshot == nil {
                    self?.codexError = "未找到本机 Codex 日志"
                }
                self?.notifyMenuBarChanged()
            }
            return
        }

        let needsResetRefresh = codexSnapshot.map {
            ($0.fiveHourResetsAt.map { $0 <= now } ?? false) || ($0.weeklyResetsAt.map { $0 <= now } ?? false)
        } ?? true

        if !force && !needsResetRefresh && !codexRefreshState.shouldRefresh(now: now) { return }
        if !force, let snap = codexSnapshot, snap.source != .localSession,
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
                self?.codexSnapshot = snapshot
                self?.codexError = nil
                self?.codexRefreshState.recordSuccess(value: snapshot.displayValue)
                self?.persistCodexSnapshot(snapshot)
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
                let local = await Task.detached(priority: .utility) {
                    CodexQuotaClient.readLocalSessionSnapshot()
                }.value
                if let local, self?.codexSnapshot == nil || local.observedAt > (self?.codexSnapshot?.observedAt ?? .distantPast) {
                    self?.codexSnapshot = local
                    self?.persistCodexSnapshot(local)
                }
                self?.codexError = error.localizedDescription
                self?.codexRefreshState.recordFailure()
                self?.notifyMenuBarChanged()
            }
        }
    }

    // MARK: - Claude Refresh

    func refreshClaude(manual: Bool, live: Bool, allowKeychainInteraction: Bool = false) {
        guard !isTerminating, claudeTask == nil else { return }
        let now = Date()
        if manual {
            if !allowKeychainInteraction, let last = lastClaudeManualAttemptAt, now.timeIntervalSince(last) < 10 {
                return
            }
        } else {
            if !claudeRefreshState.shouldRefresh(now: now) { return }
            if let snap = claudeSnapshot, now.timeIntervalSince(snap.observedAt) < 180 { return }
        }

        let preferCache = claudeMethod == .preferred && !live
        let previousObserved = live ? nil : claudeSnapshot?.observedAt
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
                let changed = self?.claudeSnapshot != snapshot
                self?.claudeSnapshot = snapshot
                self?.claudeError = nil
                self?.claudeNeedsAuthorization = false
                self?.claudeRefreshState.recordSuccess(now: snapshot.observedAt)
                self?.persistClaudeSnapshot(snapshot)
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

    // MARK: - Antigravity Refresh (Fast Local Desktop / CLI RPC First, No Credits)

    private func refreshAGYAutoIfRunning(force: Bool = false) {
        guard !isTerminating, agyTask == nil, showsAntigravity else { return }
        if agyMethod == .command && !force { return }
        let now = Date()
        if !force, let last = lastAGYAutoFetchAt, now.timeIntervalSince(last) < 120 { return }
        let desktopRunning = Self.isAGYDesktopRunning
        guard desktopRunning || agyClient.isAvailable else { return }

        lastAGYAutoFetchAt = now
        isRefreshingAGY = true
        agyTask = Task { [weak self, agyClient] in
            defer {
                self?.agyTask = nil
                self?.isRefreshingAGY = false
            }
            do {
                let groups: [AntigravityQuotaGroup]
                let source: String
                let isDesktopTarget: Bool
                if desktopRunning, let desktopGroups = try? await agyClient.fetchRunningQuota(desktop: true) {
                    groups = desktopGroups
                    source = "桌面实时"
                    isDesktopTarget = true
                } else {
                    groups = try await agyClient.fetchRunningQuota(desktop: false)
                    source = "CLI 本地"
                    isDesktopTarget = false
                }
                guard !Task.isCancelled else { return }
                self?.antigravityCache.record(groups, source: source, desktop: isDesktopTarget)
                self?.antigravityCache.save()
                self?.agyError = nil
                self?.notifyMenuBarChanged()
                if self?.isPopoverOpen == true, self?.selectedTabProvider == .agy {
                    self?.loadCycleUsagesForSelectedProvider(force: false)
                    if self?.selectedUsageRange == .currentCycle {
                        self?.loadSelectedCostOnDemand(force: false)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if self?.currentAGYReading == nil {
                    self?.agyError = error.localizedDescription
                }
                self?.notifyMenuBarChanged()
            }
        }
    }

    func refreshAGYManual() {
        guard !isTerminating, agyTask == nil, showsAntigravity else { return }
        let method = agyMethod
        isRefreshingAGY = true
        agyError = nil

        agyTask = Task { [weak self, agyClient] in
            defer {
                self?.agyTask = nil
                self?.isRefreshingAGY = false
            }
            do {
                let groups: [AntigravityQuotaGroup]
                let source: String
                let desktop: Bool
                switch method {
                case .desktop:
                    groups = try await agyClient.fetchRunningQuota(desktop: true)
                    source = "桌面实时"
                    desktop = true
                case .cliPreferred:
                    if let desk = try? await agyClient.fetchRunningQuota(desktop: true) {
                        groups = desk
                        source = "桌面实时"
                        desktop = true
                    } else if let local = try? await agyClient.fetchRunningQuota(desktop: false) {
                        groups = local
                        source = "CLI 本地"
                        desktop = false
                    } else {
                        groups = try await agyClient.fetch()
                        source = "CLI 查询"
                        desktop = false
                    }
                case .command:
                    groups = try await agyClient.fetch()
                    source = "CLI 查询"
                    desktop = false
                }
                guard !Task.isCancelled else { return }
                self?.antigravityCache.record(groups, source: source, desktop: desktop)
                self?.antigravityCache.save()
                self?.agyError = nil
                self?.lastAGYAutoFetchAt = Date()
                self?.notifyMenuBarChanged()
                if self?.isPopoverOpen == true, self?.selectedTabProvider == .agy {
                    self?.loadCycleUsagesForSelectedProvider(force: false)
                    if self?.selectedUsageRange == .currentCycle {
                        self?.loadSelectedCostOnDemand(force: false)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.agyError = error.localizedDescription
                self?.notifyMenuBarChanged()
            }
        }
    }

    // MARK: - On-Demand Usage & Cost Analytics (Only Active Provider + Selected Range)

    func currentCycleBounds(for provider: UsageProvider, now: Date = Date()) -> (start: Date, resetsAt: Date, period: StatusQuotaPeriod)? {
        let primary = selectedStatusPeriod
        let fallback: StatusQuotaPeriod = primary == .weekly ? .fiveHours : .weekly
        if let bounds = cycleWindowBounds(for: provider, period: primary, now: now) {
            return (bounds.start, bounds.resetsAt, primary)
        }
        if let bounds = cycleWindowBounds(for: provider, period: fallback, now: now) {
            return (bounds.start, bounds.resetsAt, fallback)
        }
        return nil
    }

    func loadSelectedCostOnDemand(force: Bool) {
        let uiProvider = selectedTabProvider
        let provider = uiProvider.costProvider
        let range = selectedUsageRange
        let key = CostCacheKey(provider: provider, range: range)

        let customStart: Date?
        if range == .currentCycle {
            guard let bounds = currentCycleBounds(for: uiProvider) else {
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
                    force: force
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

    // MARK: - Per-Quota-Cycle Usage & User Budget Calibration

    func cycleBudgetConfig(for provider: UsageProvider, period: StatusQuotaPeriod) -> CycleBudgetConfig {
        cycleBudgets[CycleKey(provider: provider, period: period).storageID] ?? CycleBudgetConfig()
    }

    func updateCycleBudget(
        for provider: UsageProvider,
        period: StatusQuotaPeriod,
        desiredUsedUSD: Double?,
        maxUSD: Double?,
        customStartDate: Date? = nil,
        resetsAt: Date?
    ) {
        let key = CycleKey(provider: provider, period: period)
        let prevStart = cycleBudgetConfig(for: provider, period: period).effectiveCustomStart(for: resetsAt)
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
            costSummaries.removeValue(forKey: CostCacheKey(provider: provider.costProvider, range: .currentCycle))
            if provider == selectedTabProvider {
                loadCycleUsagesForSelectedProvider(force: true)
                if selectedUsageRange == .currentCycle {
                    loadSelectedCostOnDemand(force: true)
                }
            }
        }
    }

    func resetCycleBudget(for provider: UsageProvider, period: StatusQuotaPeriod) {
        let key = CycleKey(provider: provider, period: period)
        let hadCustomStart = cycleBudgets[key.storageID]?.customStartEpoch != nil
        cycleBudgets.removeValue(forKey: key.storageID)
        persistCycleBudgets()
        if hadCustomStart {
            cycleUsages.removeValue(forKey: key)
            costSummaries.removeValue(forKey: CostCacheKey(provider: provider.costProvider, range: .currentCycle))
            if provider == selectedTabProvider {
                loadCycleUsagesForSelectedProvider(force: true)
                if selectedUsageRange == .currentCycle {
                    loadSelectedCostOnDemand(force: true)
                }
            }
        }
    }

    func hasCustomCycleStart(for provider: UsageProvider, now: Date = Date()) -> Bool {
        guard let bounds = currentCycleBounds(for: provider, now: now) else { return false }
        return cycleBudgetConfig(for: provider, period: bounds.period).effectiveCustomStart(for: bounds.resetsAt) != nil
    }

    func cycleWindowBounds(for provider: UsageProvider, period: StatusQuotaPeriod, now: Date = Date()) -> (start: Date, resetsAt: Date)? {
        let duration: TimeInterval = period == .fiveHours ? 5 * 60 * 60 : 7 * 24 * 60 * 60
        let resetsAt: Date?
        switch provider {
        case .codex:
            resetsAt = period == .fiveHours ? codexSnapshot?.fiveHourResetsAt : codexSnapshot?.weeklyResetsAt
        case .claude:
            let p: ClaudeQuotaPeriod = period == .fiveHours ? .fiveHours : .weekly
            resetsAt = claudeSnapshot?.allModelsUnfiltered(p)?.resetsAt
        case .agy:
            let targetWindow = period == .fiveHours ? "5h" : "weekly"
            resetsAt = currentAGYReading?.groups
                .flatMap(\.activeBuckets)
                .filter { $0.window == targetWindow }
                .compactMap(\.resetsAt)
                .filter { $0 > now }
                .min()
        }
        let config = cycleBudgetConfig(for: provider, period: period)
        if let customStart = config.effectiveCustomStart(for: resetsAt), customStart <= now {
            let effectiveReset = resetsAt ?? customStart.addingTimeInterval(duration)
            return (customStart, effectiveReset)
        }
        guard let resetsAt else { return nil }
        let start = resetsAt.addingTimeInterval(-duration)
        guard start <= now else { return nil }
        return (start, resetsAt)
    }

    func cyclePresentation(
        for provider: UsageProvider,
        period: StatusQuotaPeriod,
        usedPercent: Double?,
        resetsAt: Date?,
        now: Date = Date()
    ) -> CycleUsagePresentation {
        let key = CycleKey(provider: provider, period: period)
        let usage = cycleUsages[key]
        let config = cycleBudgetConfig(for: provider, period: period)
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

    func agyRoutedCycleBounds(period: StatusQuotaPeriod, now: Date = Date()) -> (start: Date, resetsAt: Date?)? {
        guard let reading = currentAGYRoutedReading, !reading.groups.isEmpty else { return nil }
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

    func agyRoutedCycleNote(period: StatusQuotaPeriod, bucket: AntigravityQuotaGroup.Bucket?) -> String? {
        guard let usage = agyRoutedCycleUsages[period] else { return nil }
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
        let now = Date()
        let fiveBounds = cycleWindowBounds(for: provider, period: .fiveHours, now: now)
        let weekBounds = cycleWindowBounds(for: provider, period: .weekly, now: now)
        let routedFiveBounds = provider == .agy ? agyRoutedCycleBounds(period: .fiveHours, now: now) : nil
        let routedWeekBounds = provider == .agy ? agyRoutedCycleBounds(period: .weekly, now: now) : nil
        guard fiveBounds != nil || weekBounds != nil || routedFiveBounds != nil || routedWeekBounds != nil else { return }

        activeCycleTask?.cancel()
        activeCycleTask = Task { [weak self, costScanner] in
            if let fiveBounds {
                if let usage = try? await costScanner.scanWindow(
                    provider.costProvider, start: fiveBounds.start, end: now, ttl: 60, force: force
                ), !Task.isCancelled {
                    self?.cycleUsages[CycleKey(provider: provider, period: .fiveHours)] = usage
                }
            }
            guard !Task.isCancelled else { return }
            if let weekBounds {
                if let usage = try? await costScanner.scanWindow(
                    provider.costProvider, start: weekBounds.start, end: now, ttl: 60, force: force
                ), !Task.isCancelled {
                    self?.cycleUsages[CycleKey(provider: provider, period: .weekly)] = usage
                }
            }
            guard !Task.isCancelled else { return }
            if let routedFiveBounds {
                if let usage = try? await costScanner.scanWindow(
                    .antigravity, start: routedFiveBounds.start, end: now, ttl: 60, force: force, routedOnly: true
                ), !Task.isCancelled {
                    self?.agyRoutedCycleUsages[.fiveHours] = usage
                }
            }
            guard !Task.isCancelled else { return }
            if let routedWeekBounds {
                if let usage = try? await costScanner.scanWindow(
                    .antigravity, start: routedWeekBounds.start, end: now, ttl: 60, force: force, routedOnly: true
                ), !Task.isCancelled {
                    self?.agyRoutedCycleUsages[.weekly] = usage
                }
            }
        }
    }

    private func persistCycleBudgets() {
        if let data = try? JSONEncoder().encode(cycleBudgets) {
            UserDefaults.standard.set(data, forKey: Self.cycleBudgetsKey)
        }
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
        // Re-arm when edited so updated times can ring cleanly.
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
            // Re-enabling an already triggered one-shot alarm clears its completion mark.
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

        // Schedule a single-shot timer exclusively for the nearest upcoming alarm (zero periodic polling).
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
        }
    }

    func slotShortTag(_ selection: DesktopWidgetSlotSelection) -> String {
        switch selection {
        case let .builtin(slot):
            return slot.shortTag
        case let .customHarness(id):
            return customHarnesses.first(where: { $0.id == id })?.displayShortName ?? id
        }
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

    // MARK: - Persistence Helpers

    private func persistCodexSnapshot(_ snapshot: QuotaSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.codexCacheKey)
        }
    }

    private func persistClaudeSnapshot(_ snapshot: ClaudeDesktopUsageSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.claudeCacheKey)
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
            if let snap = codexSnapshot {
                let fiveActive = snap.isFiveHourActive(at: now)
                let weekActive = snap.isWeeklyActive(at: now)
                let fiveRem = fiveActive ? snap.fiveHourRemainingPercent.map { $0 / 100.0 } : nil
                let weekRem = weekActive ? snap.weeklyRemainingPercent.map { $0 / 100.0 } : nil
                let selectedRem = period == .fiveHours ? (fiveRem ?? weekRem) : (weekRem ?? fiveRem)
                let stale = codexError != nil || now.timeIntervalSince(snap.observedAt) > 20 * 60
                let text = selectedRem.map { QuotaFormatters.compactPercentNumber($0 * 100) } ?? "—"

                var tooltipParts = ["Codex (\(snap.source.label) · \(QuotaFormatters.relativeAge(since: snap.observedAt, now: now)))"]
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
            if let snap = claudeSnapshot {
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

                var tooltipParts = ["Claude (\(snap.source.label) · \(QuotaFormatters.relativeAge(since: snap.observedAt, now: now)))"]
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
            if let reading = currentAGYReading {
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

                var tooltipParts = ["Antigravity (\(reading.source) · \(QuotaFormatters.relativeAge(since: reading.checkedAt, now: now)))"]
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
