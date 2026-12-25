import Foundation

public struct QuotaRefreshState {
    private static let retention: TimeInterval = 15 * 60
    private let refreshInterval: TimeInterval
    private let initialFailureBackoff: TimeInterval
    private let maxBackoffInterval: TimeInterval
    private let startedAt: Date
    public private(set) var lastValue: String?
    public private(set) var lastSuccessAt: Date?
    public private(set) var nextAttemptAt: Date?
    private var failureCount = 0

    public init(
        now: Date = Date(),
        refreshInterval: TimeInterval = 5 * 60,
        initialFailureBackoff: TimeInterval? = nil,
        maxBackoffInterval: TimeInterval = 30 * 60
    ) {
        startedAt = now
        self.refreshInterval = refreshInterval
        self.initialFailureBackoff = initialFailureBackoff ?? refreshInterval
        self.maxBackoffInterval = maxBackoffInterval
    }

    public mutating func recordAttempt(now: Date = Date()) {
        nextAttemptAt = now.addingTimeInterval(refreshInterval)
    }

    public mutating func recordSuccess(value: String? = nil, now: Date = Date()) {
        lastValue = value
        lastSuccessAt = now
        failureCount = 0
        nextAttemptAt = now.addingTimeInterval(refreshInterval)
    }

    public mutating func recordFailure(now: Date = Date()) {
        failureCount = min(failureCount + 1, 4)
        let delay = min(initialFailureBackoff * Double(1 << (failureCount - 1)), maxBackoffInterval)
        nextAttemptAt = now.addingTimeInterval(delay)
    }

    public func shouldRefresh(now: Date = Date()) -> Bool {
        nextAttemptAt.map { now >= $0 } ?? true
    }

    public func displayValue(now: Date = Date()) -> String {
        if let lastSuccessAt, now.timeIntervalSince(lastSuccessAt) < Self.retention {
            return lastValue ?? "—"
        }
        if failureCount == 0 && now.timeIntervalSince(startedAt) < refreshInterval { return "…" }
        return "—"
    }
}
