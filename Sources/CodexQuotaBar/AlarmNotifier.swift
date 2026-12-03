import AppKit
import CodexQuotaCore
import Foundation
import UserNotifications

enum AlarmDeliveryOutcome: Equatable {
    case deliveredNotificationCenter
    case deliveredAppleScriptFallback
    case denied
    case failed(String)

    var statusText: String {
        switch self {
        case .deliveredNotificationCenter:
            "已发送系统提醒通知"
        case .deliveredAppleScriptFallback:
            "系统通知权限受限，已通过弹窗脚本提醒（可在系统设置 → 通知 → ai额度计开启横幅）"
        case .denied:
            "通知权限被拒绝，请在系统设置 → 通知 → ai额度计中开启"
        case let .failed(reason):
            "发送提醒失败：\(reason)"
        }
    }
}

@MainActor
final class AlarmNotifier {
    static let shared = AlarmNotifier()

    private init() {}

    func configure(delegate: UNUserNotificationCenterDelegate) {
        guard isAppBundle else { return }
        UNUserNotificationCenter.current().delegate = delegate
    }

    func requestAuthorizationIfNeeded() async -> Bool {
        guard isAppBundle else { return false }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    func sendAlarmNotification(
        alarm: ReminderAlarm,
        now: Date = Date(),
        isTest: Bool = false
    ) async -> AlarmDeliveryOutcome {
        let content = Self.makeContent(alarm: alarm, now: now, isTest: isTest)

        if isAppBundle {
            let authorized = await requestAuthorizationIfNeeded()
            if authorized {
                let request = UNNotificationRequest(
                    identifier: isTest ? "alarm-test" : "alarm-\(alarm.id.uuidString)",
                    content: Self.makeUNContent(from: content),
                    trigger: nil
                )
                do {
                    try await UNUserNotificationCenter.current().add(request)
                    return .deliveredNotificationCenter
                } catch {
                    let ok = await Self.sendViaAppleScript(title: content.title, subtitle: content.subtitle, body: content.body)
                    return ok ? .deliveredAppleScriptFallback : .failed(error.localizedDescription)
                }
            } else {
                let ok = await Self.sendViaAppleScript(title: content.title, subtitle: content.subtitle, body: content.body)
                return ok ? .deliveredAppleScriptFallback : .denied
            }
        } else {
            let ok = await Self.sendViaAppleScript(title: content.title, subtitle: content.subtitle, body: content.body)
            return ok ? .deliveredAppleScriptFallback : .failed("非 App Bundle 运行环境")
        }
    }

    private var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private struct ContentParts {
        let title: String
        let subtitle: String
        let body: String
    }

    private static func makeContent(alarm: ReminderAlarm, now: Date, isTest: Bool) -> ContentParts {
        let trimmed = alarm.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? "定时提醒" : trimmed
        let prefix = isTest ? "[测试] " : ""
        let title = "\(prefix)闹钟提醒：\(label)"
        let clock = QuotaFormatters.shortDate(alarm.targetDate)

        let body: String
        switch alarm.repeatRule {
        case .once:
            body = "你设置的「\(label)」提醒时间已到（\(clock)）。"
        case .daily:
            body = "今日「\(label)」每日定时提醒已到。"
        case .beforeExpiry3Days:
            let days = alarm.remainingDaysUntilTarget(from: now)
            if days <= 0 {
                body = "「\(label)」今天到期（\(QuotaFormatters.calendarDate(alarm.targetDate))），请及时处理。"
            } else if days == 1 {
                body = "「\(label)」明天到期，仅剩 1 天。"
            } else {
                body = "「\(label)」仅剩 \(days) 天到期（\(QuotaFormatters.calendarDate(alarm.targetDate))）。"
            }
        }
        return ContentParts(title: title, subtitle: "ai额度计 · \(alarm.repeatRule.title)", body: body)
    }

    private static func makeUNContent(from parts: ContentParts) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = parts.title
        content.subtitle = parts.subtitle
        content.body = parts.body
        content.sound = .default
        return content
    }

    private static func sendViaAppleScript(title: String, subtitle: String, body: String) async -> Bool {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = [
                "-e", "on run argv",
                "-e", "display notification (item 1 of argv) with title (item 2 of argv) subtitle (item 3 of argv) sound name \"Glass\"",
                "-e", "end run",
                "--",
                body,
                title,
                subtitle,
            ]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            } catch {
                return false
            }
        }.value
    }
}
