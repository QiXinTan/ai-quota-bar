import AppKit
import CodexQuotaCore
import Foundation
import OSLog
import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, UNUserNotificationCenterDelegate {
    private let logger = Logger(subsystem: "com.aiquotabar.app", category: "lifecycle")
    private let store = QuotaStore()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var desktopWidgetController: DesktopWidgetController?
    private var outsideClickMonitor: Any?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.info("applicationDidFinishLaunching (ai-quota-bar v2.7)")
        NSApp.setActivationPolicy(.accessory)
        AlarmNotifier.shared.configure(delegate: self)

        ensureStatusItem()
        let widget = DesktopWidgetController(
            store: store,
            onOpenPopover: { [weak self] tappedProvider, tappedAccountID in
                guard let self, let button = self.statusItem?.button else { return }
                self.openPopover(relativeTo: button, initialPage: .main, provider: tappedProvider, accountID: tappedAccountID)
            },
            onCustomizeWidget: { [weak self] in
                guard let self, let button = self.statusItem?.button else { return }
                self.openPopover(relativeTo: button, initialPage: .widgetConfig)
            }
        )
        desktopWidgetController = widget

        store.onMenuBarStateChange = { [weak self] state in
            guard let button = self?.statusItem?.button else { return }
            MenuBarIconRenderer.apply(state, to: button)
        }
        store.onRequestClosePopover = { [weak self] in
            self?.closePopover()
        }
        store.onDesktopWidgetConfigChange = { [weak self] in
            self?.desktopWidgetController?.syncWithStore()
        }
        store.onDesktopWidgetResetPosition = { [weak self] in
            self?.desktopWidgetController?.resetPosition()
        }
        store.start()
        widget.syncWithStore()

        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(
            self,
            selector: #selector(workspaceDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        wsCenter.addObserver(
            self,
            selector: #selector(workspaceAppDidActivateOrLaunch(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        wsCenter.addObserver(
            self,
            selector: #selector(workspaceAppDidActivateOrLaunch(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        ensureStatusItem()
        if !flag, let button = statusItem?.button {
            openPopover(relativeTo: button)
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        removeOutsideClickMonitor()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        closePopover()
        desktopWidgetController?.hide()
        Task { @MainActor in
            await store.prepareForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    @objc private func workspaceDidWake(_ notification: Notification) {
        store.handleSystemWake()
    }

    @objc private func workspaceAppDidActivateOrLaunch(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let provider = UsageProvider(bundleIdentifier: app.bundleIdentifier) else { return }
        store.handleProviderAppActivity(provider)
    }

    // MARK: - Status Bar Item

    private func ensureStatusItem() {
        if let statusItem {
            statusItem.isVisible = true
            return
        }
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "statusItemPlacementV2") {
            defaults.set(0, forKey: "NSStatusItem Preferred Position AIQuotaBar")
            defaults.set(true, forKey: "statusItemPlacementV2")
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "AIQuotaBar"
        item.isVisible = true
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            MenuBarIconRenderer.apply(store.buildMenuBarState(), to: button)
        }
        statusItem = item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(relativeTo: sender)
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            closePopover()
            showQuickContextMenu(from: sender)
        } else {
            togglePopover(relativeTo: sender)
        }
    }

    // MARK: - Native Frosted-Glass Popover (Deallocates SwiftUI View Tree on Close)

    private func togglePopover(relativeTo button: NSStatusBarButton, initialPage: PopoverInitialPage = .main) {
        if let popover, popover.isShown {
            closePopover()
            return
        }
        openPopover(relativeTo: button, initialPage: initialPage)
    }

    private func openPopover(
        relativeTo button: NSStatusBarButton,
        initialPage: PopoverInitialPage = .main,
        provider: UsageProvider? = nil,
        accountID: String? = nil
    ) {
        if let provider {
            store.selectProviderAndAccount(provider, accountID: accountID)
        }
        let popover = self.popover ?? makePopover()
        self.popover = popover

        let rootView = PopoverRootView(
            store: store,
            initialPage: initialPage,
            onQuit: { [weak self] in
                self?.quit()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting

        if !popover.isShown {
            store.popoverDidOpen(preferredProvider: provider, preferredAccountID: accountID)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
        installOutsideClickMonitor()
    }

    private func makePopover() -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        return popover
    }

    private func closePopover() {
        popover?.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        removeOutsideClickMonitor()
        store.popoverDidClose()
        // Release the SwiftUI hosting controller so idle memory footprint stays minimal.
        popover?.contentViewController = nil
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closePopover()
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    // MARK: - Right-Click Quick Menu

    private func showQuickContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let refreshItem = NSMenuItem(title: "刷新全部额度", action: #selector(refreshAll), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let detailsItem = NSMenuItem(title: "在浏览器中打开详细用量…", action: #selector(openDetailsInBrowser), keyEquivalent: "d")
        detailsItem.target = self
        menu.addItem(detailsItem)

        let widgetItem = NSMenuItem(title: "显示桌面环形小窗", action: #selector(toggleDesktopWidget), keyEquivalent: "w")
        widgetItem.target = self
        widgetItem.state = store.showDesktopWidget ? .on : .off
        menu.addItem(widgetItem)

        let customizeWidgetItem = NSMenuItem(title: "自定义桌面小窗内容…", action: #selector(customizeDesktopWidget), keyEquivalent: "")
        customizeWidgetItem.target = self
        menu.addItem(customizeWidgetItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 ai额度计", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func refreshAll() {
        store.refreshAllManual()
    }

    @objc private func openDetailsInBrowser() {
        closePopover()
        store.openDetailedUsageInBrowser()
    }

    @objc private func toggleDesktopWidget() {
        store.showDesktopWidget.toggle()
    }

    @objc private func customizeDesktopWidget() {
        guard let button = statusItem?.button else { return }
        openPopover(relativeTo: button, initialPage: .widgetConfig)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor [weak self] in
            guard let self, let button = self.statusItem?.button else { return }
            self.openPopover(relativeTo: button)
        }
        completionHandler()
    }
}
