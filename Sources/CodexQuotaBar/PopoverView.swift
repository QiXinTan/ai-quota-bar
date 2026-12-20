import AppKit
import CodexQuotaCore
import SwiftUI

private extension UsageProvider {
    var accent: Color {
        switch self {
        case .codex: Color(red: 0.27, green: 0.57, blue: 0.98)
        case .claude: Color(red: 0.90, green: 0.50, blue: 0.35)
        case .agy: Color(red: 0.58, green: 0.46, blue: 0.98)
        }
    }

    var accentSecondary: Color {
        switch self {
        case .codex: Color(red: 0.36, green: 0.78, blue: 0.98)
        case .claude: Color(red: 0.95, green: 0.67, blue: 0.42)
        case .agy: Color(red: 0.42, green: 0.72, blue: 0.98)
        }
    }
}

enum PopoverInitialPage {
    case main
    case widgetConfig
}

struct PopoverRootView: View {
    @ObservedObject var store: QuotaStore
    let onQuit: () -> Void

    @State private var showingSettings = false
    @State private var showingCycleBudgetEditor = false
    @State private var showingAlarmEditor = false
    @State private var showingWidgetConfig: Bool
    @State private var hoveredBucketIndex: Int?
    @State private var showingRoutedUsageDetails = false
    @State private var renamingAccountID: String?
    @State private var renameDraftText = ""

    init(
        store: QuotaStore,
        initialPage: PopoverInitialPage = .main,
        onQuit: @escaping () -> Void
    ) {
        self.store = store
        self.onQuit = onQuit
        _showingWidgetConfig = State(initialValue: initialPage == .widgetConfig)
    }

    private var activeProvider: UsageProvider { store.selectedTabProvider }

    var body: some View {
        VStack(spacing: 0) {
            if showingSettings {
                settingsHeader
                Divider().opacity(0.35)
                settingsBody
            } else if showingWidgetConfig {
                DesktopWidgetConfigView(
                    store: store,
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showingWidgetConfig = false
                        }
                    }
                )
            } else if showingAlarmEditor {
                ReminderAlarmEditorView(
                    store: store,
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showingAlarmEditor = false
                        }
                    }
                )
            } else if showingCycleBudgetEditor {
                CycleBudgetEditorView(
                    store: store,
                    provider: activeProvider,
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showingCycleBudgetEditor = false
                        }
                    }
                )
            } else {
                mainBody
            }

            Divider().opacity(0.35)
            footerBar
        }
        .frame(width: 368)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: store.selectedTabProvider) { _ in
            hoveredBucketIndex = nil
            renamingAccountID = nil
        }
        .onChange(of: store.selectedUsageRange) { _ in hoveredBucketIndex = nil }
        .onChange(of: store.viewingAccountIDs) { _ in hoveredBucketIndex = nil }
    }

    // MARK: - Main Dashboard Body

    private var mainBody: some View {
        let now = Date()
        return VStack(spacing: 11) {
            // 1. All-3-at-a-glance Provider Switcher Strip
            providerTabStrip(now: now)

            // 2. Active Provider Context Line + Quick Actions
            activeProviderMetaBar(now: now)

            // 2b. Multi-Account Switcher / Identity Pill Bar (shown whenever >=1 account is recognized)
            accountSwitcherBar(for: activeProvider, now: now)

            // 3. Hero Quota Rings
            activeProviderQuotaSection(now: now)

            // 4. Built-In 当前周期 / 今日 / 一周 / 一月 / 全部 Usage & Cost Analytics Card
            usageAnalyticsCard

            // 5. Optional External Models / Harnesses Strip (shown only when configured)
            if !store.customHarnesses.isEmpty {
                customHarnessSection
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private var customHarnessSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("外部模型接入")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(store.customHarnesses.count) 个")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            HStack(spacing: 6) {
                ForEach(store.customHarnesses.prefix(3)) { harness in
                    HStack(spacing: 5) {
                        Image(systemName: harness.effectiveSymbol)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(harness.displayShortName)
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text(
                            harness.primaryRemainingPercent.map { QuotaFormatters.percent($0) }
                                ?? harness.spendUSD.map { QuotaFormatters.usd($0) }
                                ?? "—"
                        )
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .background(cardBackground(cornerRadius: 8))
                    .overlay(cardBorder(cornerRadius: 8))
                }
            }
        }
    }

    // MARK: - 1. 3-Provider Live Overview Strip

    private func providerTabStrip(now: Date) -> some View {
        let providers: [UsageProvider] = store.showsAntigravity ? [.codex, .claude, .agy] : [.codex, .claude]
        return HStack(spacing: 7) {
            ForEach(providers, id: \.self) { provider in
                let isSelected = activeProvider == provider
                let pct = store.headlinePercent(for: provider, now: now)
                let isPinned = store.selectedStatusProvider == provider

                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        store.selectTab(provider)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            BrandIconView(
                                icon: BrandIcon.forProvider(provider),
                                size: 11.5,
                                onDarkSurface: false,
                                opacity: isSelected ? 1.0 : 0.78
                            )
                            Text(provider.shortTitle)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(provider.accent)
                            }
                        }

                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(pct.map { QuotaFormatters.percent($0) } ?? "—")
                                .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.75))
                            Spacer(minLength: 0)
                            Text(store.selectedStatusPeriod.shortTitle)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }

                        // Subtle bottom accent indicator bar
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(0.08))
                                if let pct {
                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: [provider.accent, provider.accentSecondary],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .frame(width: max(3, geo.size.width * CGFloat(max(0, min(1, pct / 100)))))
                                }
                            }
                        }
                        .frame(height: 2.5)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? Color(nsColor: .controlBackgroundColor).opacity(0.72) : Color.primary.opacity(0.035))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isSelected ? provider.accent.opacity(0.55) : Color.primary.opacity(0.07),
                                lineWidth: isSelected ? 1 : 0.5
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 2. Active Provider Meta Bar

    private func activeProviderMetaBar(now: Date) -> some View {
        let isPinned = store.selectedStatusProvider == activeProvider
        let err = activeProviderError
        let viewingID = store.effectiveViewingAccountID(for: activeProvider)
        let profilePlan = store.accountProfile(for: viewingID, provider: activeProvider)?.planType
        let resolvedPlan: String? = {
            switch activeProvider {
            case .codex:
                return (store.codexSnapshot?.planType ?? profilePlan)?.capitalized
            case .claude:
                return profilePlan?.capitalized
            case .agy:
                return store.currentAGYReading?.accountPlan ?? profilePlan
            }
        }()

        return HStack(spacing: 6) {
            Text(activeProvider.title)
                .font(.system(size: 13, weight: .semibold))

            if let resolvedPlan, !resolvedPlan.isEmpty {
                PillTag(text: resolvedPlan, tint: activeProvider.accent)
            }
            if activeProvider == .claude, store.claudeSnapshot?.extraUsage?.enabled == true {
                PillTag(text: "超额已开", tint: activeProvider.accent)
            }

            if let err {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .help("上次刷新失败（保留上次读数）：\(err)")
            }

            Text(activeProviderSourceCaption(now: now))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            Spacer(minLength: 4)

            CompactToolbarIcon(
                systemName: "slider.horizontal.3",
                helpText: "设置 \(activeProvider.shortTitle) 各周期已用与上限金额"
            ) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showingCycleBudgetEditor = true
                }
            }

            CompactToolbarIcon(
                systemName: isPinned ? "pin.fill" : "pin",
                tint: isPinned ? activeProvider.accent : nil,
                helpText: isPinned ? "已固定到菜单栏（点击恢复自动）" : "固定 \(activeProvider.shortTitle) 到菜单栏"
            ) {
                store.pinProviderToMenuBar(activeProvider)
            }

            CompactToolbarIcon(
                systemName: "arrow.clockwise",
                isDimmed: store.isRefreshingCurrentTab,
                helpText: "刷新 \(activeProvider.title) 额度与用量"
            ) {
                store.refreshSelectedProviderManual()
            }

            CompactToolbarIcon(
                systemName: "gearshape",
                helpText: "偏好设置"
            ) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showingSettings = true
                }
            }
        }
        .padding(.horizontal, 2)
    }

    // MARK: - 2b. Multi-Account Switcher & Inline Alias Bar

    @ViewBuilder
    private func accountSwitcherBar(for provider: UsageProvider, now: Date) -> some View {
        let accounts = store.orderedAccounts(for: provider)
        if !accounts.isEmpty {
            let viewingID = store.effectiveViewingAccountID(for: provider)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(accounts) { account in
                                let isViewing = account.id == viewingID
                                let isLive = store.isAccountActive(account.id, for: provider)
                                let surfaceTag = store.accountSurfaceBadge(account.id, for: provider)
                                let shortLabel = account.shortLabel(among: accounts)
                                let proj = store.primaryRemainingProjection(for: provider, accountID: account.id, now: now)
                                let pct = proj.effectiveRemainingPercent

                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        store.selectViewingAccount(account.id, for: provider)
                                        if renamingAccountID != nil && renamingAccountID != account.id {
                                            renamingAccountID = nil
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Circle()
                                            .fill(isLive ? Color.green : Color.secondary.opacity(0.45))
                                            .frame(width: 5.5, height: 5.5)

                                        Text(shortLabel)
                                            .font(.system(size: 10.5, weight: isViewing ? .semibold : .medium))
                                            .foregroundStyle(isViewing ? .primary : .secondary)
                                            .lineLimit(1)

                                        if let surfaceTag {
                                            Text(surfaceTag)
                                                .font(.system(size: 8.5, weight: .semibold))
                                                .foregroundStyle(provider.accent)
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(Capsule().fill(provider.accent.opacity(0.14)))
                                        }

                                        if accounts.count >= 2, let pct {
                                            Text("\(proj.isEstimated ? "~" : "")\(QuotaFormatters.percent(pct))")
                                                .font(.system(size: 9.8, weight: .semibold, design: .rounded).monospacedDigit())
                                                .foregroundStyle(isViewing ? provider.accent : .secondary)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(isViewing ? provider.accent.opacity(0.16) : Color.primary.opacity(0.045))
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                isViewing ? provider.accent.opacity(0.55) : Color.primary.opacity(0.08),
                                                lineWidth: isViewing ? 0.9 : 0.5
                                            )
                                    )
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .help("\(account.fullLabel)\(isLive ? " · 当前活跃" : " · 缓存账号")\n\(proj.detailExplanation)\n（右键可设别名）")
                                .contextMenu {
                                    Button("重命名别名…") {
                                        renameDraftText = account.trimmedAlias ?? ""
                                        withAnimation(.easeOut(duration: 0.14)) {
                                            renamingAccountID = account.id
                                        }
                                    }
                                    if !isLive {
                                        Divider()
                                        Button("移除此缓存账号", role: .destructive) {
                                            store.removeCachedAccount(account.id, for: provider)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if let targetID = viewingID,
                       let currentAccount = accounts.first(where: { $0.id == targetID }) {
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                if renamingAccountID == targetID {
                                    renamingAccountID = nil
                                } else {
                                    renameDraftText = currentAccount.trimmedAlias ?? ""
                                    renamingAccountID = targetID
                                }
                            }
                        } label: {
                            Image(systemName: renamingAccountID == targetID ? "xmark.circle.fill" : "pencil")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(Color.primary.opacity(0.05)))
                        }
                        .buttonStyle(.plain)
                        .help("给账号设置自定义别名（如 主号 / 小号）")
                    }
                }

                if let editID = renamingAccountID,
                   let editing = accounts.first(where: { $0.id == editID }) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            TextField("别名（如 主号 / 小号）", text: $renameDraftText)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .font(.system(size: 11))
                                .onSubmit {
                                    store.setAccountAlias(renameDraftText, for: editID, provider: provider)
                                    renamingAccountID = nil
                                }
                            Button("保存") {
                                store.setAccountAlias(renameDraftText, for: editID, provider: provider)
                                renamingAccountID = nil
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                        }
                        HStack(spacing: 5) {
                            ForEach(["主号", "小号", "工作", "Pro"], id: \.self) { preset in
                                Button(preset) {
                                    store.setAccountAlias(preset, for: editID, provider: provider)
                                    renamingAccountID = nil
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                            }
                            Spacer(minLength: 0)
                            if let email = editing.email {
                                Text(email)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            if !store.isAccountActive(editID, for: provider) {
                                Button("移除") {
                                    store.removeCachedAccount(editID, for: provider)
                                    renamingAccountID = nil
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.red.opacity(0.85))
                            }
                        }
                    }
                    .padding(8)
                    .background(cardBackground(cornerRadius: 9))
                    .overlay(cardBorder(cornerRadius: 9))
                }
            }
        }
    }

    private var activeProviderError: String? {
        switch activeProvider {
        case .codex: store.codexError
        case .claude: store.claudeError
        case .agy: store.agyError
        }
    }

    private func activeProviderSourceCaption(now: Date) -> String {
        let proj = store.primaryRemainingProjection(for: activeProvider, accountID: store.effectiveViewingAccountID(for: activeProvider), now: now)
        switch activeProvider {
        case .codex:
            guard let snap = store.codexSnapshot else {
                if proj.isEstimated && proj.hasDisplayableValue { return "本地推算 · 切回自动校准" }
                return store.isRefreshingCodex ? "读取中…" : "待读取"
            }
            let prefix = proj.isEstimated ? "推算已重置 · 上次 " : ""
            return "\(prefix)\(snap.source.label) · \(QuotaFormatters.relativeAge(since: snap.observedAt, now: now))"
        case .claude:
            guard let snap = store.claudeSnapshot else {
                if proj.isEstimated && proj.hasDisplayableValue { return "本地推算 · 切回自动校准" }
                return store.isRefreshingClaude ? "读取中…" : "待读取"
            }
            let prefix = proj.isEstimated ? "推算已重置 · 上次 " : ""
            return "\(prefix)\(snap.source.label) · \(QuotaFormatters.relativeAge(since: snap.observedAt, now: now))"
        case .agy:
            guard let reading = store.currentAGYReading else {
                if proj.isEstimated && proj.hasDisplayableValue { return "本地推算 · 点刷新可校准" }
                return store.isRefreshingAGY ? "读取中…" : "待读取"
            }
            let prefix = proj.isEstimated ? "推算已重置 · 上次 " : ""
            return "\(prefix)\(reading.source) · \(QuotaFormatters.relativeAge(since: reading.checkedAt, now: now))"
        }
    }

    // MARK: - 3. Hero Quota Section (Circular Rings)

    @ViewBuilder
    private func activeProviderQuotaSection(now: Date) -> some View {
        switch activeProvider {
        case .codex:
            codexQuotaHero(now: now)
        case .claude:
            claudeQuotaHero(now: now)
        case .agy:
            agyQuotaHero(now: now)
        }
    }

    /// Unified two-ring hero layout shared across Codex, Claude, and Antigravity (Gemini native models).
    private func dualQuotaRingRow(
        provider: UsageProvider,
        fiveProj: QuotaWindowProjection,
        weekProj: QuotaWindowProjection,
        showUsed: Bool = false,
        now: Date
    ) -> some View {
        let fiveEff = fiveProj.effectiveRemainingPercent
        let weekEff = weekProj.effectiveRemainingPercent
        let fiveUsed = fiveEff.map { max(0, 100 - $0) }
        let weekUsed = weekEff.map { max(0, 100 - $0) }
        let fiveCycle = store.cyclePresentation(
            for: provider,
            period: .fiveHours,
            usedPercent: fiveProj.isEstimated ? nil : fiveUsed,
            resetsAt: fiveProj.officialResetsAt ?? fiveProj.estimatedNextResetAt,
            now: now
        )
        let weekCycle = store.cyclePresentation(
            for: provider,
            period: .weekly,
            usedPercent: weekProj.isEstimated ? nil : weekUsed,
            resetsAt: weekProj.officialResetsAt ?? weekProj.estimatedNextResetAt,
            now: now
        )

        return HStack(spacing: 10) {
            QuotaRingCard(
                title: "5 小时窗口",
                caption: fiveProj.isEstimated ? "推算剩余" : (showUsed ? "已用" : "剩余"),
                displayPercent: fiveProj.isEstimated ? fiveEff : (showUsed ? fiveUsed : fiveEff),
                remainingPercent: fiveEff,
                resetCountdown: fiveProj.isEstimated ? nil : fiveProj.officialResetsAt.map { QuotaFormatters.countdown(until: $0, now: now) + "后重置" },
                resetClock: fiveProj.isEstimated ? nil : fiveProj.officialResetsAt.map { QuotaFormatters.shortDate($0) },
                isExpired: false,
                isEstimated: fiveProj.isEstimated,
                customCaption: fiveProj.isEstimated ? fiveProj.resetCaption : nil,
                tooltipText: fiveProj.detailExplanation,
                cycleUsage: fiveCycle,
                accent: provider.accent,
                accentSecondary: provider.accentSecondary,
                onEditCycle: {
                    withAnimation(.easeInOut(duration: 0.15)) { showingCycleBudgetEditor = true }
                }
            )

            QuotaRingCard(
                title: "每周窗口",
                caption: weekProj.isEstimated ? "推算剩余" : (showUsed ? "已用" : "剩余"),
                displayPercent: weekProj.isEstimated ? weekEff : (showUsed ? weekUsed : weekEff),
                remainingPercent: weekEff,
                resetCountdown: weekProj.isEstimated ? nil : weekProj.officialResetsAt.map { QuotaFormatters.countdown(until: $0, now: now) + "后重置" },
                resetClock: weekProj.isEstimated ? nil : weekProj.officialResetsAt.map { QuotaFormatters.shortDate($0) },
                isExpired: false,
                isEstimated: weekProj.isEstimated,
                customCaption: weekProj.isEstimated ? weekProj.resetCaption : nil,
                tooltipText: weekProj.detailExplanation,
                cycleUsage: weekCycle,
                accent: provider.accent,
                accentSecondary: provider.accentSecondary,
                onEditCycle: {
                    withAnimation(.easeInOut(duration: 0.15)) { showingCycleBudgetEditor = true }
                }
            )
        }
    }

    private func codexQuotaHero(now: Date) -> some View {
        let snap = store.codexSnapshot
        let fiveProj = store.codexProjection(period: .fiveHours, now: now)
        let weekProj = store.codexProjection(period: .weekly, now: now)
        let canRenderRings = snap != nil || fiveProj.effectiveRemainingPercent != nil || weekProj.effectiveRemainingPercent != nil

        return VStack(spacing: 8) {
            if canRenderRings {
                dualQuotaRingRow(provider: .codex, fiveProj: fiveProj, weekProj: weekProj, now: now)

                if let credits = snap?.creditsDisplayValue {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                            .foregroundStyle(UsageProvider.codex.accent)
                        Text("账户积分余额")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(credits)
                            .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(cardBackground(cornerRadius: 9))
                    .overlay(cardBorder(cornerRadius: 9))
                }
            } else {
                emptyQuotaBanner(
                    text: store.isRefreshingCodex ? "正在读取 Codex 额度…" : (store.codexError ?? "暂无 Codex 额度"),
                    actionTitle: "刷新"
                ) { store.refreshCodex(force: true) }
            }
        }
    }

    private func claudeQuotaHero(now: Date) -> some View {
        let showUsed = store.claudeShowUsed
        let snap = store.claudeSnapshot
        let fiveProj = store.claudeProjection(period: .fiveHours, now: now)
        let weekProj = store.claudeProjection(period: .weekly, now: now)
        let canRenderRings = snap != nil || fiveProj.effectiveRemainingPercent != nil || weekProj.effectiveRemainingPercent != nil

        return VStack(spacing: 8) {
            if canRenderRings {
                let scoped = snap?.windows.filter { $0.period == .weekly && $0.scope != nil && $0.isCurrent(at: now) } ?? []

                dualQuotaRingRow(provider: .claude, fiveProj: fiveProj, weekProj: weekProj, showUsed: showUsed, now: now)

                if !scoped.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(scoped.prefix(3).enumerated()), id: \.offset) { _, window in
                            let val = showUsed ? window.usedPercent : window.remainingPercent
                            HStack(spacing: 5) {
                                Text(window.scope ?? "专项")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Text(QuotaFormatters.percent(val))
                                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(healthColor(remaining: window.remainingPercent, fallback: UsageProvider.claude.accent))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(cardBackground(cornerRadius: 8))
                            .overlay(cardBorder(cornerRadius: 8))
                            .help(window.resetsAt.map { "\(window.scope ?? "专项") · \(QuotaFormatters.resetLabel($0, now: now))" } ?? "")
                        }
                        Spacer(minLength: 0)
                    }
                }

                if store.claudeNeedsAuthorization {
                    HStack {
                        Text("实时刷新需要钥匙串授权")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("授权并刷新") { store.authorizeClaude() }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(cardBackground(cornerRadius: 9))
                    .overlay(cardBorder(cornerRadius: 9))
                }
            } else if store.claudeNeedsAuthorization {
                emptyQuotaBanner(text: "需要授权读取 Claude 桌面会话", actionTitle: "授权并刷新") {
                    store.authorizeClaude()
                }
            } else {
                emptyQuotaBanner(
                    text: store.isRefreshingClaude ? "正在读取 Claude 额度…" : (store.claudeError ?? "打开 Claude 桌面版后自动同步"),
                    actionTitle: "刷新"
                ) { store.refreshClaude(manual: true, live: true) }
            }
        }
    }

    private func agyQuotaHero(now: Date) -> some View {
        let nativeReading = store.currentAGYReading
        let routedReading = store.currentAGYRoutedReading
        let fiveProj = store.agyProjection(period: .fiveHours, now: now)
        let weekProj = store.agyProjection(period: .weekly, now: now)
        let nativeGroups = nativeReading?.groups ?? []
        let hasMultipleNativeGroups = nativeGroups.count > 1
        let hasNativeData = !nativeGroups.isEmpty || fiveProj.effectiveRemainingPercent != nil || weekProj.effectiveRemainingPercent != nil
        let hasRouted = routedReading.map { !$0.groups.isEmpty } ?? false

        return VStack(spacing: 8) {
            if hasNativeData || hasRouted {
                if hasMultipleNativeGroups, let reading = nativeReading {
                    ForEach(reading.groups, id: \.name) { group in
                        let valid = group.buckets.filter { reading.isValid($0, now: now) }
                        let five = valid.first { $0.window == "5h" }
                        let week = valid.first { $0.window == "weekly" }
                        if five != nil || week != nil || fiveProj.isEstimated || weekProj.isEstimated {
                            AGYGroupRingCard(
                                name: Self.shortAGYGroupName(group.name),
                                fiveHour: five,
                                weekly: week,
                                fiveProjection: five == nil ? fiveProj : nil,
                                weekProjection: week == nil ? weekProj : nil,
                                now: now,
                                accent: UsageProvider.agy.accent,
                                accentSecondary: UsageProvider.agy.accentSecondary
                            )
                        }
                    }
                } else if hasNativeData {
                    // Unified 2-ring hero layout identical to Codex & Claude (native Gemini models)
                    dualQuotaRingRow(provider: .agy, fiveProj: fiveProj, weekProj: weekProj, now: now)
                }

                // Separate routed third-party model quota card (Claude / GPT / Opus) — excluded from menu bar & main totals
                if let routed = routedReading, !routed.groups.isEmpty {
                    ForEach(routed.groups, id: \.name) { group in
                        let valid = group.buckets.filter { routed.isValid($0, now: now) }
                        let week = valid.first { $0.window == "weekly" }
                        let fiveRaw = valid.first { $0.window == "5h" }
                        let five: AntigravityQuotaGroup.Bucket? = {
                            if let fiveRaw { return fiveRaw }
                            if let week, (week.remainingPercent ?? 100) <= 0.0001 {
                                return AntigravityQuotaGroup.Bucket(
                                    name: "Five Hour Limit Remaining",
                                    window: "5h",
                                    remainingFraction: 1,
                                    resetTime: nil,
                                    isDisabled: true
                                )
                            }
                            return nil
                        }()
                        if five != nil || week != nil {
                            AGYGroupRingCard(
                                name: Self.shortAGYGroupName(group.name),
                                badge: "单独计算 · 不计入状态栏",
                                fiveHour: five,
                                weekly: week,
                                fiveNote: store.agyRoutedCycleNote(period: .fiveHours, bucket: five),
                                weekNote: store.agyRoutedCycleNote(period: .weekly, bucket: week),
                                now: now,
                                accent: UsageProvider.claude.accent,
                                accentSecondary: UsageProvider.claude.accentSecondary
                            )
                        }
                    }
                }
            } else {
                emptyQuotaBanner(
                    text: store.isRefreshingAGY ? "正在查询 Antigravity 额度…" : (store.agyError ?? "点击刷新获取当前账号额度"),
                    actionTitle: "刷新"
                ) { store.refreshAGYManual() }
            }
        }
    }

    private static func shortAGYGroupName(_ name: String) -> String {
        switch name {
        case "Gemini Models": "Gemini"
        case "Claude and GPT models": "Claude / GPT"
        default: name
        }
    }

    private static func performanceTooltip(_ perf: PerformanceStats) -> String {
        var parts: [String] = []
        if let med = perf.ttftMedianMs {
            var line = "首字时间中位数：\(QuotaFormatters.ttft(med, estimated: perf.isEstimated))"
            if let p95 = perf.ttftP95Ms, perf.ttftSampleCount >= 5 {
                line += "（P95 \(QuotaFormatters.ttft(p95, estimated: perf.isEstimated))，\(perf.ttftSampleCount) 次样本）"
            } else if perf.ttftSampleCount > 0 {
                line += "（\(perf.ttftSampleCount) 次样本）"
            }
            parts.append(line)
        }
        if let tps = perf.tps {
            parts.append("加权生成速度：\(QuotaFormatters.tps(tps, estimated: perf.isEstimated))（\(perf.speedSampleCount) 次有效请求）")
        }
        parts.append(perf.isEstimated
            ? "口径：基于本机对话日志时间戳推算（与 CC Switch 会话日志估算同口径，带 ≈）"
            : "口径：读取 Antigravity 原生数据库精确首字与流式生成耗时（扣除首字等待）")
        return parts.joined(separator: "\n")
    }

    private func emptyQuotaBanner(text: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
            Button(actionTitle, action: action)
                .controlSize(.small)
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .background(cardBackground(cornerRadius: 11))
        .overlay(cardBorder(cornerRadius: 11))
    }

    // MARK: - 4. Built-In 今日 / 一周 / 一月 Usage & Cost Card

    private var usageAnalyticsCard: some View {
        let summary = store.currentCostSummary(for: activeProvider, range: store.selectedUsageRange)
        let isLoading = store.isLoadingCurrentCost

        return VStack(alignment: .leading, spacing: 10) {
            // Card Header + Account Scope Toggle + Range Segmented Control
            HStack(spacing: 5) {
                Text("用量估算")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                if store.hasMultipleAccounts(for: activeProvider) {
                    if store.selectedUsageRange == .currentCycle {
                        Text("单号")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(activeProvider.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(activeProvider.accent.opacity(0.14)))
                            .help("当前周期花费严格按当前选中账号统计，保证推算上限准确")
                    } else {
                        HStack(spacing: 1) {
                            ForEach(UsageCostScope.allCases, id: \.self) { scope in
                                let chosen = store.selectedCostScope == scope
                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        store.selectCostScope(scope)
                                    }
                                } label: {
                                    Text(scope.shortTitle)
                                        .font(.system(size: 9, weight: chosen ? .semibold : .regular))
                                        .lineLimit(1)
                                        .fixedSize()
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule().fill(chosen ? activeProvider.accent.opacity(0.20) : Color.clear)
                                        )
                                        .foregroundStyle(chosen ? activeProvider.accent : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .help("切换查看当前选中账号或本机全部账号汇总消费")
                    }
                }

                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.65)
                }

                Spacer()

                HStack(spacing: 1) {
                    ForEach(UsageTimeRange.allCases, id: \.self) { range in
                        let selected = store.selectedUsageRange == range
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                store.selectUsageRange(range)
                            }
                        } label: {
                            Text(range.title)
                                .font(.system(size: 10, weight: selected ? .semibold : .regular))
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(selected ? activeProvider.accent.opacity(0.22) : Color.clear)
                                )
                                .foregroundStyle(selected ? activeProvider.accent : .secondary)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(range.detailTitle)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
            }

            if let summary {
                let hoveredBucket: UsageChartBucket? = {
                    guard let idx = hoveredBucketIndex, summary.buckets.indices.contains(idx) else { return nil }
                    return summary.buckets[idx]
                }()

                // Hero USD + Token Metrics (live-updates on bar hover with zero latency!)
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let bucket = hoveredBucket {
                            if summary.pricedTokens > 0 {
                                Text(QuotaFormatters.usd(bucket.usd))
                                    .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(activeProvider.accent)
                            } else {
                                Text(QuotaFormatters.compactTokens(bucket.tokens))
                                    .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(activeProvider.accent)
                            }
                            Text(bucket.rangeLabel)
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(activeProvider.accent.opacity(0.9))
                        } else if summary.pricedTokens > 0 {
                            Text(QuotaFormatters.usd(summary.usd))
                                .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.primary)
                            Text(usageSubtitle(summary: summary))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        } else if summary.totalTokens > 0 {
                            Text(QuotaFormatters.compactTokens(summary.totalTokens))
                                .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                            Text("Token（日志未标注模型）")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        } else {
                            Text("$0.00")
                                .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(activeProvider == .agy && summary.routedUsage != nil
                                ? "自有模型\(store.selectedUsageRange.detailTitle)无使用记录"
                                : "\(store.selectedUsageRange.detailTitle)无使用记录")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 3) {
                        if let bucket = hoveredBucket {
                            HStack(spacing: 4) {
                                Text("Token")
                                    .foregroundStyle(.tertiary)
                                Text(QuotaFormatters.compactTokens(bucket.tokens))
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.primary.opacity(0.88))
                            }
                            Text("\(QuotaFormatters.groupedInteger(Int64(bucket.requests))) 次请求")
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 4) {
                                Text("Token")
                                    .foregroundStyle(.tertiary)
                                Text(QuotaFormatters.compactTokens(summary.totalTokens))
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.primary.opacity(0.88))
                            }
                            HStack(spacing: 6) {
                                Text("\(QuotaFormatters.groupedInteger(Int64(summary.requests))) 次")
                                    .foregroundStyle(.secondary)
                                if let cacheRate = summary.cacheHitRate, summary.totalTokens > 0 {
                                    Text("· 缓存 \(Int((cacheRate * 100).rounded()))%")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .font(.system(size: 11).monospacedDigit())
                }

                // Interactive Hover-Scrubbing Mini Bar Chart
                if !summary.buckets.isEmpty && summary.totalTokens > 0 {
                    UsageMiniBarChart(
                        buckets: summary.buckets,
                        accent: activeProvider.accent,
                        accentSecondary: activeProvider.accentSecondary,
                        useTokensScale: summary.pricedTokens == 0,
                        hoveredIndex: $hoveredBucketIndex
                    )
                }

                // TTFT (Time to First Token) & TPS (Output Tokens/s) Performance Strip
                if summary.performance.hasAnyMetric {
                    HStack(spacing: 8) {
                        if let ttftMs = summary.performance.ttftMedianMs {
                            HStack(spacing: 3.5) {
                                Image(systemName: "timer")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(activeProvider.accent.opacity(0.85))
                                Text("首字")
                                    .foregroundStyle(.secondary)
                                Text(QuotaFormatters.ttft(ttftMs, estimated: summary.performance.isEstimated))
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.primary.opacity(0.9))
                            }
                        }
                        if summary.performance.ttftMedianMs != nil && summary.performance.tps != nil {
                            Text("·")
                                .foregroundStyle(.quaternary)
                        }
                        if let tps = summary.performance.tps {
                            HStack(spacing: 3.5) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(activeProvider.accentSecondary.opacity(0.9))
                                Text("速度")
                                    .foregroundStyle(.secondary)
                                Text(QuotaFormatters.tps(tps, estimated: summary.performance.isEstimated))
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.primary.opacity(0.9))
                            }
                        }
                        Spacer(minLength: 4)
                        Text(summary.performance.isEstimated ? "日志估算" : "原生精确")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                    .font(.system(size: 10.5).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .help(Self.performanceTooltip(summary.performance))
                }

                // Top Models Strip
                if !summary.topModels.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(summary.topModels.prefix(3).enumerated()), id: \.offset) { _, model in
                            HStack(spacing: 4) {
                                Text(model.shortName)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(model.usd > 0 ? QuotaFormatters.usd(model.usd) : QuotaFormatters.compactTokens(model.tokens))
                                    .fontWeight(.medium)
                                    .foregroundStyle(.primary.opacity(0.85))
                            }
                            .font(.system(size: 10).monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.055)))
                        }
                        Spacer(minLength: 0)
                    }
                }

                // Separate Routed Third-Party Model Stats (e.g. Opus inside AGY)
                if let routed = summary.routedUsage, routed.requests > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        Divider().opacity(0.32)

                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                showingRoutedUsageDetails.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color(red: 0.90, green: 0.50, blue: 0.35))
                                    .frame(width: 6, height: 6)
                                Text("\(routed.label) 单独统计")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)

                                Spacer(minLength: 4)

                                HStack(spacing: 4) {
                                    Text(routed.pricedTokens > 0
                                        ? QuotaFormatters.usd(routed.usd)
                                        : QuotaFormatters.compactTokens(routed.totalTokens))
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.primary.opacity(0.86))
                                    Text("· \(QuotaFormatters.compactTokens(routed.totalTokens))")
                                        .foregroundStyle(.secondary)
                                    Text("· \(QuotaFormatters.groupedInteger(Int64(routed.requests)))次")
                                        .foregroundStyle(.tertiary)
                                }
                                .font(.system(size: 10.5).monospacedDigit())

                                Image(systemName: showingRoutedUsageDetails ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("单独统计在 AGY 内调用的第三方模型，不计入上方 AGY 主用量与剩余额度")

                        if showingRoutedUsageDetails {
                            HStack(spacing: 6) {
                                Text("不计入主用量")
                                    .foregroundStyle(.tertiary)
                                if let cacheRate = routed.cacheHitRate, routed.totalTokens > 0 {
                                    Text("· 缓存 \(Int((cacheRate * 100).rounded()))%")
                                        .foregroundStyle(.secondary)
                                }
                                if let ttftMs = routed.performance.ttftMedianMs {
                                    Text("· 首字 \(QuotaFormatters.ttft(ttftMs, estimated: routed.performance.isEstimated))")
                                        .foregroundStyle(.secondary)
                                }
                                if let tps = routed.performance.tps {
                                    Text("· \(QuotaFormatters.tps(tps, estimated: routed.performance.isEstimated, compactUnit: true))")
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 9.5).monospacedDigit())

                            if !routed.topModels.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(Array(routed.topModels.prefix(3).enumerated()), id: \.offset) { _, model in
                                        HStack(spacing: 4) {
                                            Text(model.shortName)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Text(model.usd > 0 ? QuotaFormatters.usd(model.usd) : QuotaFormatters.compactTokens(model.tokens))
                                                .fontWeight(.medium)
                                                .foregroundStyle(.primary.opacity(0.85))
                                        }
                                        .font(.system(size: 10).monospacedDigit())
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Color(red: 0.90, green: 0.50, blue: 0.35).opacity(0.11)))
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            } else if store.selectedUsageRange == .currentCycle && store.currentCycleBounds(for: activeProvider) == nil {
                HStack(spacing: 8) {
                    Text("暂无当前周期重置时间，请先刷新上方额度")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("刷新") {
                        store.refreshSelectedProviderManual()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 8)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在按需统计\(store.selectedUsageRange.detailTitle)用量…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(cardBackground(cornerRadius: 12))
        .overlay(cardBorder(cornerRadius: 12))
    }

    private func usageSubtitle(summary: ProviderCostSummary) -> String {
        switch summary.range {
        case .currentCycle:
            if let start = summary.periodStart {
                if store.hasCustomCycleStart(for: activeProvider) {
                    return "自 \(QuotaFormatters.shortDate(start)) 起算（本周期自定义）"
                }
                return "自 \(QuotaFormatters.shortDate(start)) 重置至今"
            }
            return "从上次额度重置至今"
        case .all:
            if let start = summary.periodStart {
                return "自 \(QuotaFormatters.calendarDate(start)) 首次记录起"
            }
            return "自首次使用至今"
        case .day, .week, .month:
            return summary.unpricedTokens > 0 ? "USD 估算（含未标价 Token）" : "参考美元成本"
        }
    }

    // MARK: - Inline Settings Panel

    private var settingsHeader: some View {
        HStack {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showingSettings = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text("返回")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Text("偏好设置")
                .font(.system(size: 12.5, weight: .semibold))

            Spacer()

            Color.clear.frame(width: 42, height: 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var settingsBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            SettingsCard(title: "菜单栏显示") {
                VStack(alignment: .leading, spacing: 9) {
                    LabeledControl("显示目标") {
                        Picker("", selection: Binding<String>(
                            get: { store.selectedStatusProvider?.rawValue ?? "auto" },
                            set: { store.selectedStatusProvider = $0 == "auto" ? nil : UsageProvider(rawValue: $0) }
                        )) {
                            Text("自动").tag("auto")
                            Text("Codex").tag(UsageProvider.codex.rawValue)
                            Text("Claude").tag(UsageProvider.claude.rawValue)
                            if store.showsAntigravity {
                                Text("AGY").tag(UsageProvider.agy.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    LabeledControl("统计周期") {
                        Picker("", selection: $store.selectedStatusPeriod) {
                            ForEach(StatusQuotaPeriod.allCases, id: \.self) { period in
                                Text(period.title).tag(period)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    LabeledControl("图标样式") {
                        Picker("", selection: $store.menuBarStyle) {
                            ForEach(MenuBarStyle.allCases, id: \.self) { style in
                                Text(style.title).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    Toggle(isOn: $store.claudeShowUsed) {
                        Text("Claude 显示已用百分比")
                            .font(.system(size: 12))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Toggle(isOn: $store.showDesktopWidget) {
                        Text("添加到桌面：2×2 环形小窗")
                            .font(.system(size: 12))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if store.showDesktopWidget {
                        Toggle(isOn: $store.desktopWidgetFloating) {
                            Text("桌面小窗始终置顶（取消则嵌入桌面层）")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    HStack {
                        Text(store.showDesktopWidget ? store.desktopWidgetSlots.map { store.slotShortTag($0) }.joined(separator: " · ") : "默认不添加，开启后可自由拖动并定制 4 个圆环")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                        Spacer()
                        Button("自定义小窗…") {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                showingSettings = false
                                showingAlarmEditor = false
                                showingCycleBudgetEditor = false
                                showingWidgetConfig = true
                            }
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                }
            }

            SettingsCard(title: "额度读取方式") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Codex")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 48, alignment: .leading)
                        Picker("", selection: $store.codexMethod) {
                            ForEach(CodexQuotaMethod.allCases, id: \.self) { method in
                                Text(method.title).tag(method)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }

                    HStack {
                        Text("Claude")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 48, alignment: .leading)
                        Picker("", selection: $store.claudeMethod) {
                            ForEach(ClaudeQuotaMethod.allCases, id: \.self) { method in
                                Text(method.title).tag(method)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }

                    if store.showsAntigravity {
                        HStack {
                            Text("AGY")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 48, alignment: .leading)
                            Picker("", selection: $store.agyMethod) {
                                ForEach(AGYQuotaMethod.allCases, id: \.self) { method in
                                    Text(method.title).tag(method)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                        }
                    }
                }
            }

            SettingsCard(title: "提醒小闹钟") {
                HStack {
                    Text(store.nearestUpcomingAlarm.map { "下次：\($0.alarm.title)（\(QuotaFormatters.shortDate($0.fireDate))）" } ?? "暂未设置活跃闹钟")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("管理闹钟…") {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showingSettings = false
                            showingCycleBudgetEditor = false
                            showingWidgetConfig = false
                            showingAlarmEditor = true
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
            }

            SettingsCard(title: "外部模型 / Harness 接入") {
                HStack {
                    Text(store.customHarnesses.isEmpty ? "放入 JSON 文件即可接入更多 AI 工具" : "已接入 \(store.customHarnesses.count) 个外部模型/Harness")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("打开接入目录") {
                        store.openCustomHarnessesFolder()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
            }

            HStack {
                Text("v2.7 · 面板关闭即停止统计，零后台轮询")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(role: .destructive) {
                    onQuit()
                } label: {
                    Text("退出应用")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
    }

    // MARK: - Crisp Unclipped Footer Bar

    private var footerBar: some View {
        VStack(spacing: 4) {
            if let notice = store.dashboardNotice {
                HStack(spacing: 6) {
                    Text(notice)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            store.dismissDashboardNotice()
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .help("关闭提示")
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
            }

            HStack(spacing: 6) {
                alarmStatusBadge

                Spacer(minLength: 4)

                CompactToolbarIcon(
                    systemName: store.showDesktopWidget ? "macwindow.on.rectangle" : "macwindow",
                    tint: showingWidgetConfig ? Color.accentColor : nil,
                    helpText: store.showDesktopWidget ? "桌面小窗设置与自定义内容" : "在桌面添加 2×2 环形小窗并自定义内容"
                ) {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showingSettings = false
                        showingCycleBudgetEditor = false
                        showingAlarmEditor = false
                        showingWidgetConfig.toggle()
                    }
                }

                FooterPillButton(
                    title: store.openingDashboard ? "打开中…" : "详细用量",
                    systemName: "arrow.up.right.square",
                    disabled: store.openingDashboard
                ) {
                    store.openDetailedUsageInBrowser()
                }
                .help("在默认浏览器打开多平台 AI 详细用量看板（Codex / Claude / AGY / 其他 AI）")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
    }

    private var alarmStatusBadge: some View {
        let now = Date()
        let next = store.nearestUpcomingAlarm
        let dotColor: Color = {
            guard let next else { return .secondary.opacity(0.45) }
            let delta = next.fireDate.timeIntervalSince(now)
            if delta <= 3_600 { return .orange }
            if delta <= 3 * 86_400 && next.alarm.repeatRule == .beforeExpiry3Days { return .orange }
            return .green
        }()
        let label: String = {
            guard let next else { return "添加提醒" }
            let delta = next.fireDate.timeIntervalSince(now)
            if delta < 24 * 3_600 {
                return "\(next.alarm.title) · \(QuotaFormatters.countdown(until: next.fireDate, now: now))"
            }
            let days = max(1, Int(ceil(delta / 86_400)))
            return "\(next.alarm.title) · \(days)天后"
        }()
        let tooltip: String = {
            guard let next else { return "点击添加提醒事项与提醒时间" }
            return "点击管理提醒小闹钟｜下次：\(next.alarm.title)（\(QuotaFormatters.shortDate(next.fireDate)) · \(next.alarm.repeatRule.title)）"
        }()

        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                showingSettings = false
                showingCycleBudgetEditor = false
                showingWidgetConfig = false
                showingAlarmEditor.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Image(systemName: "alarm")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(showingAlarmEditor ? Color.primary : Color.secondary)
                Text(label)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(showingAlarmEditor ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(showingAlarmEditor ? Color.primary.opacity(0.09) : Color.primary.opacity(0.04))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    // MARK: - Surface Styling Helpers

    private func cardBackground(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    private func cardBorder(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
    }
}

// MARK: - Circular Ring Hero Card

private struct QuotaRingCard: View {
    let title: String
    let caption: String
    let displayPercent: Double?
    let remainingPercent: Double?
    let resetCountdown: String?
    let resetClock: String?
    let isExpired: Bool
    var isEstimated: Bool = false
    var customCaption: String? = nil
    var tooltipText: String? = nil
    let cycleUsage: QuotaStore.CycleUsagePresentation
    let accent: Color
    let accentSecondary: Color
    let onEditCycle: () -> Void

    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.09), lineWidth: 6.5)

                if let pct = displayPercent {
                    let fraction = max(0, min(1, pct / 100.0))
                    Circle()
                        .trim(from: 0, to: CGFloat(fraction))
                        .stroke(
                            LinearGradient(
                                colors: ringColors,
                                startPoint: .topTrailing,
                                endPoint: .bottomLeading
                            ),
                            style: isEstimated
                                ? StrokeStyle(lineWidth: 6.5, lineCap: .round, dash: [6, 4.5])
                                : StrokeStyle(lineWidth: 6.5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .opacity(isExpired ? 0.45 : (isEstimated ? 0.82 : 1.0))
                }

                VStack(spacing: 0) {
                    Text(displayPercent.map { "\(isEstimated ? "~" : "")\(QuotaFormatters.percent($0))" } ?? "—")
                        .font(.system(size: isEstimated ? 16.5 : 18, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(isExpired ? .secondary : .primary)
                    Text(caption)
                        .font(.system(size: 9.2, weight: .medium))
                        .foregroundStyle(isEstimated ? AnyShapeStyle(Color.mint) : AnyShapeStyle(.tertiary))
                }
            }
            .frame(width: 76, height: 76)

            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.9))

                VStack(spacing: 1.5) {
                    if let customCaption, !customCaption.isEmpty {
                        Text(customCaption)
                            .font(.system(size: 9.8).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if isExpired {
                        Text("已重置 · 待刷新")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    } else if let countdown = resetCountdown {
                        Text(countdown)
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let clock = resetClock {
                            Text(clock)
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    } else {
                        Text(displayPercent.map { $0 >= 99.5 ? "满额可用" : "周期进行中" } ?? "待同步")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(minHeight: 25, alignment: .top)
            }

            CycleBudgetMiniPill(prefix: nil, cycle: cycleUsage, accent: accent, action: onEditCycle)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isEstimated ? Color.mint.opacity(0.28) : Color.primary.opacity(0.08),
                    lineWidth: isEstimated ? 0.7 : 0.5
                )
        )
        .help(tooltipText ?? "")
    }

    private var ringColors: [Color] {
        guard let rem = remainingPercent else { return [accent, accentSecondary] }
        if rem <= 15 { return [Color(red: 0.94, green: 0.27, blue: 0.27), Color(red: 0.98, green: 0.45, blue: 0.35)] }
        if rem <= 35 { return [Color(red: 0.95, green: 0.60, blue: 0.14), Color(red: 0.98, green: 0.74, blue: 0.26)] }
        return [accent, accentSecondary]
    }
}

// MARK: - Antigravity Model-Group Dual Mini-Ring Card

private struct AGYGroupRingCard: View {
    let name: String
    var badge: String? = nil
    let fiveHour: AntigravityQuotaGroup.Bucket?
    let weekly: AntigravityQuotaGroup.Bucket?
    var fiveProjection: QuotaWindowProjection? = nil
    var weekProjection: QuotaWindowProjection? = nil
    var fiveNote: String? = nil
    var weekNote: String? = nil
    let now: Date
    let accent: Color
    let accentSecondary: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.92))
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(accent.opacity(0.92))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(accent.opacity(0.11)))
                }
            }

            HStack(spacing: 12) {
                if let five = fiveHour, let pct = five.remainingPercent {
                    let pausedByWeekly = !five.isActive || (five.resetsAt == nil && (weekly?.remainingPercent ?? 100) <= 0.0001)
                    miniRingBlock(
                        label: "5 小时",
                        percent: pct,
                        countdown: pausedByWeekly
                            ? "周额耗尽"
                            : five.resetsAt.map { QuotaFormatters.countdown(until: $0, now: now) + "后" },
                        note: fiveNote,
                        isDisabled: pausedByWeekly
                    )
                } else if let proj = fiveProjection, let pct = proj.effectiveRemainingPercent {
                    miniRingBlock(
                        label: "5 小时",
                        percent: pct,
                        countdown: proj.badgeText ?? "推算已重置",
                        note: fiveNote,
                        isDisabled: false,
                        isEstimated: true,
                        tooltip: proj.detailExplanation
                    )
                }
                if let week = weekly, let pct = week.remainingPercent {
                    miniRingBlock(
                        label: "每周",
                        percent: pct,
                        countdown: !week.isActive
                            ? "已暂停"
                            : week.resetsAt.map { QuotaFormatters.countdown(until: $0, now: now) + "后" },
                        note: weekNote,
                        isDisabled: !week.isActive
                    )
                } else if let proj = weekProjection, let pct = proj.effectiveRemainingPercent {
                    miniRingBlock(
                        label: "每周",
                        percent: pct,
                        countdown: proj.badgeText ?? "推算已重置",
                        note: weekNote,
                        isDisabled: false,
                        isEstimated: true,
                        tooltip: proj.detailExplanation
                    )
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private func miniRingBlock(
        label: String,
        percent: Double,
        countdown: String?,
        note: String? = nil,
        isDisabled: Bool = false,
        isEstimated: Bool = false,
        tooltip: String? = nil
    ) -> some View {
        let color = isDisabled ? Color.primary.opacity(0.26) : (isEstimated ? Color.mint : healthColor(remaining: percent, fallback: accent))
        let secondaryColor = isDisabled ? Color.primary.opacity(0.18) : (isEstimated ? Color.mint.opacity(0.75) : accentSecondary)
        return HStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.09), lineWidth: 4.5)
                Circle()
                    .trim(from: 0, to: CGFloat(max(0, min(1, percent / 100))))
                    .stroke(
                        LinearGradient(colors: [color, secondaryColor], startPoint: .topLeading, endPoint: .bottomTrailing),
                        style: isEstimated
                            ? StrokeStyle(lineWidth: 4.5, lineCap: .round, dash: [4, 3])
                            : StrokeStyle(lineWidth: 4.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                Text("\(isEstimated ? "~" : "")\(QuotaFormatters.compactPercentNumber(percent))")
                    .font(.system(size: isEstimated ? 9.5 : 10.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(isDisabled ? .secondary : .primary)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(countdown ?? "活跃")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(isEstimated ? AnyShapeStyle(Color.mint) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
                if let note {
                    Text(note)
                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(tooltip ?? "")
    }
}

// MARK: - Native SwiftUI Interactive Hover-Scrubbing Bar Chart

private struct UsageMiniBarChart: View {
    let buckets: [UsageChartBucket]
    let accent: Color
    let accentSecondary: Color
    let useTokensScale: Bool
    @Binding var hoveredIndex: Int?

    var body: some View {
        let values = buckets.map { useTokensScale ? Double($0.tokens) : $0.usd }
        let peak = max(values.max() ?? 0, 0.0001)

        VStack(spacing: 5) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(buckets.enumerated()), id: \.offset) { idx, _ in
                    let val = values[idx]
                    let ratio = val > 0 ? max(0.09, val / peak) : 0.04
                    let isHovered = hoveredIndex == idx
                    let anyHovered = hoveredIndex != nil

                    ZStack(alignment: .bottom) {
                        // Subtle full-height vertical guide column when hovered
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(isHovered ? accent.opacity(0.12) : Color.clear)

                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(
                                val > 0
                                    ? AnyShapeStyle(LinearGradient(
                                        colors: [accent, accentSecondary],
                                        startPoint: .bottom,
                                        endPoint: .top
                                    ))
                                    : AnyShapeStyle(Color.primary.opacity(isHovered ? 0.22 : 0.07))
                            )
                            .frame(height: 40 * CGFloat(ratio))
                            .opacity(anyHovered && !isHovered ? 0.34 : 1.0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering {
                            hoveredIndex = idx
                        } else if hoveredIndex == idx {
                            hoveredIndex = nil
                        }
                    }
                }
            }
            .frame(height: 40, alignment: .bottom)

            // Live readout axis (zero layout shift!)
            HStack {
                if let idx = hoveredIndex, buckets.indices.contains(idx) {
                    let b = buckets[idx]
                    Text(b.rangeLabel)
                        .foregroundStyle(accent)
                        .fontWeight(.medium)
                    Spacer()
                    Text(useTokensScale
                         ? "\(QuotaFormatters.compactTokens(b.tokens)) Token"
                         : "\(QuotaFormatters.usd(b.usd)) · \(QuotaFormatters.compactTokens(b.tokens))")
                        .foregroundStyle(.primary.opacity(0.88))
                        .fontWeight(.medium)
                } else if let first = buckets.first?.label, let last = buckets.last?.label {
                    Text(first)
                    Spacer()
                    Text("悬停柱子查看分时段金额")
                        .foregroundStyle(.quaternary)
                    Spacer()
                    Text(last)
                }
            }
            .font(.system(size: 9.5).monospacedDigit())
            .foregroundStyle(.tertiary)
            .frame(height: 12)
        }
        .padding(.top, 2)
    }
}

// MARK: - Per-Cycle Budget Pill & Inline Editor

private struct CycleBudgetMiniPill: View {
    let prefix: String?
    let cycle: QuotaStore.CycleUsagePresentation
    let accent: Color
    let action: () -> Void

    @State private var hovered = false

    private var labelText: String {
        let head = prefix.map { "\($0) " } ?? ""
        let used = QuotaFormatters.usd(cycle.totalUsedUSD)
        if let maxUSD = cycle.effectiveMaxUSD {
            let cap = cycle.isMaxEstimated ? "约\(QuotaFormatters.usd(maxUSD))" : QuotaFormatters.usd(maxUSD)
            return "\(head)\(used) / \(cap)"
        }
        return "\(head)已用 \(used) · 设上限"
    }

    private var tooltipText: String {
        var lines: [String] = []
        if let start = cycle.cycleStart {
            lines.append("本周期起始：\(QuotaFormatters.shortDate(start))")
        }
        if abs(cycle.extraUsedUSD) >= 0.01 {
            lines.append("本周期已用：\(QuotaFormatters.usd(cycle.totalUsedUSD))（本机 \(QuotaFormatters.usd(cycle.localUsedUSD)) + 校准 \(QuotaFormatters.usd(cycle.extraUsedUSD))）")
        } else {
            lines.append("本周期已用：\(QuotaFormatters.usd(cycle.totalUsedUSD))（\(QuotaFormatters.compactTokens(cycle.totalTokens)) Token）")
        }
        if let maxUSD = cycle.effectiveMaxUSD {
            let tag = cycle.isMaxEstimated ? "自动推算" : "已设上限"
            lines.append("最多能用：\(QuotaFormatters.usd(maxUSD))（\(tag)）")
            if let rem = cycle.remainingUSD {
                lines.append("预计剩余可用：\(QuotaFormatters.usd(rem))")
            }
        } else {
            lines.append("尚未设置本周期上限")
        }
        lines.append("点击设置本周期已用与上限")
        return lines.joined(separator: "\n")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(labelText)
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(hovered ? Color.primary : Color.secondary)
                    .lineLimit(1)
                Image(systemName: "pencil")
                    .font(.system(size: 8))
                    .foregroundStyle(hovered ? accent : Color.secondary.opacity(0.45))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .frame(maxWidth: prefix != nil ? .infinity : nil)
            .background(
                Capsule()
                    .fill(hovered ? accent.opacity(0.14) : Color.primary.opacity(0.055))
            )
            .overlay(
                Capsule()
                    .strokeBorder(hovered ? accent.opacity(0.45) : Color.clear, lineWidth: 0.6)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(tooltipText)
    }
}

private struct CycleBudgetEditorView: View {
    @ObservedObject var store: QuotaStore
    let provider: UsageProvider
    let onClose: () -> Void

    @State private var fiveUsedText = ""
    @State private var fiveMaxText = ""
    @State private var fiveCustomStartEnabled = false
    @State private var fiveCustomStartDate = Date()
    @State private var weekUsedText = ""
    @State private var weekMaxText = ""
    @State private var weekCustomStartEnabled = false
    @State private var weekCustomStartDate = Date()

    var body: some View {
        let now = Date()
        let (fivePct, fiveReset) = windowMeta(.fiveHours, now: now)
        let (weekPct, weekReset) = windowMeta(.weekly, now: now)
        let fivePres = store.cyclePresentation(for: provider, period: .fiveHours, usedPercent: fivePct, resetsAt: fiveReset, now: now)
        let weekPres = store.cyclePresentation(for: provider, period: .weekly, usedPercent: weekPct, resetsAt: weekReset, now: now)

        VStack(spacing: 0) {
            // Header
            HStack {
                Button(action: onClose) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text("返回")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                HStack(spacing: 5) {
                    BrandIconView(icon: BrandIcon.forProvider(provider), size: 11.5, onDarkSurface: false)
                    let acctSuffix: String = {
                        guard let id = store.effectiveViewingAccountID(for: provider) else { return "" }
                        return " [\(store.accountShortLabel(id, for: provider))]"
                    }()
                    Text("\(provider.title)\(acctSuffix) · 周期额度")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }

                Spacer()

                Color.clear.frame(width: 42, height: 1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().opacity(0.35)

            VStack(spacing: 10) {
                periodEditorCard(
                    title: "5 小时额度周期",
                    presentation: fivePres,
                    usedPercent: fivePct,
                    usedText: $fiveUsedText,
                    maxText: $fiveMaxText,
                    customStartEnabled: $fiveCustomStartEnabled,
                    customStartDate: $fiveCustomStartDate
                )

                periodEditorCard(
                    title: "每周额度周期",
                    presentation: weekPres,
                    usedPercent: weekPct,
                    usedText: $weekUsedText,
                    maxText: $weekMaxText,
                    customStartEnabled: $weekCustomStartEnabled,
                    customStartDate: $weekCustomStartDate
                )

                Text("留空「已经用的」将自动按本机日志统计；自定义「起算时间」仅对当前周期生效，下次额度重置后自动恢复默认。")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button("恢复自动") {
                        store.resetCycleBudget(for: provider, period: .fiveHours)
                        store.resetCycleBudget(for: provider, period: .weekly)
                        fiveUsedText = ""
                        fiveMaxText = ""
                        fiveCustomStartEnabled = false
                        weekUsedText = ""
                        weekMaxText = ""
                        weekCustomStartEnabled = false
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("取消", action: onClose)
                        .controlSize(.small)
                        .buttonStyle(.bordered)

                    Button("保存") {
                        store.updateCycleBudget(
                            for: provider,
                            period: .fiveHours,
                            desiredUsedUSD: parseUSD(fiveUsedText),
                            maxUSD: parseUSD(fiveMaxText),
                            customStartDate: fiveCustomStartEnabled ? fiveCustomStartDate : nil,
                            resetsAt: fiveReset
                        )
                        store.updateCycleBudget(
                            for: provider,
                            period: .weekly,
                            desiredUsedUSD: parseUSD(weekUsedText),
                            maxUSD: parseUSD(weekMaxText),
                            customStartDate: weekCustomStartEnabled ? weekCustomStartDate : nil,
                            resetsAt: weekReset
                        )
                        onClose()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(provider.accent)
                }
                .padding(.top, 2)
            }
            .padding(14)
        }
        .onAppear {
            loadInitialFields(fivePres: fivePres, weekPres: weekPres)
        }
    }

    private func periodEditorCard(
        title: String,
        presentation: QuotaStore.CycleUsagePresentation,
        usedPercent: Double?,
        usedText: Binding<String>,
        maxText: Binding<String>,
        customStartEnabled: Binding<Bool>,
        customStartDate: Binding<Date>
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                if let usedPercent {
                    Text("官方已用 \(QuotaFormatters.percent(usedPercent))")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("已经用的 (USD)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    TextField("自动 \(QuotaFormatters.usd(presentation.localUsedUSD))", text: usedText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12).monospacedDigit())
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("最多能用 (USD)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    TextField(
                        presentation.impliedMaxUSD.map { "约 \(QuotaFormatters.usd($0))" } ?? "自动推算",
                        text: maxText
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12).monospacedDigit())
                }
            }

            HStack(spacing: 6) {
                Toggle(isOn: customStartEnabled) {
                    Text("自定义起算时间")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)

                Spacer()

                if customStartEnabled.wrappedValue {
                    DatePicker(
                        "",
                        selection: customStartDate,
                        in: ...Date(),
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.field)
                    .labelsHidden()
                    .controlSize(.small)
                } else if let start = presentation.cycleStart {
                    Text("默认：\(QuotaFormatters.shortDate(start))")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            HStack(spacing: 6) {
                Text("本机统计：\(QuotaFormatters.usd(presentation.localUsedUSD))")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
                Spacer()
                if let implied = presentation.impliedMaxUSD {
                    Button("填入推算 \(QuotaFormatters.usd(implied))") {
                        maxText.wrappedValue = formatEditableUSD(implied)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(provider.accent)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private func loadInitialFields(
        fivePres: QuotaStore.CycleUsagePresentation,
        weekPres: QuotaStore.CycleUsagePresentation
    ) {
        if abs(fivePres.extraUsedUSD) >= 0.01 {
            fiveUsedText = formatEditableUSD(fivePres.totalUsedUSD)
        }
        if let cap = fivePres.configuredMaxUSD {
            fiveMaxText = formatEditableUSD(cap)
        }
        if let customFive = fivePres.customCycleStart {
            fiveCustomStartEnabled = true
            fiveCustomStartDate = customFive
        } else if let autoFive = fivePres.cycleStart {
            fiveCustomStartDate = autoFive
        }

        if abs(weekPres.extraUsedUSD) >= 0.01 {
            weekUsedText = formatEditableUSD(weekPres.totalUsedUSD)
        }
        if let cap = weekPres.configuredMaxUSD {
            weekMaxText = formatEditableUSD(cap)
        }
        if let customWeek = weekPres.customCycleStart {
            weekCustomStartEnabled = true
            weekCustomStartDate = customWeek
        } else if let autoWeek = weekPres.cycleStart {
            weekCustomStartDate = autoWeek
        }
    }

    private func windowMeta(_ period: StatusQuotaPeriod, now: Date) -> (usedPercent: Double?, resetsAt: Date?) {
        switch provider {
        case .codex:
            guard let snap = store.codexSnapshot else { return (nil, nil) }
            if period == .fiveHours {
                return (snap.fiveHourRemainingPercent.map { max(0, 100 - $0) }, snap.fiveHourResetsAt)
            }
            return (snap.weeklyUsedPercent, snap.weeklyResetsAt)
        case .claude:
            let p: ClaudeQuotaPeriod = period == .fiveHours ? .fiveHours : .weekly
            let win = store.claudeSnapshot?.allModelsUnfiltered(p)
            return (win?.usedPercent, win?.resetsAt)
        case .agy:
            let key = period == .fiveHours ? "5h" : "weekly"
            let buckets = (store.currentAGYReading?.groups ?? [])
                .flatMap(\.activeBuckets)
                .filter { $0.window == key && store.currentAGYReading?.isValid($0, now: now) == true }
            let minRem = buckets.compactMap(\.remainingPercent).min()
            let reset = buckets.compactMap(\.resetsAt).filter { $0 > now }.min()
            return (minRem.map { max(0, 100 - $0) }, reset)
        }
    }

    private func parseUSD(_ text: String) -> Double? {
        let cleaned = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite, value >= 0 else { return nil }
        return value
    }

    private func formatEditableUSD(_ value: Double) -> String {
        value >= 10 ? String(format: "%.1f", value) : String(format: "%.2f", value)
    }
}

// MARK: - Inline Reminder Alarm Clock Editor

private struct ReminderAlarmEditorView: View {
    @ObservedObject var store: QuotaStore
    let onClose: () -> Void

    @State private var editingAlarmID: UUID?
    @State private var titleText: String = ""
    @State private var targetDate: Date = Date().addingTimeInterval(30 * 60)
    @State private var repeatRule: AlarmRepeatRule = .once

    private let quickTopics = ["续费订阅", "喝水休息", "检查账单", "下班打卡"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onClose) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text("返回")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Text("提醒小闹钟")
                    .font(.system(size: 12.5, weight: .semibold))

                Spacer()

                if editingAlarmID != nil {
                    Button("新建") { resetDraft() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    Color.clear.frame(width: 42, height: 1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().opacity(0.35)

            VStack(alignment: .leading, spacing: 10) {
                // Draft / Edit Card
                VStack(alignment: .leading, spacing: 8) {
                    Text(editingAlarmID == nil ? "添加新提醒" : "编辑提醒")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    TextField("输入提醒事项（如：续费账号 / 休息 5 分钟）", text: $titleText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))

                    HStack(spacing: 5) {
                        ForEach(quickTopics, id: \.self) { topic in
                            Button(topic) { titleText = topic }
                                .buttonStyle(.plain)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(titleText == topic ? Color.accentColor : Color.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(titleText == topic ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
                                )
                        }
                    }

                    HStack {
                        Text("提醒时间")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        DatePicker(
                            "",
                            selection: $targetDate,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .datePickerStyle(.field)
                        .labelsHidden()
                        .controlSize(.small)
                    }

                    HStack(spacing: 5) {
                        quickTimeButton("+15分") { targetDate = Date().addingTimeInterval(15 * 60) }
                        quickTimeButton("+1小时") { targetDate = Date().addingTimeInterval(60 * 60) }
                        quickTimeButton("明天9点") { setTomorrowNine() }
                        quickTimeButton("3天后") { addDaysFromNow(3) }
                        quickTimeButton("30天后") { addDaysFromNow(30) }
                    }

                    HStack {
                        Text("提醒方式")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $repeatRule) {
                            ForEach(AlarmRepeatRule.allCases, id: \.self) { rule in
                                Text(rule.title).tag(rule)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 215)
                    }

                    Text(repeatRule.detailDescription)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)

                    HStack(spacing: 8) {
                        Button("测试通知") {
                            let preview = ReminderAlarm(
                                title: titleText.isEmpty ? "定时提醒" : titleText,
                                targetDate: targetDate,
                                repeatRule: repeatRule
                            )
                            store.sendTestAlarmNotification(preview)
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)

                        Spacer()

                        if editingAlarmID != nil {
                            Button("取消编辑") { resetDraft() }
                                .controlSize(.small)
                                .buttonStyle(.bordered)
                        }

                        Button(editingAlarmID == nil ? "添加闹钟" : "保存修改") {
                            let alarm = ReminderAlarm(
                                id: editingAlarmID ?? UUID(),
                                title: titleText,
                                targetDate: targetDate,
                                repeatRule: repeatRule,
                                isEnabled: true
                            )
                            store.upsertAlarm(alarm)
                            resetDraft()
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }

                    if let notice = store.alarmDeliveryNotice {
                        HStack(spacing: 6) {
                            Text(notice)
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    store.dismissAlarmDeliveryNotice()
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 16)
                            }
                            .buttonStyle(.plain)
                            .help("关闭提示")
                        }
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )

                // Existing Alarms List
                if store.reminderAlarms.isEmpty {
                    Text("暂无闹钟，在上方选择事项与时间即可添加。")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 6)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(store.reminderAlarms) { alarm in
                                alarmRow(alarm)
                            }
                        }
                    }
                    .frame(maxHeight: 155)
                }
            }
            .padding(14)
        }
    }

    private func alarmRow(_ alarm: ReminderAlarm) -> some View {
        let now = Date()
        let nextFire = alarm.nextFireDate(after: now)
        let isEditingThis = editingAlarmID == alarm.id

        return HStack(spacing: 8) {
            Toggle(
                "",
                isOn: Binding<Bool>(
                    get: { alarm.isEnabled },
                    set: { _ in store.toggleAlarm(id: alarm.id) }
                )
            )
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.mini)

            Button {
                editingAlarmID = alarm.id
                titleText = alarm.title
                targetDate = alarm.targetDate
                repeatRule = alarm.repeatRule
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(alarm.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(alarm.isEnabled ? .primary : .secondary)
                            .lineLimit(1)
                        PillTag(text: alarm.repeatRule.title, tint: alarm.isEnabled ? .blue : .secondary)
                    }
                    Text(alarmScheduleCaption(alarm: alarm, nextFire: nextFire, now: now))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                if editingAlarmID == alarm.id { resetDraft() }
                store.deleteAlarm(id: alarm.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("删除闹钟")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isEditingThis ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor).opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isEditingThis ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: 0.6)
        )
    }

    private func alarmScheduleCaption(alarm: ReminderAlarm, nextFire: Date?, now: Date) -> String {
        guard alarm.isEnabled else {
            return alarm.lastTriggeredKey != nil ? "已提醒 · \(QuotaFormatters.shortDate(alarm.targetDate))" : "已暂停 · \(QuotaFormatters.shortDate(alarm.targetDate))"
        }
        guard let nextFire else { return QuotaFormatters.shortDate(alarm.targetDate) }
        if alarm.repeatRule == .beforeExpiry3Days {
            let days = alarm.remainingDaysUntilTarget(from: now)
            let dayText = days > 0 ? "目标剩\(days)天" : (days == 0 ? "今天到期" : "已过\(-days)天")
            return "\(QuotaFormatters.shortDate(nextFire)) 提醒 · \(dayText)"
        }
        return "\(QuotaFormatters.shortDate(nextFire)) · \(QuotaFormatters.countdown(until: nextFire, now: now))后"
    }

    private func quickTimeButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
        }
        .buttonStyle(.plain)
    }

    private func resetDraft() {
        editingAlarmID = nil
        titleText = ""
        targetDate = Date().addingTimeInterval(30 * 60)
        repeatRule = .once
    }

    private func setTomorrowNine() {
        let cal = Calendar.autoupdatingCurrent
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: Date()),
           let nine = cal.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) {
            targetDate = nine
        }
    }

    private func addDaysFromNow(_ days: Int) {
        let cal = Calendar.autoupdatingCurrent
        if let future = cal.date(byAdding: .day, value: days, to: Date()),
           let nine = cal.date(bySettingHour: 9, minute: 0, second: 0, of: future) {
            targetDate = nine
        }
    }
}

// MARK: - Inline Desktop 2×2 Widget Slot Customizer

private struct DesktopWidgetConfigView: View {
    @ObservedObject var store: QuotaStore
    let onClose: () -> Void

    @State private var selectedSlotIndex: Int = 0

    private let slotNames = ["左上圆环", "右上圆环", "左下圆环", "右下圆环"]

    private var allSelectableOptions: [DesktopWidgetSlotSelection] {
        var list = DesktopWidgetBuiltinSlot.allCases.map { DesktopWidgetSlotSelection.builtin($0) }
        list.append(contentsOf: store.availableAccountWidgetSlots())
        for harness in store.customHarnesses {
            list.append(.customHarness(id: harness.id))
        }
        for current in store.desktopWidgetSlots where !list.contains(current) {
            list.append(current)
        }
        return list
    }

    private var multiAccountCompareSlots: [DesktopWidgetSlotSelection]? {
        let codexAccts = store.orderedAccounts(for: .codex)
        let agyAccts = store.orderedAccounts(for: .agy)
        let claudeAccts = store.orderedAccounts(for: .claude)
        var picked: [DesktopWidgetSlotSelection] = []
        if codexAccts.count >= 2 {
            picked.append(.accountSlot(providerRaw: UsageProvider.codex.rawValue, accountID: codexAccts[0].id, metric: .weekly))
            picked.append(.accountSlot(providerRaw: UsageProvider.codex.rawValue, accountID: codexAccts[1].id, metric: .weekly))
        }
        if agyAccts.count >= 2 {
            picked.append(.accountSlot(providerRaw: UsageProvider.agy.rawValue, accountID: agyAccts[0].id, metric: .weekly))
            picked.append(.accountSlot(providerRaw: UsageProvider.agy.rawValue, accountID: agyAccts[1].id, metric: .weekly))
        }
        if picked.count < 4, claudeAccts.count >= 2 {
            picked.append(.accountSlot(providerRaw: UsageProvider.claude.rawValue, accountID: claudeAccts[0].id, metric: .weekly))
            picked.append(.accountSlot(providerRaw: UsageProvider.claude.rawValue, accountID: claudeAccts[1].id, metric: .weekly))
        }
        guard !picked.isEmpty else { return nil }
        if picked.count == 2 {
            if codexAccts.count >= 2 {
                picked.append(.builtin(.agyWeekly))
                picked.append(.builtin(.claudeWeekly))
            } else {
                picked.append(.builtin(.codexWeekly))
                picked.append(.builtin(.claudeWeekly))
            }
        }
        return Array(picked.prefix(4))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onClose) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text("返回")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Text("自定义桌面小窗")
                    .font(.system(size: 12.5, weight: .semibold))

                Spacer()

                Button("恢复默认") {
                    store.resetDesktopWidgetSlots()
                    store.desktopWidgetLabelMode = .iconAndValue
                    store.desktopWidgetValueMode = .remaining
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().opacity(0.35)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle(isOn: $store.showDesktopWidget) {
                        HStack(spacing: 6) {
                            Text("添加到桌面显示")
                                .font(.system(size: 12, weight: .semibold))
                            PillTag(
                                text: store.showDesktopWidget ? "已开启" : "未添加",
                                tint: store.showDesktopWidget ? .green : .secondary
                            )
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )

                // Clickable 2×2 interactive preview
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        previewCell(index: 0, label: "左上")
                        previewCell(index: 1, label: "右上")
                    }
                    HStack(spacing: 6) {
                        previewCell(index: 2, label: "左下")
                        previewCell(index: 3, label: "右下")
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 0.11, green: 0.13, blue: 0.27).opacity(0.65))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
                )

                HStack(spacing: 5) {
                    presetChip("默认三模型") {
                        store.resetDesktopWidgetSlots()
                    }
                    if let compareSlots = multiAccountCompareSlots {
                        presetChip("双号对比") {
                            store.desktopWidgetSlots = compareSlots
                        }
                    } else {
                        presetChip("双模型(周+5h)") {
                            store.desktopWidgetSlots = [
                                .builtin(.codexWeekly), .builtin(.codex5h),
                                .builtin(.claudeWeekly), .builtin(.claude5h),
                            ]
                        }
                    }
                    presetChip("额度+周期花费") {
                        store.desktopWidgetSlots = [
                            .builtin(.codexWeekly), .builtin(.claudeWeekly),
                            .builtin(.codexCycleSpend), .builtin(.claudeCycleSpend),
                        ]
                    }
                    presetChip("三模型+闹钟") {
                        store.desktopWidgetSlots = [
                            .builtin(.codexWeekly), .builtin(.claudeWeekly),
                            .builtin(.agyWeekly), .builtin(.nextAlarm),
                        ]
                    }
                }

                // 4 Slot Pickers (highlights currently selected slot in preview)
                VStack(spacing: 7) {
                    ForEach(0..<4, id: \.self) { index in
                        let current = index < store.desktopWidgetSlots.count
                            ? store.desktopWidgetSlots[index]
                            : DesktopWidgetSlotSelection.defaultSlots[index]
                        HStack {
                            Text(slotNames[index])
                                .font(.system(size: 11.5, weight: selectedSlotIndex == index ? .semibold : .medium))
                                .foregroundStyle(selectedSlotIndex == index ? Color.accentColor : .secondary)
                                .frame(width: 58, alignment: .leading)
                            Picker(
                                "",
                                selection: Binding<DesktopWidgetSlotSelection>(
                                    get: { current },
                                    set: {
                                        selectedSlotIndex = index
                                        store.setDesktopWidgetSlot($0, at: index)
                                    }
                                )
                            ) {
                                ForEach(allSelectableOptions, id: \.self) { option in
                                    Text(store.slotDisplayTitle(option)).tag(option)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selectedSlotIndex == index ? Color.accentColor.opacity(0.08) : Color.clear)
                        )
                    }
                }
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )

                // Style, Metric Mode & Drag/Position Controls
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("圆环样式")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $store.desktopWidgetLabelMode) {
                            ForEach(DesktopWidgetLabelMode.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 225)
                    }

                    HStack {
                        Text("比例口径")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $store.desktopWidgetValueMode) {
                            ForEach(DesktopWidgetValueMode.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 185)
                    }

                    HStack {
                        Toggle(isOn: $store.desktopWidgetFloating) {
                            Text("悬浮在所有窗口上方（可直接拖拽小窗）")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Spacer()

                        Button("重置位置") {
                            store.showDesktopWidget = true
                            store.resetDesktopWidgetPosition()
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )

                HStack {
                    Button("打开外部模型接入目录…") {
                        store.openCustomHarnessesFolder()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)

                    Spacer()

                    Button("完成", action: onClose)
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(14)
        }
    }

    private func previewBrandIcon(for selection: DesktopWidgetSlotSelection) -> BrandIcon? {
        switch selection {
        case .builtin(.codexWeekly), .builtin(.codex5h), .builtin(.codexCycleSpend), .builtin(.codex5hSpend):
            return .openai
        case .builtin(.claudeWeekly), .builtin(.claude5h), .builtin(.claudeSonnet), .builtin(.claudeCycleSpend), .builtin(.claude5hSpend):
            return .claude
        case .builtin(.agyWeekly), .builtin(.agy5h):
            return .antigravity
        case .builtin(.active5h):
            return BrandIcon.forProvider(store.selectedTabProvider)
        case .builtin(.nextAlarm), .builtin(.empty):
            return nil
        case let .customHarness(id):
            if let harness = store.customHarnesses.first(where: { $0.id == id }) {
                return BrandIcon.match(id: harness.id, name: harness.name)
            }
            return BrandIcon.match(id: id, name: id)
        case let .accountSlot(providerRaw, _, _):
            return UsageProvider(rawValue: providerRaw).map { BrandIcon.forProvider($0) }
        }
    }

    private func previewCell(index: Int, label: String) -> some View {
        let selection = index < store.desktopWidgetSlots.count
            ? store.desktopWidgetSlots[index]
            : DesktopWidgetSlotSelection.defaultSlots[index]
        let isSelected = selectedSlotIndex == index
        let brand = previewBrandIcon(for: selection)
        return Button {
            selectedSlotIndex = index
        } label: {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.55))
                if let brand {
                    BrandIconView(icon: brand, size: 11.5, onDarkSurface: true, opacity: 0.95)
                }
                Text(store.slotShortTag(selection))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.18) : Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.85) : Color.clear, lineWidth: 1.0)
            )
        }
        .buttonStyle(.plain)
    }

    private func presetChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.8, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Small UI Atoms

private func healthColor(remaining: Double, fallback: Color) -> Color {
    if remaining <= 15 { return Color(red: 0.94, green: 0.27, blue: 0.27) }
    if remaining <= 35 { return Color(red: 0.95, green: 0.60, blue: 0.14) }
    return fallback
}

private struct PillTag: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.14)))
    }
}

private struct CompactToolbarIcon: View {
    let systemName: String
    var tint: Color? = nil
    var isDimmed: Bool = false
    let helpText: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint ?? (hovered ? Color.primary : Color.secondary))
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(hovered ? Color.primary.opacity(0.09) : Color.clear)
                )
                .opacity(isDimmed ? 0.45 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(helpText)
    }
}

private struct FooterPillButton: View {
    let title: String
    let systemName: String
    var trailingChevron: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                if trailingChevron {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .opacity(0.65)
                }
            }
            .foregroundStyle(hovered ? Color.primary : Color.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.09) : Color.primary.opacity(0.04))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(disabled)
        .onHover { hovered = $0 }
    }
}

private struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}

private struct LabeledControl<Control: View>: View {
    let title: String
    @ViewBuilder let control: () -> Control

    init(_ title: String, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.control = control
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            control()
        }
    }
}
