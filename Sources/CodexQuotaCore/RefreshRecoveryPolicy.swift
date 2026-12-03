import Foundation

public enum RefreshRecoveryPolicy {
    public static func shouldRecover(
        lastRefreshAt: Date,
        quotaStartedAt: Date?,
        costStartedAt: Date?,
        now: Date = Date()
    ) -> Bool {
        if now.timeIntervalSince(lastRefreshAt) > 120 { return true }
        return [quotaStartedAt, costStartedAt].compactMap { $0 }
            .contains { now.timeIntervalSince($0) >= 45 }
    }
}
