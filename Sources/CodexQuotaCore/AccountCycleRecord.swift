import Foundation

public struct AccountCycleRecord: Codable {
    public let accountIdentifier: String
    public let cycleStart: Date
    public let resetsAt: Date
    public let updatedAt: Date
    public var lastActiveAt: Date?
    public let totalUSD: Double
    public let usdAvailable: Bool?
    public let totalWithoutLongContextUSD: Double?
    public let pricedTokens: Int64
    public let pricingVersion: String?

    public init(accountIdentifier: String, cycleStart: Date, resetsAt: Date,
                updatedAt: Date, lastActiveAt: Date, totalUSD: Double,
                totalWithoutLongContextUSD: Double? = nil, usdAvailable: Bool? = nil,
                pricedTokens: Int64, pricingVersion: String?) {
        self.accountIdentifier = accountIdentifier
        self.cycleStart = cycleStart
        self.resetsAt = resetsAt
        self.updatedAt = updatedAt
        self.lastActiveAt = lastActiveAt
        self.totalUSD = totalUSD
        self.usdAvailable = usdAvailable
        self.totalWithoutLongContextUSD = totalWithoutLongContextUSD
        self.pricedTokens = pricedTokens
        self.pricingVersion = pricingVersion
    }

    public func shouldDisplay(currentAccountIdentifier: String, now: Date) -> Bool {
        accountIdentifier == currentAccountIdentifier
            || now.timeIntervalSince(lastActiveAt ?? updatedAt) < 3 * 24 * 60 * 60
    }
}
