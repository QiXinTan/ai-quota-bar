import Foundation
import os

public enum QuotaFormatters {
    private static let lock = OSAllocatedUnfairLock()

    private nonisolated(unsafe) static let isoWithFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private nonisolated(unsafe) static let isoWholeSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter
    }()

    private static let timeOnlyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let monthDayTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M/d HH:mm"
        return formatter
    }()

    private static let calendarDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy/M/d"
        return formatter
    }()

    private static let exactDecimalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 15
        return formatter
    }()

    private static let floorTwoFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        formatter.roundingMode = .floor
        return formatter
    }()

    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    public static func parseISO8601(_ value: String) -> Date? {
        lock.withLock {
            isoWithFractional.date(from: value) ?? isoWholeSeconds.date(from: value)
        }
    }

    public static func formatISO8601(_ date: Date) -> String {
        lock.withLock {
            isoWithFractional.string(from: date)
        }
    }

    public static func parseHTTPDate(_ value: String) -> Date? {
        lock.withLock {
            httpDateFormatter.date(from: value)
        }
    }

    public static func exactDecimal(_ value: Double) -> String {
        lock.withLock {
            exactDecimalFormatter.string(from: NSNumber(value: value)) ?? "0"
        }
    }

    public static func floorTwoDecimals(_ value: Double) -> String {
        lock.withLock {
            floorTwoFormatter.string(from: NSNumber(value: value)) ?? "0"
        }
    }

    public static func groupedInteger(_ value: Int64) -> String {
        lock.withLock {
            integerFormatter.string(from: NSNumber(value: value)) ?? "0"
        }
    }

    public static func percent(_ value: Double) -> String {
        let clamped = max(0, min(100, value))
        if clamped > 0 && clamped < 1 {
            return String(format: "%.1f%%", clamped)
        }
        let rounded = clamped.rounded()
        if abs(clamped - rounded) < 0.05 {
            return "\(Int(rounded))%"
        }
        return String(format: "%.1f%%", clamped)
    }

    public static func compactPercentNumber(_ value: Double) -> String {
        let clamped = max(0, min(100, value))
        if clamped > 0 && clamped < 1 {
            return String(format: "%.1f", clamped)
        }
        let rounded = clamped.rounded()
        if abs(clamped - rounded) < 0.05 {
            return "\(Int(rounded))"
        }
        return String(format: "%.1f", clamped)
    }

    public static func usd(_ value: Double) -> String {
        if value == 0 { return "$0.00" }
        if value < 0.01 { return "<$0.01" }
        if value >= 100 { return String(format: "$%.1f", value) }
        return String(format: "$%.2f", value)
    }

    public static func compactTokens(_ count: Int64) -> String {
        if count >= 1_000_000_000 {
            return String(format: "%.2fB", Double(count) / 1_000_000_000)
        }
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        }
        return "\(count)"
    }

    public static func countdown(until date: Date, now: Date = Date()) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return "即将重置" }
        let minutes = Int(ceil(seconds / 60))
        if minutes >= 1_440 {
            let days = minutes / 1_440
            let hours = (minutes % 1_440) / 60
            return hours > 0 ? "\(days)天\(hours)时" : "\(days)天"
        }
        if minutes >= 60 {
            let hours = minutes / 60
            let mins = minutes % 60
            return mins > 0 ? "\(hours)时\(mins)分" : "\(hours)小时"
        }
        return "\(minutes)分钟"
    }

    public static func resetLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        let countdownText = countdown(until: date, now: now)
        if date <= now { return "已重置 · 待刷新" }
        let clock: String = lock.withLock {
            if calendar.isDate(date, inSameDayAs: now) {
                return "今天 " + timeOnlyFormatter.string(from: date)
            }
            if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
               calendar.isDate(date, inSameDayAs: tomorrow) {
                return "明天 " + timeOnlyFormatter.string(from: date)
            }
            return monthDayTimeFormatter.string(from: date)
        }
        return "\(countdownText)后 · \(clock)"
    }

    public static func shortDate(_ date: Date) -> String {
        lock.withLock {
            shortDateFormatter.string(from: date)
        }
    }

    public static func calendarDate(_ date: Date) -> String {
        lock.withLock {
            calendarDateFormatter.string(from: date)
        }
    }

    public static func relativeAge(since date: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 45 { return "刚刚" }
        if seconds < 3_600 { return "\(seconds / 60)分钟前" }
        if seconds < 86_400 { return "\(seconds / 3_600)小时前" }
        return shortDate(date)
    }

    /// Formats Time to First Token (ms) as `1.7s` (exact) or `≈1.7s` (session-log estimate), matching CC Switch.
    public static func ttft(_ ms: Double, estimated: Bool = false) -> String {
        guard ms.isFinite, ms >= 0 else { return "—" }
        let formatted = String(format: "%.1fs", ms / 1000.0)
        return estimated ? "≈\(formatted)" : formatted
    }

    /// Formats output throughput (tok/s) as `64 tok/s` / `≈112 tok/s` (≥1 rounded integer, <1 one decimal).
    public static func tps(_ value: Double, estimated: Bool = false, compactUnit: Bool = false) -> String {
        guard value.isFinite, value > 0 else { return "—" }
        let num = value >= 1.0 ? "\(Int(value.rounded()))" : String(format: "%.1f", value)
        let unit = compactUnit ? "tps" : "tok/s"
        return estimated ? "≈\(num) \(unit)" : "\(num) \(unit)"
    }
}
