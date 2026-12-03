import Foundation

public enum AlarmRepeatRule: String, CaseIterable, Codable, Sendable {
    case once
    case daily
    case beforeExpiry3Days

    public var title: String {
        switch self {
        case .once: "仅一次"
        case .daily: "每天"
        case .beforeExpiry3Days: "前3天每日"
        }
    }

    public var detailDescription: String {
        switch self {
        case .once: "到达设定日期与时间后提醒 1 次"
        case .daily: "每天到达设定时间点自动提醒"
        case .beforeExpiry3Days: "目标日期前 3 天至当天，每日按设定时间提醒"
        }
    }
}

public struct ReminderAlarm: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var targetDate: Date
    public var repeatRule: AlarmRepeatRule
    public var isEnabled: Bool
    public var lastTriggeredKey: String?

    public init(
        id: UUID = UUID(),
        title: String,
        targetDate: Date,
        repeatRule: AlarmRepeatRule = .once,
        isEnabled: Bool = true,
        lastTriggeredKey: String? = nil
    ) {
        self.id = id
        self.title = title
        self.targetDate = targetDate
        self.repeatRule = repeatRule
        self.isEnabled = isEnabled
        self.lastTriggeredKey = lastTriggeredKey
    }

    /// Returns the next scheduled wall-clock fire date at or after `now` (with minute precision),
    /// or `nil` if the alarm is disabled or already completed.
    public func nextFireDate(after now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> Date? {
        guard isEnabled else { return nil }
        let timeComps = calendar.dateComponents([.hour, .minute], from: targetDate)
        let hour = timeComps.hour ?? 9
        let minute = timeComps.minute ?? 0

        switch repeatRule {
        case .once:
            let normalizedTarget = normalizeMinute(targetDate, calendar: calendar)
            let key = triggerKey(for: normalizedTarget, calendar: calendar)
            if lastTriggeredKey == key { return nil }
            return normalizedTarget

        case .daily:
            let todayFire = calendar.date(
                bySettingHour: hour,
                minute: minute,
                second: 0,
                of: now
            ) ?? now
            let todayKey = triggerKey(for: todayFire, calendar: calendar)
            if todayFire > now.addingTimeInterval(-30) && lastTriggeredKey != todayKey {
                return todayFire
            }
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayFire) else { return nil }
            return tomorrow

        case .beforeExpiry3Days:
            let targetDayStart = calendar.startOfDay(for: targetDate)
            let todayStart = calendar.startOfDay(for: now)
            // Remind from (targetDay - 3) through targetDay (inclusive) at hour:minute.
            for offset in (-3...0) {
                guard let candidateDay = calendar.date(byAdding: .day, value: offset, to: targetDayStart) else { continue }
                if candidateDay < todayStart { continue }
                guard let candidateFire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: candidateDay) else {
                    continue
                }
                let key = triggerKey(for: candidateFire, calendar: calendar)
                if lastTriggeredKey == key { continue }
                if candidateFire > now.addingTimeInterval(-60) || calendar.isDate(candidateDay, inSameDayAs: now) {
                    return candidateFire
                }
            }
            return nil
        }
    }

    /// True if `now` has reached or passed an untriggered fire time that should ring immediately (including wake catch-up).
    public func dueTriggerKey(at now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String? {
        guard isEnabled else { return nil }
        let timeComps = calendar.dateComponents([.hour, .minute], from: targetDate)
        let hour = timeComps.hour ?? 9
        let minute = timeComps.minute ?? 0

        switch repeatRule {
        case .once:
            let fire = normalizeMinute(targetDate, calendar: calendar)
            guard now >= fire else { return nil }
            let key = triggerKey(for: fire, calendar: calendar)
            return lastTriggeredKey == key ? nil : key

        case .daily:
            guard let todayFire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
            guard now >= todayFire else { return nil }
            let key = triggerKey(for: todayFire, calendar: calendar)
            return lastTriggeredKey == key ? nil : key

        case .beforeExpiry3Days:
            let targetDayStart = calendar.startOfDay(for: targetDate)
            let todayStart = calendar.startOfDay(for: now)
            let days = calendar.dateComponents([.day], from: todayStart, to: targetDayStart).day ?? 999
            guard (0...3).contains(days) else { return nil }
            guard let todayFire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
            guard now >= todayFire else { return nil }
            let key = triggerKey(for: todayFire, calendar: calendar)
            return lastTriggeredKey == key ? nil : key
        }
    }

    public func remainingDaysUntilTarget(from now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> Int {
        let today = calendar.startOfDay(for: now)
        let target = calendar.startOfDay(for: targetDate)
        return calendar.dateComponents([.day], from: today, to: target).day ?? 0
    }

    public func triggerKey(for fireDate: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
        switch repeatRule {
        case .once:
            return String(format: "once:%04d-%02d-%02d_%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
        case .daily:
            return String(format: "daily:%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        case .beforeExpiry3Days:
            let tc = calendar.dateComponents([.year, .month, .day], from: targetDate)
            return String(
                format: "pre3:%04d-%02d-%02d|%04d-%02d-%02d",
                c.year ?? 0, c.month ?? 0, c.day ?? 0,
                tc.year ?? 0, tc.month ?? 0, tc.day ?? 0
            )
        }
    }

    private func normalizeMinute(_ date: Date, calendar: Calendar) -> Date {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return calendar.date(from: comps) ?? date
    }
}
