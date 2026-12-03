import AppKit
import CodexQuotaCore
import OSLog

private let lockURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Caches/com.aiquotabar.app/instance.lock")
private let instanceLock: SingleInstanceLock
do {
    guard let lock = try SingleInstanceLock(url: lockURL) else { exit(0) }
    instanceLock = lock
} catch {
    Logger(subsystem: "com.aiquotabar.app", category: "lifecycle")
        .error("Cannot acquire single-instance lock")
    exit(1)
}

MainActor.assumeIsolated {
    let appDelegate = AppDelegate()
    let application = NSApplication.shared
    application.delegate = appDelegate
    withExtendedLifetime(appDelegate) {
        application.run()
    }
}
