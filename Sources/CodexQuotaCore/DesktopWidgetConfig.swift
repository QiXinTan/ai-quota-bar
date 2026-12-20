import Foundation

public enum DesktopWidgetBuiltinSlot: String, CaseIterable, Codable, Sendable {
    case codexWeekly
    case codex5h
    case claudeWeekly
    case claude5h
    case claudeSonnet
    case agyWeekly
    case agy5h
    case active5h
    case codexCycleSpend
    case claudeCycleSpend
    case codex5hSpend
    case claude5hSpend
    case nextAlarm
    case empty

    public var title: String {
        switch self {
        case .codexWeekly: "Codex · 每周剩余"
        case .codex5h: "Codex · 5小时剩余"
        case .claudeWeekly: "Claude · 每周剩余"
        case .claude5h: "Claude · 5小时剩余"
        case .claudeSonnet: "Claude · Fable 剩余"
        case .agyWeekly: "AGY · 每周剩余"
        case .agy5h: "AGY · 5小时剩余"
        case .active5h: "当前选中模型 · 5小时"
        case .codexCycleSpend: "Codex · 本周期花费"
        case .claudeCycleSpend: "Claude · 本周期花费"
        case .codex5hSpend: "Codex · 5h周期花费"
        case .claude5hSpend: "Claude · 5h周期花费"
        case .nextAlarm: "提醒闹钟 · 最近一条"
        case .empty: "留空（空白圆环）"
        }
    }

    public var shortTag: String {
        switch self {
        case .codexWeekly: "Codex"
        case .codex5h: "CX·5h"
        case .claudeWeekly: "Claude"
        case .claude5h: "CL·5h"
        case .claudeSonnet: "Fable"
        case .agyWeekly: "AGY"
        case .agy5h: "AGY·5h"
        case .active5h: "5h"
        case .codexCycleSpend: "CX·$"
        case .claudeCycleSpend: "CL·$"
        case .codex5hSpend: "CX5h$"
        case .claude5hSpend: "CL5h$"
        case .nextAlarm: "闹钟"
        case .empty: "空"
        }
    }
}

public enum DesktopWidgetLabelMode: String, CaseIterable, Codable, Sendable {
    case iconAndValue
    case iconAndTitle
    case titleAndValue

    public var title: String {
        switch self {
        case .iconAndValue: "图标 + 数值"
        case .iconAndTitle: "图标 + 名称"
        case .titleAndValue: "名称 + 数值"
        }
    }
}

public enum DesktopWidgetValueMode: String, CaseIterable, Codable, Sendable {
    case remaining
    case used

    public var title: String {
        switch self {
        case .remaining: "显示剩余 %"
        case .used: "显示已用 %"
        }
    }
}

public enum AccountWidgetMetric: String, CaseIterable, Codable, Sendable {
    case weekly
    case fiveHours
    case cycleSpend

    public var title: String {
        switch self {
        case .weekly: "每周剩余"
        case .fiveHours: "5小时剩余"
        case .cycleSpend: "本周期花费"
        }
    }

    public var shortSuffix: String {
        switch self {
        case .weekly: "周"
        case .fiveHours: "5h"
        case .cycleSpend: "$"
        }
    }
}

public enum DesktopWidgetSlotSelection: Hashable, Codable, Sendable {
    case builtin(DesktopWidgetBuiltinSlot)
    case customHarness(id: String)
    case accountSlot(providerRaw: String, accountID: String, metric: AccountWidgetMetric)

    public static let defaultSlots: [DesktopWidgetSlotSelection] = [
        .builtin(.codexWeekly),
        .builtin(.claudeWeekly),
        .builtin(.agyWeekly),
        .builtin(.active5h),
    ]

    public var storageString: String {
        switch self {
        case let .builtin(slot): "builtin:\(slot.rawValue)"
        case let .customHarness(id): "harness:\(id)"
        case let .accountSlot(providerRaw, accountID, metric):
            "acct:\(providerRaw):\(metric.rawValue):\(accountID)"
        }
    }

    public init(storageString: String) {
        if storageString.hasPrefix("acct:") {
            let body = String(storageString.dropFirst("acct:".count))
            let parts = body.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            if parts.count == 3,
               let metric = AccountWidgetMetric(rawValue: String(parts[1])),
               !parts[0].isEmpty, !parts[2].isEmpty {
                self = .accountSlot(
                    providerRaw: String(parts[0]),
                    accountID: String(parts[2]),
                    metric: metric
                )
                return
            }
        }
        if storageString.hasPrefix("harness:") {
            let id = String(storageString.dropFirst("harness:".count))
            if !id.isEmpty {
                self = .customHarness(id: id)
                return
            }
        }
        let rawBuiltin = storageString.hasPrefix("builtin:")
            ? String(storageString.dropFirst("builtin:".count))
            : storageString
        self = .builtin(DesktopWidgetBuiltinSlot(rawValue: rawBuiltin) ?? .empty)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(storageString: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storageString)
    }
}
