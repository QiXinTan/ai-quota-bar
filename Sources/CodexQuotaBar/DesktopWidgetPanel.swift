import AppKit
import CodexQuotaCore
import SwiftUI

@MainActor
final class DesktopWidgetController: NSObject, NSWindowDelegate {
    private static let originKey = "desktopWidgetOriginV1"
    private static let widgetSize = NSSize(width: 164, height: 164)

    private let store: QuotaStore
    private let onOpenPopover: (UsageProvider?, String?) -> Void
    private let onCustomizeWidget: () -> Void
    private var panel: DesktopWidgetPanel?

    init(
        store: QuotaStore,
        onOpenPopover: @escaping (UsageProvider?, String?) -> Void,
        onCustomizeWidget: @escaping () -> Void
    ) {
        self.store = store
        self.onOpenPopover = onOpenPopover
        self.onCustomizeWidget = onCustomizeWidget
        super.init()
    }

    func syncWithStore() {
        if store.showDesktopWidget {
            showOrUpdate()
        } else {
            hide()
        }
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    func resetPosition() {
        UserDefaults.standard.removeObject(forKey: Self.originKey)
        let target = defaultOrigin(size: Self.widgetSize)
        if let panel {
            panel.setFrameOrigin(target)
        }
    }

    private func showOrUpdate() {
        if let panel {
            applyLevel(to: panel)
            panel.orderFront(nil)
            return
        }

        let size = Self.widgetSize
        let origin = savedOrDefaultOrigin(size: size)
        let rect = NSRect(origin: origin, size: size)

        let p = DesktopWidgetPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovable = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.delegate = self
        p.onDragMoved = { [weak self] origin in
            self?.persistOrigin(origin)
        }
        p.onSingleClickAtWindowPoint = { [weak self] point, clickCount in
            self?.handleLeftClick(atWindowPoint: point, clickCount: clickCount)
        }
        applyLevel(to: p)

        let rootView = DesktopWidgetView(store: store)
        let hosting = RightClickWidgetHostingView(
            rootView: rootView,
            onBuildContextMenu: { [weak self] point in
                self?.buildContextMenu(atWindowPoint: point) ?? NSMenu()
            }
        )
        hosting.frame = NSRect(origin: .zero, size: size)
        p.contentView = hosting
        p.orderFront(nil)
        panel = p
    }

    private func applyLevel(to window: NSWindow) {
        if store.desktopWidgetFloating {
            window.level = .floating
        } else {
            // Sits directly above wallpaper / desktop icons just like native macOS desktop widgets.
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard let origin = panel?.frame.origin else { return }
        persistOrigin(origin)
    }

    private func persistOrigin(_ origin: NSPoint) {
        UserDefaults.standard.set(NSStringFromPoint(origin), forKey: Self.originKey)
    }

    private func savedOrDefaultOrigin(size: NSSize) -> NSPoint {
        if let raw = UserDefaults.standard.string(forKey: Self.originKey) {
            let saved = NSPointFromString(raw)
            let onScreen = NSScreen.screens.contains { screen in
                screen.visibleFrame.insetBy(dx: -size.width * 0.5, dy: -size.height * 0.5).contains(saved)
            }
            if onScreen { return saved }
        }
        return defaultOrigin(size: size)
    }

    private func defaultOrigin(size: NSSize) -> NSPoint {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(
            x: visible.maxX - size.width - 24,
            y: visible.maxY - size.height - 24
        )
    }

    // MARK: - Deterministic Coordinate Hit-Testing (Never Blocks Dragging)

    private func handleLeftClick(atWindowPoint point: NSPoint, clickCount: Int) {
        let swiftY = Self.widgetSize.height - point.y

        // Top-right hover "自定义" pill hit area
        if point.x >= 96 && point.x <= 160 && swiftY >= 2 && swiftY <= 23 {
            onCustomizeWidget()
            return
        }

        if let index = slotIndex(atWindowPoint: point) {
            let selection = slotSelection(at: index)
            switch selection {
            case .builtin(.empty):
                onCustomizeWidget()
            case let .customHarness(id) where !store.customHarnesses.contains(where: { $0.id == id }):
                onCustomizeWidget()
            case let .accountSlot(providerRaw, accountID, _):
                onOpenPopover(UsageProvider(rawValue: providerRaw), accountID)
            default:
                onOpenPopover(provider(for: selection), nil)
            }
            return
        }

        if clickCount >= 2 {
            onCustomizeWidget()
        }
    }

    private func slotIndex(atWindowPoint point: NSPoint) -> Int? {
        let swiftY = Self.widgetSize.height - point.y
        let col: Int?
        if (17...75).contains(point.x) {
            col = 0
        } else if (89...147).contains(point.x) {
            col = 1
        } else {
            col = nil
        }

        let row: Int?
        if (17...75).contains(swiftY) {
            row = 0
        } else if (89...147).contains(swiftY) {
            row = 1
        } else {
            row = nil
        }

        guard let row, let col else { return nil }
        return row * 2 + col
    }

    private func slotSelection(at index: Int) -> DesktopWidgetSlotSelection {
        let configured = store.desktopWidgetSlots
        if index < configured.count {
            return configured[index]
        }
        return DesktopWidgetSlotSelection.defaultSlots[index]
    }

    private func provider(for selection: DesktopWidgetSlotSelection) -> UsageProvider? {
        switch selection {
        case .builtin(.codexWeekly), .builtin(.codex5h), .builtin(.codexCycleSpend), .builtin(.codex5hSpend):
            return .codex
        case .builtin(.claudeWeekly), .builtin(.claude5h), .builtin(.claudeSonnet), .builtin(.claudeCycleSpend), .builtin(.claude5hSpend):
            return .claude
        case .builtin(.agyWeekly), .builtin(.agy5h):
            return .agy
        case .builtin(.active5h):
            return store.selectedTabProvider
        case let .accountSlot(providerRaw, _, _):
            return UsageProvider(rawValue: providerRaw)
        case .builtin(.nextAlarm), .builtin(.empty), .customHarness:
            return nil
        }
    }

    // MARK: - Rich Context Menu (Per-Ring Slot Replacement + Display Modes + Level)

    private func buildContextMenu(atWindowPoint point: NSPoint) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let slotNames = ["左上圆环", "右上圆环", "左下圆环", "右下圆环"]
        if let hitIndex = slotIndex(atWindowPoint: point) {
            let hitItem = NSMenuItem(title: "修改当前圆环（\(slotNames[hitIndex])）", action: nil, keyEquivalent: "")
            hitItem.submenu = makeSlotSelectionSubmenu(for: hitIndex)
            menu.addItem(hitItem)
            menu.addItem(.separator())
        }

        let customizeItem = NSMenuItem(title: "自定义桌面小窗…", action: #selector(menuCustomizeWidget), keyEquivalent: "")
        customizeItem.target = self
        menu.addItem(customizeItem)

        let allSlotsItem = NSMenuItem(title: "调整 4 个圆环内容", action: nil, keyEquivalent: "")
        let allSlotsMenu = NSMenu()
        allSlotsMenu.autoenablesItems = false
        for idx in 0..<4 {
            let current = slotSelection(at: idx)
            let subItem = NSMenuItem(title: "\(slotNames[idx])：\(store.slotShortTag(current))", action: nil, keyEquivalent: "")
            subItem.submenu = makeSlotSelectionSubmenu(for: idx)
            allSlotsMenu.addItem(subItem)
        }
        allSlotsItem.submenu = allSlotsMenu
        menu.addItem(allSlotsItem)

        let labelStyleItem = NSMenuItem(title: "圆环显示样式", action: nil, keyEquivalent: "")
        let labelMenu = NSMenu()
        labelMenu.autoenablesItems = false
        for mode in DesktopWidgetLabelMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(menuSelectLabelMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = store.desktopWidgetLabelMode == mode ? .on : .off
            labelMenu.addItem(item)
        }
        labelStyleItem.submenu = labelMenu
        menu.addItem(labelStyleItem)

        let valueModeItem = NSMenuItem(title: "百分比口径", action: nil, keyEquivalent: "")
        let valueMenu = NSMenu()
        valueMenu.autoenablesItems = false
        for mode in DesktopWidgetValueMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(menuSelectValueMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = store.desktopWidgetValueMode == mode ? .on : .off
            valueMenu.addItem(item)
        }
        valueModeItem.submenu = valueMenu
        menu.addItem(valueModeItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开主面板", action: #selector(menuOpenPopover), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let refreshItem = NSMenuItem(title: "立即刷新额度", action: #selector(menuRefreshAll), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let desktopLevel = NSMenuItem(title: "嵌入桌面层（系统小组件样式）", action: #selector(menuSetDesktopLevel), keyEquivalent: "")
        desktopLevel.target = self
        desktopLevel.state = store.desktopWidgetFloating ? .off : .on
        menu.addItem(desktopLevel)

        let floatingLevel = NSMenuItem(title: "悬浮在所有窗口上方", action: #selector(menuSetFloatingLevel), keyEquivalent: "")
        floatingLevel.target = self
        floatingLevel.state = store.desktopWidgetFloating ? .on : .off
        menu.addItem(floatingLevel)

        let resetPosItem = NSMenuItem(title: "重置小窗到默认位置", action: #selector(menuResetPosition), keyEquivalent: "")
        resetPosItem.target = self
        menu.addItem(resetPosItem)

        menu.addItem(.separator())

        let hideItem = NSMenuItem(title: "隐藏桌面小窗", action: #selector(menuHideWidget), keyEquivalent: "")
        hideItem.target = self
        menu.addItem(hideItem)

        return menu
    }

    private func makeSlotSelectionSubmenu(for slotIndex: Int) -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        let current = slotSelection(at: slotIndex)

        var options = DesktopWidgetBuiltinSlot.allCases.map { DesktopWidgetSlotSelection.builtin($0) }
        for harness in store.customHarnesses {
            options.append(.customHarness(id: harness.id))
        }

        for option in options {
            let item = NSMenuItem(title: store.slotDisplayTitle(option), action: #selector(menuAssignSlot(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = SlotAssignmentBox(slotIndex: slotIndex, selection: option)
            item.state = current == option ? .on : .off
            sub.addItem(item)
        }

        let accountSlots = store.availableAccountWidgetSlots()
        if !accountSlots.isEmpty {
            sub.addItem(.separator())
            let header = NSMenuItem(title: "按账号单独绑定", action: nil, keyEquivalent: "")
            header.isEnabled = false
            sub.addItem(header)
            for option in accountSlots {
                let item = NSMenuItem(title: store.slotDisplayTitle(option), action: #selector(menuAssignSlot(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = SlotAssignmentBox(slotIndex: slotIndex, selection: option)
                item.state = current == option ? .on : .off
                sub.addItem(item)
            }
        }
        return sub
    }

    @objc private func menuAssignSlot(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? SlotAssignmentBox else { return }
        store.setDesktopWidgetSlot(box.selection, at: box.slotIndex)
    }

    @objc private func menuSelectLabelMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = DesktopWidgetLabelMode(rawValue: raw) else { return }
        store.desktopWidgetLabelMode = mode
    }

    @objc private func menuSelectValueMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = DesktopWidgetValueMode(rawValue: raw) else { return }
        store.desktopWidgetValueMode = mode
    }

    @objc private func menuCustomizeWidget() { onCustomizeWidget() }
    @objc private func menuOpenPopover() { onOpenPopover(nil, nil) }
    @objc private func menuRefreshAll() { store.refreshAllManual() }
    @objc private func menuSetDesktopLevel() { store.desktopWidgetFloating = false }
    @objc private func menuSetFloatingLevel() { store.desktopWidgetFloating = true }
    @objc private func menuResetPosition() { resetPosition() }
    @objc private func menuHideWidget() { store.showDesktopWidget = false }
}

private final class SlotAssignmentBox: NSObject {
    let slotIndex: Int
    let selection: DesktopWidgetSlotSelection

    init(slotIndex: Int, selection: DesktopWidgetSlotSelection) {
        self.slotIndex = slotIndex
        self.selection = selection
    }
}

private final class DesktopWidgetPanel: NSPanel {
    var onDragMoved: ((NSPoint) -> Void)?
    var onSingleClickAtWindowPoint: ((NSPoint, Int) -> Void)?

    private var pendingLeftDown: NSEvent?
    private var dragStartMouseLocation: NSPoint = .zero
    private var dragStartWindowOrigin: NSPoint = .zero
    private var isDraggingWindow = false
    private var didPushDragCursor = false

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown where !event.modifierFlags.contains(.control):
            pendingLeftDown = event
            dragStartMouseLocation = NSEvent.mouseLocation
            dragStartWindowOrigin = frame.origin
            isDraggingWindow = false
            return

        case .leftMouseDragged where pendingLeftDown != nil || isDraggingWindow:
            let current = NSEvent.mouseLocation
            let dx = current.x - dragStartMouseLocation.x
            let dy = current.y - dragStartMouseLocation.y

            if !isDraggingWindow && hypot(dx, dy) >= 3.5 {
                isDraggingWindow = true
                pendingLeftDown = nil
                if !didPushDragCursor {
                    NSCursor.closedHand.push()
                    didPushDragCursor = true
                }
            }

            if isDraggingWindow {
                let candidate = NSPoint(
                    x: dragStartWindowOrigin.x + dx,
                    y: dragStartWindowOrigin.y + dy
                )
                let clamped = clampOriginToScreens(candidate, windowSize: frame.size)
                setFrameOrigin(clamped)
                onDragMoved?(clamped)
            }
            return

        case .leftMouseUp where isDraggingWindow || pendingLeftDown != nil:
            if isDraggingWindow {
                isDraggingWindow = false
                if didPushDragCursor {
                    NSCursor.pop()
                    didPushDragCursor = false
                }
                onDragMoved?(frame.origin)
                return
            }

            pendingLeftDown = nil
            onSingleClickAtWindowPoint?(event.locationInWindow, event.clickCount)
            return

        default:
            super.sendEvent(event)
        }
    }

    private func clampOriginToScreens(_ origin: NSPoint, windowSize: NSSize) -> NSPoint {
        let frames = NSScreen.screens.map(\.visibleFrame)
        guard !frames.isEmpty else { return origin }
        let minVisibleMargin: CGFloat = 44
        let candidateRect = NSRect(origin: origin, size: windowSize)

        let stillVisible = frames.contains { screenFrame in
            let inter = screenFrame.intersection(candidateRect)
            return !inter.isNull && inter.width >= minVisibleMargin && inter.height >= minVisibleMargin
        }
        if stillVisible { return origin }

        // Keep at least 44pt inside the nearest screen's visible bounds
        let targetScreen = frames.min { a, b in
            let da = hypot(candidateRect.midX - a.midX, candidateRect.midY - a.midY)
            let db = hypot(candidateRect.midX - b.midX, candidateRect.midY - b.midY)
            return da < db
        } ?? frames[0]

        let clampedX = min(
            max(origin.x, targetScreen.minX - windowSize.width + minVisibleMargin),
            targetScreen.maxX - minVisibleMargin
        )
        let clampedY = min(
            max(origin.y, targetScreen.minY - windowSize.height + minVisibleMargin),
            targetScreen.maxY - minVisibleMargin
        )
        return NSPoint(x: clampedX, y: clampedY)
    }
}

private final class RightClickWidgetHostingView<Content: View>: NSHostingView<Content> {
    private let onBuildContextMenu: (NSPoint) -> NSMenu

    init(rootView: Content, onBuildContextMenu: @escaping (NSPoint) -> NSMenu) {
        self.onBuildContextMenu = onBuildContextMenu
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init(rootView: Content) {
        fatalError("init(rootView:) has not been implemented")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let menu = onBuildContextMenu(point)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

// MARK: - 2×2 Desktop Glass Ring Widget View

private struct DesktopWidgetView: View {
    @ObservedObject var store: QuotaStore

    @State private var widgetHovered = false

    fileprivate struct RingSlot {
        let title: String
        let symbolName: String
        let brandIcon: BrandIcon?
        let centerValueText: String?
        let fillFraction: Double?
        let healthPercent: Double?
        let accent: Color
        let badgeSymbol: String?
        let accountSubTag: String?
        let isEstimated: Bool
        let tooltip: String
        let isEmptySlot: Bool

        init(
            title: String,
            symbolName: String,
            brandIcon: BrandIcon?,
            centerValueText: String?,
            fillFraction: Double?,
            healthPercent: Double?,
            accent: Color,
            badgeSymbol: String?,
            accountSubTag: String? = nil,
            isEstimated: Bool = false,
            tooltip: String,
            isEmptySlot: Bool
        ) {
            self.title = title
            self.symbolName = symbolName
            self.brandIcon = brandIcon
            self.centerValueText = centerValueText
            self.fillFraction = fillFraction
            self.healthPercent = healthPercent
            self.accent = accent
            self.badgeSymbol = badgeSymbol
            self.accountSubTag = accountSubTag
            self.isEstimated = isEstimated
            self.tooltip = tooltip
            self.isEmptySlot = isEmptySlot
        }
    }

    var body: some View {
        let now = Date()
        let configured = store.desktopWidgetSlots
        let slots = (0..<4).map { idx -> RingSlot in
            let selection = idx < configured.count ? configured[idx] : DesktopWidgetSlotSelection.defaultSlots[idx]
            return resolveSlot(selection, now: now)
        }

        ZStack {
            DesktopGlassBackground()

            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.14, green: 0.17, blue: 0.34).opacity(0.42),
                            Color(red: 0.08, green: 0.10, blue: 0.22).opacity(0.55),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            LazyVGrid(
                columns: [
                    GridItem(.fixed(58), spacing: 14),
                    GridItem(.fixed(58), spacing: 14),
                ],
                spacing: 14
            ) {
                ForEach(0..<4, id: \.self) { index in
                    WidgetRingCell(
                        slot: slots[index],
                        labelMode: store.desktopWidgetLabelMode,
                        widgetHovered: widgetHovered
                    )
                }
            }
            .padding(17)

            // Subtle hover affordance: drag grip indicator + 1-click "自定义" pill (top-right)
            if widgetHovered {
                VStack {
                    HStack {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .padding(.leading, 14)

                        Spacer()

                        HStack(spacing: 3) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 8, weight: .semibold))
                            Text("自定义")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.white.opacity(0.92))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule()
                                .fill(Color.black.opacity(0.45))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5)
                                )
                        )
                        .padding(.trailing, 10)
                    }
                    .padding(.top, 5)
                    Spacer()
                }
                .transition(.opacity.animation(.easeOut(duration: 0.14)))
            }
        }
        .frame(width: 164, height: 164)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(widgetHovered ? 0.44 : 0.30),
                            Color.white.opacity(widgetHovered ? 0.16 : 0.08),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: widgetHovered ? 1.0 : 0.8
                )
        )
        .onHover { hovering in
            widgetHovered = hovering
        }
    }

    private func resolveSlot(_ selection: DesktopWidgetSlotSelection, now: Date) -> RingSlot {
        let showUsed = store.desktopWidgetValueMode == .used

        switch selection {
        case .builtin(.empty):
            return RingSlot(
                title: "添加内容",
                symbolName: "plus",
                brandIcon: nil,
                centerValueText: nil,
                fillFraction: nil,
                healthPercent: nil,
                accent: .white.opacity(0.25),
                badgeSymbol: nil,
                tooltip: "空槽位：点击或右键可自定义展示内容",
                isEmptySlot: true
            )

        case .builtin(.codexWeekly):
            let activeID = store.activeAccountID(for: .codex)
            let snap = store.codexSnapshot(forAccount: activeID)
            let pct = snap.flatMap { $0.isWeeklyActive(at: now) ? $0.weeklyRemainingPercent : nil }
            let acctLabel = activeID.map { " (\(store.accountShortLabel($0, for: .codex)))" } ?? ""
            return makeQuotaSlot(
                title: "Codex", symbol: "terminal", brandIcon: .openai, remainingPercent: pct, showUsed: showUsed,
                accent: Color(red: 0.72, green: 0.80, blue: 1.0), badge: nil,
                detailPrefix: "Codex\(acctLabel) 每周"
            )

        case .builtin(.codex5h):
            let activeID = store.activeAccountID(for: .codex)
            let snap = store.codexSnapshot(forAccount: activeID)
            let pct = snap.flatMap { $0.isFiveHourActive(at: now) ? $0.fiveHourRemainingPercent : nil }
            let acctLabel = activeID.map { " (\(store.accountShortLabel($0, for: .codex)))" } ?? ""
            return makeQuotaSlot(
                title: "CX·5h", symbol: "terminal", brandIcon: .openai, remainingPercent: pct, showUsed: showUsed,
                accent: Color(red: 0.65, green: 0.86, blue: 1.0), badge: "bolt.fill",
                detailPrefix: "Codex\(acctLabel) 5 小时"
            )

        case .builtin(.claudeWeekly):
            let activeID = store.activeAccountID(for: .claude)
            let pct = store.claudeSnapshot(forAccount: activeID)?.allModels(.weekly, at: now)?.remainingPercent
            let acctLabel = activeID.map { " (\(store.accountShortLabel($0, for: .claude)))" } ?? ""
            return makeQuotaSlot(
                title: "Claude", symbol: "sparkles", brandIcon: .claude, remainingPercent: pct, showUsed: showUsed,
                accent: Color(red: 0.96, green: 0.78, blue: 0.68), badge: nil,
                detailPrefix: "Claude\(acctLabel) 每周"
            )

        case .builtin(.claude5h):
            let activeID = store.activeAccountID(for: .claude)
            let pct = store.claudeSnapshot(forAccount: activeID)?.allModels(.fiveHours, at: now)?.remainingPercent
            let acctLabel = activeID.map { " (\(store.accountShortLabel($0, for: .claude)))" } ?? ""
            return makeQuotaSlot(
                title: "CL·5h", symbol: "sparkles", brandIcon: .claude, remainingPercent: pct, showUsed: showUsed,
                accent: Color(red: 0.98, green: 0.76, blue: 0.56), badge: "bolt.fill",
                detailPrefix: "Claude\(acctLabel) 5 小时"
            )

        case .builtin(.claudeSonnet):
            let activeID = store.activeAccountID(for: .claude)
            let pct = store.claudeSnapshot(forAccount: activeID)?.windows
                .first { $0.period == .weekly && $0.scope != nil && $0.isCurrent(at: now) }?
                .remainingPercent
            let acctLabel = activeID.map { " (\(store.accountShortLabel($0, for: .claude)))" } ?? ""
            return makeQuotaSlot(
                title: "Fable", symbol: "wand.and.stars", brandIcon: .claude, remainingPercent: pct, showUsed: showUsed,
                accent: Color(red: 0.96, green: 0.74, blue: 0.84), badge: nil,
                detailPrefix: "Claude\(acctLabel) Fable"
            )

        case .builtin(.agyWeekly):
            guard store.showsAntigravity else {
                return RingSlot(
                    title: "AGY", symbolName: "atom", brandIcon: .antigravity, centerValueText: nil,
                    fillFraction: nil, healthPercent: nil, accent: .white.opacity(0.25),
                    badgeSymbol: nil, tooltip: "未检测到 Antigravity（右键或点击“自定义”可替换）", isEmptySlot: true
                )
            }
            let activeID = store.activeAccountID(for: .agy)
            let pct = store.agyReading(forAccount: activeID, routedOnly: false).flatMap { reading -> Double? in
                reading.groups.flatMap(\.activeBuckets)
                    .filter { $0.window == "weekly" && reading.isValid($0, now: now) }
                    .compactMap(\.remainingPercent).min()
            }
            let acctLabel = activeID.map { " (\(store.accountShortLabel($0, for: .agy)))" } ?? ""
            return makeQuotaSlot(
                title: "AGY", symbol: "atom", brandIcon: .antigravity, remainingPercent: pct, showUsed: showUsed,
                accent: Color(red: 0.82, green: 0.76, blue: 1.0), badge: nil,
                detailPrefix: "AGY\(acctLabel) 每周最低"
            )

        case .builtin(.agy5h):
            guard store.showsAntigravity else {
                return RingSlot(
                    title: "AGY·5h", symbolName: "atom", brandIcon: .antigravity, centerValueText: nil,
                    fillFraction: nil, healthPercent: nil, accent: .white.opacity(0.25),
                    badgeSymbol: nil, tooltip: "未检测到 Antigravity（右键或点击“自定义”可替换）", isEmptySlot: true
                )
            }
            let activeID = store.activeAccountID(for: .agy)
            let pct = store.agyReading(forAccount: activeID, routedOnly: false).flatMap { reading -> Double? in
                reading.groups.flatMap(\.activeBuckets)
                    .filter { $0.window == "5h" && reading.isValid($0, now: now) }
                    .compactMap(\.remainingPercent).min()
            }
            let acctLabel = activeID.map { " (\(store.accountShortLabel($0, for: .agy)))" } ?? ""
            return makeQuotaSlot(
                title: "AGY·5h", symbol: "atom", brandIcon: .antigravity, remainingPercent: pct, showUsed: showUsed,
                accent: Color(red: 0.75, green: 0.82, blue: 1.0), badge: "bolt.fill",
                detailPrefix: "AGY\(acctLabel) 5 小时"
            )

        case .builtin(.active5h):
            let target = store.selectedTabProvider
            let activeID = store.activeAccountID(for: target)
            let pct: Double? = {
                switch target {
                case .codex:
                    return store.codexSnapshot(forAccount: activeID).flatMap { $0.isFiveHourActive(at: now) ? $0.fiveHourRemainingPercent : nil }
                case .claude:
                    return store.claudeSnapshot(forAccount: activeID)?.allModels(.fiveHours, at: now)?.remainingPercent
                case .agy:
                    guard let reading = store.agyReading(forAccount: activeID, routedOnly: false) else { return nil }
                    return reading.groups.flatMap(\.activeBuckets)
                        .filter { $0.window == "5h" && reading.isValid($0, now: now) }
                        .compactMap(\.remainingPercent).min()
                }
            }()
            return makeQuotaSlot(
                title: "\(target.shortTitle) 5h", symbol: "bolt.fill", brandIcon: BrandIcon.forProvider(target),
                remainingPercent: pct, showUsed: showUsed,
                accent: Color(red: 0.74, green: 0.93, blue: 0.86), badge: "bolt.fill",
                detailPrefix: "\(target.shortTitle) 5 小时窗口"
            )

        case .builtin(.codexCycleSpend):
            let activeID = store.activeAccountID(for: .codex)
            let snap = store.codexSnapshot(forAccount: activeID)
            let pres = store.cyclePresentation(for: .codex, period: .weekly, usedPercent: snap?.weeklyUsedPercent, resetsAt: snap?.weeklyResetsAt, accountID: activeID, now: now)
            return makeSpendSlot(provider: .codex, periodLabel: "本周", title: "CX·$", pres: pres, remainingPct: snap?.weeklyRemainingPercent, badge: nil)

        case .builtin(.claudeCycleSpend):
            let activeID = store.activeAccountID(for: .claude)
            let win = store.claudeSnapshot(forAccount: activeID)?.allModels(.weekly, at: now)
            let pres = store.cyclePresentation(for: .claude, period: .weekly, usedPercent: win?.usedPercent, resetsAt: win?.resetsAt, accountID: activeID, now: now)
            return makeSpendSlot(provider: .claude, periodLabel: "本周", title: "CL·$", pres: pres, remainingPct: win?.remainingPercent, badge: nil)

        case .builtin(.codex5hSpend):
            let activeID = store.activeAccountID(for: .codex)
            let snap = store.codexSnapshot(forAccount: activeID)
            let used = snap?.fiveHourRemainingPercent.map { max(0, 100 - $0) }
            let pres = store.cyclePresentation(for: .codex, period: .fiveHours, usedPercent: used, resetsAt: snap?.fiveHourResetsAt, accountID: activeID, now: now)
            return makeSpendSlot(provider: .codex, periodLabel: "5h", title: "CX5h$", pres: pres, remainingPct: snap?.fiveHourRemainingPercent, badge: "bolt.fill")

        case .builtin(.claude5hSpend):
            let activeID = store.activeAccountID(for: .claude)
            let win = store.claudeSnapshot(forAccount: activeID)?.allModels(.fiveHours, at: now)
            let pres = store.cyclePresentation(for: .claude, period: .fiveHours, usedPercent: win?.usedPercent, resetsAt: win?.resetsAt, accountID: activeID, now: now)
            return makeSpendSlot(provider: .claude, periodLabel: "5h", title: "CL5h$", pres: pres, remainingPct: win?.remainingPercent, badge: "bolt.fill")

        case let .accountSlot(providerRaw, accountID, metric):
            guard let provider = UsageProvider(rawValue: providerRaw) else {
                return RingSlot(
                    title: "账号", symbolName: "person.circle", brandIcon: nil, centerValueText: "—",
                    fillFraction: nil, healthPercent: nil, accent: .white.opacity(0.25),
                    badgeSymbol: nil, tooltip: "无效账号槽位（点击可重新配置）", isEmptySlot: true
                )
            }
            let shortName = store.accountShortLabel(accountID, for: provider)
            let widgetTag = store.accountWidgetTag(accountID, for: provider)
            let isLive = store.isAccountActive(accountID, for: provider)
            let stateWord = isLive ? "活跃" : "缓存"
            let baseAccent: Color = {
                switch provider {
                case .codex: return metric == .fiveHours ? Color(red: 0.65, green: 0.86, blue: 1.0) : Color(red: 0.72, green: 0.80, blue: 1.0)
                case .claude: return metric == .fiveHours ? Color(red: 0.98, green: 0.76, blue: 0.56) : Color(red: 0.96, green: 0.78, blue: 0.68)
                case .agy: return metric == .fiveHours ? Color(red: 0.75, green: 0.82, blue: 1.0) : Color(red: 0.82, green: 0.76, blue: 1.0)
                }
            }()
            if metric == .cycleSpend {
                let (usedPct, remPct, resetsAt): (Double?, Double?, Date?) = {
                    switch provider {
                    case .codex:
                        let s = store.codexSnapshot(forAccount: accountID)
                        return (s?.weeklyUsedPercent, s?.weeklyRemainingPercent, s?.weeklyResetsAt)
                    case .claude:
                        let w = store.claudeSnapshot(forAccount: accountID)?.allModels(.weekly, at: now)
                        return (w?.usedPercent, w?.remainingPercent, w?.resetsAt)
                    case .agy:
                        let r = store.agyReading(forAccount: accountID, routedOnly: false)
                        let rem = r?.groups.flatMap(\.activeBuckets)
                            .filter { $0.window == "weekly" && (r?.isValid($0, now: now) ?? false) }
                            .compactMap(\.remainingPercent).min()
                        let res = store.cycleWindowBounds(for: .agy, period: .weekly, accountID: accountID, now: now)?.resetsAt
                        return (rem.map { max(0, 100 - $0) }, rem, res)
                    }
                }()
                let pres = store.cyclePresentation(for: provider, period: .weekly, usedPercent: usedPct, resetsAt: resetsAt, accountID: accountID, now: now)
                return makeSpendSlot(
                    provider: provider,
                    periodLabel: "[\(shortName)] 本周",
                    title: widgetTag,
                    pres: pres,
                    remainingPct: remPct,
                    badge: nil,
                    accountSubTag: widgetTag
                )
            }
            let qPeriod: QuotaWindowPeriod = metric == .fiveHours ? .fiveHours : .weekly
            let proj: QuotaWindowProjection
            switch provider {
            case .codex: proj = store.codexProjection(forAccount: accountID, period: qPeriod, now: now)
            case .claude: proj = store.claudeProjection(forAccount: accountID, period: qPeriod, now: now)
            case .agy: proj = store.agyProjection(forAccount: accountID, period: qPeriod, now: now)
            }
            return makeQuotaSlot(
                title: widgetTag,
                symbol: "person.circle",
                brandIcon: BrandIcon.forProvider(provider),
                remainingPercent: proj.effectiveRemainingPercent,
                showUsed: showUsed && !proj.isEstimated,
                accent: proj.isEstimated ? Color(red: 0.48, green: 0.90, blue: 0.78) : (isLive ? baseAccent : baseAccent.opacity(0.75)),
                badge: metric == .fiveHours ? "bolt.fill" : nil,
                accountSubTag: widgetTag,
                isEstimated: proj.isEstimated,
                customTooltip: "\(provider.shortTitle) [\(shortName)·\(stateWord)] \(proj.detailExplanation)",
                detailPrefix: "\(provider.shortTitle) [\(shortName)·\(stateWord)] \(metric == .fiveHours ? "5 小时" : "每周")"
            )

        case .builtin(.nextAlarm):
            guard let next = store.nearestUpcomingAlarm else {
                return RingSlot(
                    title: "无闹钟",
                    symbolName: "alarm",
                    brandIcon: nil,
                    centerValueText: "—",
                    fillFraction: nil,
                    healthPercent: nil,
                    accent: Color(red: 0.98, green: 0.80, blue: 0.45),
                    badgeSymbol: nil,
                    tooltip: "暂未设置活跃闹钟（点击主面板底部闹钟添加）",
                    isEmptySlot: false
                )
            }
            let days = next.alarm.remainingDaysUntilTarget(from: now)
            let valueText: String = {
                if days >= 1 { return "\(days)d" }
                let mins = max(1, Int(next.fireDate.timeIntervalSince(now) / 60))
                if mins >= 60 { return "\(mins / 60)h" }
                return "\(mins)m"
            }()
            let fill = max(0.12, min(1.0, Double(max(0, days)) / 30.0))
            let health: Double? = days <= 3 ? 25 : 80
            return RingSlot(
                title: next.alarm.title,
                symbolName: "alarm",
                brandIcon: nil,
                centerValueText: valueText,
                fillFraction: fill,
                healthPercent: health,
                accent: Color(red: 0.98, green: 0.80, blue: 0.45),
                badgeSymbol: nil,
                tooltip: "闹钟：\(next.alarm.title)（\(QuotaFormatters.shortDate(next.fireDate))）",
                isEmptySlot: false
            )

        case let .customHarness(id):
            guard let harness = store.customHarnesses.first(where: { $0.id == id }) else {
                return RingSlot(
                    title: id, symbolName: "cpu", brandIcon: BrandIcon.match(id: id, name: id), centerValueText: "—",
                    fillFraction: nil, healthPercent: nil, accent: Color(red: 0.68, green: 0.84, blue: 0.96),
                    badgeSymbol: nil, tooltip: "未检测到外部接入模型 \(id)（点击可调整）", isEmptySlot: true
                )
            }
            let remPct = harness.primaryRemainingPercent ?? harness.secondaryRemainingPercent
            let displayPct = remPct.map { showUsed ? max(0, min(100, 100 - $0)) : $0 }
            let fill: Double? = {
                if let displayPct { return max(0, min(1, displayPct / 100.0)) }
                if let spend = harness.spendUSD, let budget = harness.budgetUSD, budget > 0 {
                    return max(0, min(1, 1.0 - spend / budget))
                }
                return nil
            }()
            let text = displayPct.map { QuotaFormatters.compactPercentNumber($0) }
                ?? harness.spendUSD.map { compactWidgetUSD($0) }
                ?? "—"
            let color = Color(hexString: harness.accentHex) ?? Color(red: 0.65, green: 0.86, blue: 0.98)
            var tip = harness.name
            if let remPct { tip += " · 剩余 \(QuotaFormatters.percent(remPct))" }
            if let spend = harness.spendUSD { tip += " · 已用 \(QuotaFormatters.usd(spend))" }
            return RingSlot(
                title: harness.displayShortName,
                symbolName: harness.effectiveSymbol,
                brandIcon: BrandIcon.match(id: harness.id, name: harness.name),
                centerValueText: text,
                fillFraction: fill,
                healthPercent: remPct,
                accent: color,
                badgeSymbol: nil,
                tooltip: tip,
                isEmptySlot: false
            )
        }
    }

    private func makeQuotaSlot(
        title: String,
        symbol: String,
        brandIcon: BrandIcon?,
        remainingPercent: Double?,
        showUsed: Bool,
        accent: Color,
        badge: String?,
        accountSubTag: String? = nil,
        isEstimated: Bool = false,
        customTooltip: String? = nil,
        detailPrefix: String
    ) -> RingSlot {
        let shownPercent = remainingPercent.map { showUsed ? max(0, min(100, 100 - $0)) : $0 }
        let modeWord = showUsed ? "已用" : "剩余"
        let tip = customTooltip
            ?? (remainingPercent.map { _ in "\(detailPrefix)\(modeWord) \(QuotaFormatters.percent(shownPercent!))" } ?? "\(detailPrefix)暂无数据")
        let valueText: String = {
            guard let shownPercent else { return "—" }
            let num = QuotaFormatters.compactPercentNumber(shownPercent)
            return isEstimated ? "~\(num)" : num
        }()
        return RingSlot(
            title: title,
            symbolName: symbol,
            brandIcon: brandIcon,
            centerValueText: valueText,
            fillFraction: shownPercent.map { max(0, min(1, $0 / 100.0)) },
            healthPercent: remainingPercent,
            accent: accent,
            badgeSymbol: badge,
            accountSubTag: accountSubTag,
            isEstimated: isEstimated,
            tooltip: tip,
            isEmptySlot: false
        )
    }

    private func makeSpendSlot(
        provider: UsageProvider,
        periodLabel: String,
        title: String,
        pres: QuotaStore.CycleUsagePresentation,
        remainingPct: Double?,
        badge: String?,
        accountSubTag: String? = nil
    ) -> RingSlot {
        let fraction: Double? = {
            if let cap = pres.effectiveMaxUSD, cap > 0 {
                return max(0, min(1, max(0, cap - pres.totalUsedUSD) / cap))
            }
            return remainingPct.map { max(0, min(1, $0 / 100.0)) }
        }()
        let tip: String = {
            if let cap = pres.effectiveMaxUSD {
                return "\(provider.shortTitle) \(periodLabel)已用 \(QuotaFormatters.usd(pres.totalUsedUSD)) / \(QuotaFormatters.usd(cap))"
            }
            return "\(provider.shortTitle) \(periodLabel)本地统计 \(QuotaFormatters.usd(pres.totalUsedUSD))"
        }()
        return RingSlot(
            title: title,
            symbolName: "dollarsign.circle",
            brandIcon: BrandIcon.forProvider(provider),
            centerValueText: compactWidgetUSD(pres.totalUsedUSD),
            fillFraction: fraction,
            healthPercent: remainingPct,
            accent: Color(red: 0.56, green: 0.90, blue: 0.80),
            badgeSymbol: badge,
            accountSubTag: accountSubTag,
            tooltip: tip,
            isEmptySlot: false
        )
    }

    private func compactWidgetUSD(_ value: Double) -> String {
        if value >= 1000 { return "$\(Int((value / 1000).rounded()))k" }
        if value >= 100 { return "$\(Int(value.rounded()))" }
        if value >= 10 { return String(format: "$%.0f", value) }
        return String(format: "$%.1f", value)
    }
}

private struct WidgetRingCell: View {
    let slot: DesktopWidgetView.RingSlot
    let labelMode: DesktopWidgetLabelMode
    let widgetHovered: Bool

    @State private var hovered = false

    private var ringColor: Color {
        if let rem = slot.healthPercent {
            if rem <= 15 { return Color(red: 0.98, green: 0.36, blue: 0.36) }
            if rem <= 30 { return Color(red: 0.98, green: 0.68, blue: 0.28) }
        }
        return slot.fillFraction != nil ? slot.accent : Color.white.opacity(0.22)
    }

    var body: some View {
        let fraction = slot.fillFraction ?? 0

        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.14), lineWidth: 5.5)

            if slot.fillFraction != nil {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(
                        ringColor,
                        style: slot.isEstimated
                            ? StrokeStyle(lineWidth: 5.5, lineCap: .round, dash: [5, 3.5])
                            : StrokeStyle(lineWidth: 5.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.45), value: fraction)
            }

            if slot.isEmptySlot {
                if widgetHovered || hovered {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(hovered ? 0.92 : 0.55))
                }
            } else {
                ringCenterContent
                    .padding(.horizontal, 4)
            }
        }
        .frame(width: 58, height: 58)
        .overlay(alignment: .top) {
            if let badge = slot.badgeSymbol, slot.fillFraction != nil {
                Image(systemName: badge)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .offset(y: -4.5)
            }
        }
        .overlay(alignment: .bottom) {
            if let subTag = slot.accountSubTag, !subTag.isEmpty, labelMode == .iconAndValue {
                Text(subTag)
                    .font(.system(size: 7.2, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(0.58))
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5)
                            )
                    )
                    .offset(y: 4.5)
            }
        }
        .scaleEffect(hovered ? 1.04 : 1.0)
        .animation(.easeOut(duration: 0.14), value: hovered)
        .contentShape(Circle())
        .onHover { hovered = $0 }
        .help(slot.tooltip)
    }

    @ViewBuilder
    private func slotIconView(size: CGFloat) -> some View {
        if let brand = slot.brandIcon {
            BrandIconView(
                icon: brand,
                size: size,
                onDarkSurface: true,
                opacity: hovered ? 1.0 : 0.94
            )
        } else {
            Image(systemName: slot.symbolName)
                .font(.system(size: size - 1, weight: .semibold))
                .foregroundStyle(Color.white.opacity(hovered ? 1.0 : 0.88))
        }
    }

    @ViewBuilder
    private var ringCenterContent: some View {
        switch labelMode {
        case .iconAndValue:
            VStack(spacing: 1.5) {
                slotIconView(size: 15)

                Text(hovered ? slot.title : (slot.centerValueText ?? "—"))
                    .font(.system(size: hovered ? 8.8 : 10.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(hovered ? 0.95 : 0.86))
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
            }
        case .iconAndTitle:
            VStack(spacing: 1.5) {
                slotIconView(size: 14.5)

                Text(hovered ? (slot.centerValueText ?? "—") : slot.title)
                    .font(.system(size: hovered ? 10.5 : 8.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.90))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
            }
        case .titleAndValue:
            VStack(spacing: 1) {
                Text(slot.title)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)

                Text(slot.centerValueText ?? "—")
                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.94))
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
            }
        }
    }
}

private struct DesktopGlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private extension Color {
    init?(hexString: String?) {
        guard let raw = hexString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let hex = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
