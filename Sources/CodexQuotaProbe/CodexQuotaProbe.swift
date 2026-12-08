import CodexQuotaCore
import Foundation
import SQLite3

@main
struct CodexQuotaProbe {
    static func main() async throws {
        if CommandLine.arguments.contains("--self-test") {
            try runSelfTest()
            try await runLocalCostSelfTest()
            try ClaudeCacheSelfTest.run()
            print("ok")
            return
        }
        if CommandLine.arguments.contains("--local-codex") {
            if let snapshot = CodexQuotaClient.readLocalSessionSnapshot() {
                print("source=\(snapshot.source.rawValue) observed=\(QuotaFormatters.formatISO8601(snapshot.observedAt)) 5h=\(snapshot.fiveHourRemainingPercent.map { String($0) } ?? "—") weekly=\(snapshot.weeklyRemainingPercent.map { String($0) } ?? "—")")
            } else {
                print("unavailable")
            }
            return
        }
        if CommandLine.arguments.contains("--local-costs") {
            let scanner = LocalUsageCostScanner()
            let ranges: [UsageTimeRange] = CommandLine.arguments.contains("--all-ranges")
                ? UsageTimeRange.allCases : [.day]
            for range in ranges {
                let start = Date()
                let customStart = range == .currentCycle ? start.addingTimeInterval(-3 * 86_400) : nil
                async let codex = scanner.scanProvider(.codex, range: range, customStart: customStart, force: true, now: start)
                async let claude = scanner.scanProvider(.claude, range: range, customStart: customStart, force: true, now: start)
                async let agy = scanner.scanProvider(.antigravity, range: range, customStart: customStart, force: true, now: start)
                let (c, cl, a) = try await (codex, claude, agy)
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                func fmtPerf(_ p: PerformanceStats) -> String {
                    let ttft = p.ttftMedianMs.map { QuotaFormatters.ttft($0, estimated: p.isEstimated) } ?? "—"
                    let tps = p.tps.map { QuotaFormatters.tps($0, estimated: p.isEstimated) } ?? "—"
                    return "ttft=\(ttft) (n=\(p.ttftSampleCount)) tps=\(tps) (n=\(p.speedSampleCount))"
                }
                print("[\(range.title)] elapsed=\(elapsedMs)ms")
                print("  codex: \(c.compactDisplayText) (req=\(c.requests), \(fmtPerf(c.performance)), models=\(c.topModels.map(\.shortName).joined(separator: ",")))")
                print("  claude: \(cl.compactDisplayText) (req=\(cl.requests), \(fmtPerf(cl.performance)), models=\(cl.topModels.map(\.shortName).joined(separator: ",")))")
                print("  antigravity: \(a.compactDisplayText) (req=\(a.requests), \(fmtPerf(a.performance)), models=\(a.topModels.map(\.shortName).joined(separator: ",")))")
                if let r = a.routedUsage {
                    print("  antigravity-routed(\(r.label)): ~\(QuotaFormatters.usd(r.usd)) (req=\(r.requests), \(fmtPerf(r.performance)))")
                }
            }
            return
        }
        if CommandLine.arguments.contains("--lifecycle-self-test") {
            try await LifecycleSelfTests.run()
            print("lifecycle ok: backoff, retention, singleton, Codex/AGY responses, process-group cleanup")
            return
        }
        if CommandLine.arguments.contains("--usage-dashboard") {
            let url = try await CodexUsageClient().dashboardURL()
            print(url.absoluteString)
            return
        }
        if CommandLine.arguments.contains("--usage") {
            let snapshot = try await CodexUsageClient().fetchToday()
            let base = snapshot.totalWithoutLongContextUSD.map { String(format: "%.6f", $0) } ?? "unavailable"
            print("today USDWithoutLongContext=\(base) USD=\(snapshot.totalDisplayValue) pricedTokens=\(snapshot.pricedTokensDisplayValue)")
            return
        }
        if CommandLine.arguments.contains("--antigravity") || CommandLine.arguments.contains("--antigravity-local") {
            let client = AntigravityQuotaClient()
            let groups = try await (CommandLine.arguments.contains("--antigravity-local")
                ? client.fetchRunningQuota(desktop: CommandLine.arguments.contains("--desktop")) : client.fetch())
            for group in groups {
                for bucket in group.buckets {
                    print("\(group.name) | \(bucket.window) | \(bucket.remainingPercent.map { String($0) } ?? "—") | \(bucket.resetTime ?? "—")")
                }
            }
            return
        }
        if CommandLine.arguments.contains("--claude-billing") {
            let snapshot = try await ClaudeDesktopUsageClient().fetch(preferCache: false)
            let data = try JSONEncoder().encode(snapshot.extraUsage)
            print(String(decoding: data, as: UTF8.self))
            return
        }
        if CommandLine.arguments.contains("--claude") {
            do {
                let snapshot = try await ClaudeDesktopUsageClient().fetch(preferCache: !CommandLine.arguments.contains("--live"))
                let period: ClaudeQuotaPeriod = CommandLine.arguments.contains("--five-hours") ? .fiveHours : .weekly
                print(snapshot.allModels(period).map { QuotaSnapshot.formatQuotaPercent($0.remainingPercent) } ?? "unavailable")
                if CommandLine.arguments.contains("--details") {
                    let formatter = ISO8601DateFormatter()
                    print("source=\(snapshot.source.rawValue) observed=\(formatter.string(from: snapshot.observedAt))")
                    for window in snapshot.windows where window.isCurrent(at: Date()) {
                        let reset = window.resetsAt.map(formatter.string(from:)) ?? "unavailable"
                        print("\(window.period.rawValue) \(window.scope ?? "all models"): used=\(window.usedPercent)% remaining=\(window.remainingPercent)% reset=\(reset)")
                    }
                }
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
            return
        }

        let client = try CodexQuotaClient(preferAccountAPI: CommandLine.arguments.contains("--codex-api"))
        let snapshot = try await client.fetch()
        if CommandLine.arguments.contains("--details") {
            print("source=\(snapshot.source) fiveHour=\(snapshot.fiveHourRemainingPercent.map { String($0) } ?? "—") weekly=\(snapshot.weeklyRemainingPercent.map { String($0) } ?? "—")")
        }
        print(snapshot.displayValue)
    }

    private static func runSelfTest() throws {
        let accountUsage = Data(#"{"rate_limit":{"primary_window":{"used_percent":21,"limit_window_seconds":18000},"secondary_window":{"used_percent":"37","reset_at":1800604800,"limit_window_seconds":604800}},"credits":{"has_credits":true,"balance":"42.50"}}"#.utf8)
        let apiSnapshot = try QuotaSnapshot.decodeAccountUsage(from: accountUsage, accountIdentifier: "test-account")
        precondition(apiSnapshot.source == .accountAPI && apiSnapshot.accountIdentifier == "test-account")
        precondition(apiSnapshot.fiveHourRemainingPercent == 79 && apiSnapshot.weeklyRemainingPercent == 63)
        precondition(apiSnapshot.weeklyWindowStart == Date(timeIntervalSince1970: 1_800_000_000))
        precondition(apiSnapshot.remainingCredits == 42.5)

        let localAGY = Data(#"{"response":{"groups":[{"displayName":"Claude and GPT models","buckets":[{"window":"5h","remainingFraction":1.0,"disabled":true},{"window":"weekly","remainingFraction":0.0}]},{"displayName":"Gemini Models","buckets":[{"window":"5h","remaining":{"case":"remainingFraction","value":0.75}},{"window":"weekly","remainingFraction":0,"disabled":true}]}]}}"#.utf8)
        let groups = AntigravityQuotaClient.decodeRunningQuota(localAGY)
        precondition(groups.count == 2 && groups[0].name == "Gemini Models" && groups[1].name == "Claude and GPT models")
        let nativeGroups = AntigravityQuotaGroup.nativeGroupsOnly(groups)
        let routedGroups = AntigravityQuotaGroup.routedGroupsOnly(groups)
        precondition(nativeGroups.count == 1 && nativeGroups.first?.name == "Gemini Models")
        precondition(nativeGroups.first?.activeBuckets.count == 1 && nativeGroups.first?.activeBuckets.first?.remainingPercent == 75)
        precondition(routedGroups.count == 1 && routedGroups.first?.name == "Claude and GPT models")
        precondition(routedGroups.first?.buckets.count == 2 && routedGroups.first?.buckets.first(where: { $0.window == "5h" })?.isDisabled == true)
        precondition(routedGroups.first?.activeBuckets.count == 1 && routedGroups.first?.activeBuckets.first?.window == "weekly")

        let accountNow = Date(timeIntervalSince1970: 1_800_000_000)
        let threeDays: TimeInterval = 3 * 24 * 60 * 60
        var account = AccountCycleRecord(
            accountIdentifier: "other", cycleStart: accountNow, resetsAt: accountNow,
            updatedAt: accountNow.addingTimeInterval(-10 * threeDays),
            lastActiveAt: accountNow.addingTimeInterval(-threeDays + 1),
            totalUSD: 12, pricedTokens: 34, pricingVersion: nil
        )
        precondition(account.shouldDisplay(currentAccountIdentifier: "current", now: accountNow))
        account.lastActiveAt = accountNow.addingTimeInterval(-threeDays)
        precondition(!account.shouldDisplay(currentAccountIdentifier: "current", now: accountNow))
        precondition(account.shouldDisplay(currentAccountIdentifier: "other", now: accountNow))
        account.lastActiveAt = accountNow
        let restoredAccount = try JSONDecoder().decode(AccountCycleRecord.self, from: JSONEncoder().encode(account))
        precondition(restoredAccount.shouldDisplay(currentAccountIdentifier: "current", now: accountNow))
        let legacyAccount = try JSONDecoder().decode(AccountCycleRecord.self, from: Data(#"{"accountIdentifier":"old","cycleStart":0,"resetsAt":0,"updatedAt":0,"totalUSD":12,"pricedTokens":34}"#.utf8))
        precondition(legacyAccount.lastActiveAt == nil)
        precondition(!legacyAccount.shouldDisplay(currentAccountIdentifier: "current", now: accountNow))
        precondition(legacyAccount.totalUSD == 12 && legacyAccount.pricedTokens == 34)

        let singleWindow = Data(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":86,"resetsAt":1790411678},"secondary":null}}}"#.utf8)
        let singleSnapshot = try QuotaSnapshot.decode(from: singleWindow)
        precondition(singleSnapshot.remainingPercent == 14)
        precondition(singleSnapshot.weeklyUsedPercent == nil)
        precondition(singleSnapshot.weeklyWindowStart == nil)
        precondition(singleSnapshot.windowStart == nil)

        let twoWindows = Data(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":20,"windowDurationMins":300,"resetsAt":100},"secondary":{"usedPercent":65,"windowDurationMins":10080,"resetsAt":200}}}}"#.utf8)
        let twoWindowSnapshot = try QuotaSnapshot.decode(from: twoWindows, accountIdentifier: "account-a")
        precondition(twoWindowSnapshot.remainingPercent == 35)
        precondition(twoWindowSnapshot.weeklyUsedPercent == 65)
        precondition(twoWindowSnapshot.resetsAt == Date(timeIntervalSince1970: 200))
        precondition(twoWindowSnapshot.windowStart == Date(timeIntervalSince1970: 200 - 10_080 * 60))
        precondition(twoWindowSnapshot.weeklyWindowStart == Date(timeIntervalSince1970: 200 - 10_080 * 60))
        precondition(twoWindowSnapshot.accountIdentifier == "account-a")

        let exhausted = Data(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":100,"resetsAt":300},"secondary":null,"credits":{"hasCredits":true,"balance":"1415.9018750000"}}}}"#.utf8)
        let exhaustedSnapshot = try QuotaSnapshot.decode(from: exhausted)
        precondition(exhaustedSnapshot.remainingPercent == 0)
        precondition(exhaustedSnapshot.displayValue == "1415.9")
        precondition(exhaustedSnapshot.creditsDisplayValue == "1415.9")
        precondition(exhaustedSnapshot.isDisplayingCredits)

        let nearlyExhausted = Data(#"{"result":{"rateLimits":{"primary":{"usedPercent":99.6,"windowDurationMins":300},"credits":{"hasCredits":true,"balance":"100"}}}}"#.utf8)
        let nearlyExhaustedSnapshot = try QuotaSnapshot.decode(from: nearlyExhausted)
        precondition(nearlyExhaustedSnapshot.remainingPercent == 0.4)
        precondition(nearlyExhaustedSnapshot.displayValue == "0.4")
        precondition(!nearlyExhaustedSnapshot.isDisplayingCredits)
        precondition(nearlyExhaustedSnapshot.weeklyResetsAt == nil)

        let fractionalWindows = Data(#"{"result":{"rateLimits":{"primary":{"usedPercent":86.125,"windowDurationMins":10080},"secondary":{"usedPercent":86.1}}}}"#.utf8)
        let fractionalSnapshot = try QuotaSnapshot.decode(from: fractionalWindows)
        precondition(fractionalSnapshot.remainingPercent == 13.875)
        precondition(fractionalSnapshot.displayValue == "13.875")
        precondition(fractionalSnapshot.weeklyUsedPercent == 86.125)
        let tinyRemainder = Data(#"{"result":{"rateLimits":{"primary":{"usedPercent":99.9999}}}}"#.utf8)
        let tinySnapshot = try QuotaSnapshot.decode(from: tinyRemainder)
        precondition(tinySnapshot.displayValue == "0.0001")

        let weeklyOnly = Data(#"{"result":{"rateLimits":{"primary":{"usedPercent":25,"windowDurationMins":10080,"resetsAt":200},"secondary":null}}}"#.utf8)
        let weeklyOnlySnapshot = try QuotaSnapshot.decode(from: weeklyOnly)
        precondition(weeklyOnlySnapshot.remainingPercent == 75)
        precondition(weeklyOnlySnapshot.weeklyUsedPercent == 25)
        precondition(weeklyOnlySnapshot.weeklyWindowStart == Date(timeIntervalSince1970: 200 - 10_080 * 60))

        let shortWindow = Data(#"{"result":{"rateLimits":{"primary":{"usedPercent":90,"windowDurationMins":300,"resetsAt":100},"secondary":{"usedPercent":65,"windowDurationMins":10080,"resetsAt":200}}}}"#.utf8)
        let shortWindowSnapshot = try QuotaSnapshot.decode(from: shortWindow)
        precondition(shortWindowSnapshot.windowStart == Date(timeIntervalSince1970: 100 - 300 * 60))

        let invalidUsage = Data(#"{"result":{"rateLimits":{"primary":{"usedPercent":"NaN"},"secondary":{"usedPercent":50,"resetsAt":123}}}}"#.utf8)
        let validWindowSnapshot = try QuotaSnapshot.decode(from: invalidUsage)
        precondition(validWindowSnapshot.resetsAt == Date(timeIntervalSince1970: 123))

        let noCredits = Data(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":1,"windowDurationMins":10080,"resetsAt":400},"secondary":null,"credits":{"hasCredits":false,"balance":"0"}}}}"#.utf8)
        let noCreditsSnapshot = try QuotaSnapshot.decode(from: noCredits)
        precondition(noCreditsSnapshot.remainingCredits == nil)
        precondition(noCreditsSnapshot.creditsDisplayValue == nil)

        let claudeData = Data(#"{"five_hour":{"utilization":19},"seven_day":{"utilization":19},"limits":[{"kind":"session","group":"session","percent":3,"is_active":false,"resets_at":"2026-10-05T09:10:00.000000+00:00"},{"kind":"weekly_all","group":"weekly","percent":27,"resets_at":"2026-10-06T03:00:00+00:00"}]}"#.utf8)
        let claudeNow = ISO8601DateFormatter().date(from: "2026-10-05T09:00:00Z")!
        let claudeSnapshot = try ClaudeDesktopUsageSnapshot.decode(from: claudeData, observedAt: claudeNow)
        precondition(claudeSnapshot.windows.count == 2)
        precondition(claudeSnapshot.allModels(.weekly, at: claudeNow)?.remainingPercent == 73)
        precondition(claudeSnapshot.allModels(.fiveHours, at: claudeNow)?.remainingPercent == 97)
        precondition(claudeSnapshot.allModels(.fiveHours, at: claudeNow.addingTimeInterval(600)) == nil)
        precondition(claudeSnapshot.windows.allSatisfy { $0.resetsAt != nil })

        let claudeZeroSnapshot = try ClaudeDesktopUsageSnapshot.decode(from: Data(#"{"limits":[{"kind":"session","percent":0},{"kind":"weekly_all","percent":0}]}"#.utf8))
        precondition(claudeZeroSnapshot.windows.count == 2)
        precondition(claudeZeroSnapshot.allModels(.weekly)?.remainingPercent == 100)
        let claudeEmptySnapshot = try ClaudeDesktopUsageSnapshot.decode(from: Data(#"{"fh":19,"sd":19,"limits":[]}"#.utf8))
        precondition(claudeEmptySnapshot.windows.isEmpty)
        precondition(claudeEmptySnapshot.allModels(.weekly) == nil)

        // The old history format must never become a fallback again.
        for legacy in [#"{}"#, #"{"fh":19,"sd":19}"#, #"{"five_hour":{"utilization":19}}"#, #"{"limits":null}"#, #"{"limits":[{"kind":"session"}]}"#] {
            precondition((try? ClaudeDesktopUsageSnapshot.decode(from: Data(legacy.utf8))) == nil)
        }
        let claudeStoredData = Data(#"{"limits":[{"kind":"weekly_sonnet","group":"weekly","scope":{"model":{"display_name":"Sonnet"}},"percent":72.75}]}"#.utf8)
        let claudeStoredSnapshot = try ClaudeDesktopUsageSnapshot.decode(from: claudeStoredData)
        precondition(claudeStoredSnapshot.windows.count == 1)
        precondition(claudeStoredSnapshot.windows.first?.scope == "Sonnet")
        precondition(claudeStoredSnapshot.windows.first?.remainingPercent == 27.25)
        precondition(claudeStoredSnapshot.allModels(.weekly) == nil)

        let claudeScopedData = Data(#"{"limits":[{"kind":"weekly_all","percent":20,"is_active":false},{"kind":"weekly_scoped","group":"weekly","scope":{"model":{"display_name":"Fable"}},"percent":23},{"kind":"weekly_cowork","group":"weekly","scope":{"surface":{"display_name":"Cowork"}},"percent":80},{"kind":"unknown_limit","percent":101},{"kind":"session","percent":99,"is_active":false}]}"#.utf8)
        let claudeScopedSnapshot = try ClaudeDesktopUsageSnapshot.decode(from: claudeScopedData)
        precondition(claudeScopedSnapshot.windows.count == 4)
        precondition(claudeScopedSnapshot.windows.compactMap(\.scope) == ["Fable", "Cowork"])
        precondition(claudeScopedSnapshot.allModels(.weekly)?.remainingPercent == 80)

        let claudeUnavailable = Data(#"{"five_hour":null,"seven_day":null,"limits":[],"member_dashboard_available":false}"#.utf8)
        let unavailableSnapshot = try ClaudeDesktopUsageSnapshot.decode(from: claudeUnavailable)
        precondition(unavailableSnapshot.windows.isEmpty)
        precondition(unavailableSnapshot.allModels(.fiveHours) == nil)

        let costData = Data(#"{"summary":{"cost":{"available":true,"pricingVersion":"2026-09-23","billableTokens":1000000,"pricedTokens":800000,"unpricedTokens":200000,"pricingCoverage":0.8,"total":12.3456789}}}"#.utf8)
        let costSnapshot = try APIEquivalentCostSnapshot.decode(from: costData)
        precondition(costSnapshot.totalDisplayValue == "12.345679")
        precondition(costSnapshot.totalWithoutLongContextUSD == nil)
        let dualCostData = Data(#"{"summary":{"cost":{"available":true,"billableTokens":1000,"pricedTokens":1000,"unpricedTokens":0,"pricingCoverage":1,"total":12.5,"totalWithoutLongContext":8.25}}}"#.utf8)
        let dualCost = try APIEquivalentCostSnapshot.decode(from: dualCostData)
        precondition(dualCost.totalUSD == 12.5 && dualCost.totalWithoutLongContextUSD == 8.25)
        precondition(costSnapshot.coverageDisplayValue == "80")
        precondition(costSnapshot.billableTokensDisplayValue == "1,000,000")
        precondition(costSnapshot.pricedTokensDisplayValue == "800,000")
        precondition(costSnapshot.unpricedTokensDisplayValue == "200,000")

        // Reminder alarm unit tests (once, daily, 3-day pre-expiry)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let t0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9, minute: 0))!
        let onceTarget = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9, minute: 30))!
        var onceAlarm = ReminderAlarm(title: "喝水", targetDate: onceTarget, repeatRule: .once)
        precondition(onceAlarm.dueTriggerKey(at: t0, calendar: cal) == nil)
        precondition(onceAlarm.nextFireDate(after: t0, calendar: cal) == onceTarget)
        let dueKey = onceAlarm.dueTriggerKey(at: onceTarget, calendar: cal)
        precondition(dueKey == "once:2026-12-03_09:30")
        onceAlarm.lastTriggeredKey = dueKey
        precondition(onceAlarm.dueTriggerKey(at: onceTarget, calendar: cal) == nil)

        var dailyAlarm = ReminderAlarm(title: "日报", targetDate: onceTarget, repeatRule: .daily)
        precondition(dailyAlarm.nextFireDate(after: t0, calendar: cal) == onceTarget)
        let dailyKey = dailyAlarm.dueTriggerKey(at: onceTarget, calendar: cal)
        precondition(dailyKey == "daily:2026-12-03")
        dailyAlarm.lastTriggeredKey = dailyKey
        let nextDayFire = dailyAlarm.nextFireDate(after: onceTarget, calendar: cal)!
        precondition(cal.component(.day, from: nextDayFire) == 4 && cal.component(.hour, from: nextDayFire) == 9 && cal.component(.minute, from: nextDayFire) == 30)

        let expiryTarget = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 10, minute: 0))!
        let pre3Alarm = ReminderAlarm(title: "续费", targetDate: expiryTarget, repeatRule: .beforeExpiry3Days)
        let tBeforeWindow = cal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 10, minute: 0))!
        precondition(pre3Alarm.dueTriggerKey(at: tBeforeWindow, calendar: cal) == nil)
        let tWindowDay1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10, minute: 0))!
        precondition(pre3Alarm.dueTriggerKey(at: tWindowDay1, calendar: cal) == "pre3:2026-12-03|2026-12-06")

        // Custom harness + desktop widget slot selection unit tests
        let harnessDir = FileManager.default.temporaryDirectory.appendingPathComponent("harness-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: harnessDir) }
        try FileManager.default.createDirectory(at: harnessDir, withIntermediateDirectories: true)
        try """
        {"id":"opencode","name":"OpenCode","shortName":"OC","symbol":"terminal","accentHex":"#22C55E","primaryRemainingPercent":84}
        """.write(to: harnessDir.appendingPathComponent("opencode.json"), atomically: true, encoding: .utf8)
        let loadedHarnesses = CustomHarnessLoader.loadAll(directory: harnessDir)
        precondition(loadedHarnesses.count == 1 && loadedHarnesses[0].id == "opencode" && loadedHarnesses[0].primaryRemainingPercent == 84)
        precondition(CustomHarnessLoader.sanitizeID("../evil") == nil && CustomHarnessLoader.sanitizeID("cursor_pro-1") == "cursor_pro-1")
        try CustomHarnessLoader.save(
            CustomHarnessSnapshot(id: "cursor", name: "Cursor", shortName: "Cursor", primaryRemainingPercent: 77, spendUSD: 11.5, budgetUSD: 20, tokens: 12_000_000, requests: 88),
            into: harnessDir
        )
        let afterSave = CustomHarnessLoader.loadAll(directory: harnessDir)
        precondition(afterSave.count == 2 && afterSave.first(where: { $0.id == "cursor" })?.tokens == 12_000_000)
        try CustomHarnessLoader.delete(id: "cursor", in: harnessDir)
        precondition(CustomHarnessLoader.loadAll(directory: harnessDir).count == 1)
        let slotRoundTrip = try JSONDecoder().decode(
            [DesktopWidgetSlotSelection].self,
            from: JSONEncoder().encode([DesktopWidgetSlotSelection.builtin(.codexWeekly), .builtin(.nextAlarm), .customHarness(id: "opencode")])
        )
        precondition(slotRoundTrip == [.builtin(.codexWeekly), .builtin(.nextAlarm), .customHarness(id: "opencode")])
        precondition(DesktopWidgetLabelMode(rawValue: "titleAndValue") == .titleAndValue)
        precondition(DesktopWidgetValueMode(rawValue: "used") == .used)

        // Local Codex session rate_limits decoding + Codable round-trip
        let localRateLimits: [String: Any] = [
            "primary": ["used_percent": 8.0, "window_minutes": 300, "resets_at": 1_800_018_000],
            "secondary": ["used_percent": 1.0, "window_minutes": 10_080, "resets_at": 1_800_604_800],
            "credits": ["has_credits": false, "balance": "0"],
            "plan_type": "plus",
        ]
        let localSnap = try QuotaSnapshot.decodeLocalRateLimits(
            localRateLimits,
            observedAt: Date(timeIntervalSince1970: 1_800_000_000),
            accountIdentifier: "acc-123"
        )
        precondition(localSnap.source == .localSession)
        precondition(localSnap.fiveHourRemainingPercent == 92)
        precondition(localSnap.weeklyRemainingPercent == 99)
        precondition(localSnap.planType == "plus")
        let roundTrippedCodex = try JSONDecoder().decode(QuotaSnapshot.self, from: JSONEncoder().encode(localSnap))
        precondition(roundTrippedCodex == localSnap)
        let roundTrippedClaude = try JSONDecoder().decode(ClaudeDesktopUsageSnapshot.self, from: JSONEncoder().encode(claudeSnapshot))
        precondition(roundTrippedClaude == claudeSnapshot)
    }

    private static func runLocalCostSelfTest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cost-scanner-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let now = Date()
        let tStartCodex = now.addingTimeInterval(-100)
        let tEndCodex = now.addingTimeInterval(-50)
        let tsCodexStart = QuotaFormatters.formatISO8601(tStartCodex)
        let tsCodexFirstMs = Int64(((tStartCodex.timeIntervalSince1970 + 2.0) * 1000.0).rounded())
        let tsCodexEnd = QuotaFormatters.formatISO8601(tEndCodex)

        let tStartClaude = now.addingTimeInterval(-80)
        let tEndClaude = now.addingTimeInterval(-60)
        let tsClaudeStart = QuotaFormatters.formatISO8601(tStartClaude)
        let tsClaudeEnd = QuotaFormatters.formatISO8601(tEndClaude)
        let ts = QuotaFormatters.formatISO8601(now.addingTimeInterval(-60))

        // Synthetic Codex session (with turn_context -> item_completed.started_at_ms -> token_usage_record -> token_count)
        let codexDir = root.appendingPathComponent(".codex/sessions/2026/12/03", isDirectory: true)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let codexJSONL = """
        {"timestamp":"\(tsCodexStart)","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}
        {"timestamp":"\(tsCodexEnd)","type":"response_item","payload":{"type":"reasoning"}}
        {"timestamp":"\(tsCodexEnd)","type":"event_msg","payload":{"type":"item_completed","item":{"type":"Reasoning"},"started_at_ms":\(tsCodexFirstMs)}}
        {"timestamp":"\(tsCodexEnd)","type":"token_usage_record","payload":{"usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000}}}
        {"timestamp":"\(tsCodexEnd)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000},"last_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000}}}}
        {"timestamp":"\(tsCodexEnd)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000},"last_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000}}}}
        """
        try codexJSONL.write(to: codexDir.appendingPathComponent("rollout.jsonl"), atomically: true, encoding: .utf8)

        // Synthetic Claude session (with api-request + thinkingDurationMs + streaming duplicate message.id)
        let claudeDir = root.appendingPathComponent(".claude/projects/demo", isDirectory: true)
        try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let claudeJSONL = """
        {"type":"api-request","id":"req_1","timestamp":"\(tsClaudeStart)"}
        {"type":"assistant","uuid":"u_1","requestRef":"req_1","apiBlockIndex":0,"thinkingDurationMs":18000,"timestamp":"\(tsClaudeEnd)","message":{"id":"msg_1","model":"claude-opus-5-5","content":[{"type":"thinking"}],"usage":{"input_tokens":10000,"cache_read_input_tokens":100000,"cache_creation_input_tokens":0,"output_tokens":100}}}
        {"type":"assistant","uuid":"u_2","requestRef":"req_1","apiBlockIndex":1,"timestamp":"\(tsClaudeEnd)","message":{"id":"msg_1","model":"claude-opus-5-5","content":[{"type":"text"}],"usage":{"input_tokens":10000,"cache_read_input_tokens":100000,"cache_creation_input_tokens":0,"output_tokens":2000}}}
        """
        try claudeJSONL.write(to: claudeDir.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)

        // Synthetic AGY CLI transcript (explicit "model" + duplicate step_index)
        let agyDir = root.appendingPathComponent(".gemini/antigravity-cli/brain/conv-1/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: agyDir, withIntermediateDirectories: true)
        let agyJSONL = """
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(ts)","model":"gemini-4-neon-xhigh","input_tokens":10000,"cache_read_tokens":100000,"output_tokens":1000}
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(ts)","model":"gemini-4-neon-xhigh","input_tokens":10000,"cache_read_tokens":100000,"output_tokens":2000}
        {"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(ts)","model":"claude-opus-5-5-medium","input_tokens":50000,"cache_read_tokens":0,"output_tokens":5000}
        """
        try agyJSONL.write(to: agyDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        // Synthetic AGY IDE parent transcript + companion native SQLite DB with exact protobuf TTFT (2.5s) & streaming (4.0s)
        let parentID = "11111111-2222-3333-4444-555555555555"
        let agyIdeParentDir = root.appendingPathComponent(".gemini/antigravity/brain/\(parentID)/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: agyIdeParentDir, withIntermediateDirectories: true)
        let agyParentJSONL = """
        {"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"\(ts)","content":"<USER_REQUEST>\\nhi\\n</USER_REQUEST>\\n<USER_SETTINGS_CHANGE>\\nThe user changed setting `Model Selection` from None to Gemini 4 Hydrogen (High). No need to comment.\\n</USER_SETTINGS_CHANGE>"}
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(ts)","input_tokens":100000,"cache_read_tokens":100000,"output_tokens":10000,"thinking":"checking \\"model\\":\\"fake-unpriced\\" in prose"}
        """
        try agyParentJSONL.write(to: agyIdeParentDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let agyConvDir = root.appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true)
        try fm.createDirectory(at: agyConvDir, withIntermediateDirectories: true)
        try writeSyntheticAGYNativeDB(
            at: agyConvDir.appendingPathComponent("\(parentID).db").path,
            stepIndex: 1,
            genIndex: 0,
            firstTokenSec: 2,
            firstTokenNanos: 500_000_000,
            streamingSec: 4,
            streamingNanos: 0
        )

        // Synthetic AGY IDE subagent transcript (inherits parent model via sender=<parentID>)
        let agySubDir = root.appendingPathComponent(".gemini/antigravity/brain/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: agySubDir, withIntermediateDirectories: true)
        let agySubJSONL = """
        {"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"\(ts)","content":"[Message] timestamp=\(ts) sender=\(parentID) priority=HIGH"}
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(ts)","input_tokens":100000,"cache_read_tokens":0,"output_tokens":10000}
        """
        try agySubJSONL.write(to: agySubDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let scanner = LocalUsageCostScanner(homeDirectory: root)
        let result = try await scanner.scanIfNeeded(force: true, now: now)
        precondition(result.codex.requests == 1)
        precondition(abs(result.codex.usd - 0.205) < 0.0001)
        precondition(result.codex.performance.isEstimated)
        precondition(abs((result.codex.performance.ttftMedianMs ?? 0) - 2000) < 10)
        precondition(abs((result.codex.performance.tps ?? 0) - 200.0) < 0.5)

        precondition(result.claude.requests == 1)
        precondition(abs(result.claude.usd - 0.12) < 0.0001)
        precondition(result.claude.performance.isEstimated)
        precondition(abs((result.claude.performance.ttftMedianMs ?? 0) - 2000) < 10)
        precondition(abs((result.claude.performance.tps ?? 0) - 100.0) < 0.5)

        precondition(result.antigravity.requests == 3)
        precondition(result.antigravity.unpricedTokens == 0)
        precondition(abs(result.antigravity.usd - 0.5325) < 0.0001)
        precondition(!result.antigravity.performance.isEstimated)
        precondition(abs((result.antigravity.performance.ttftMedianMs ?? 0) - 2500) < 1)
        precondition(abs((result.antigravity.performance.tps ?? 0) - 2500.0) < 0.5)
        precondition(result.antigravity.topModels.allSatisfy { !$0.name.contains("opus") && !$0.name.contains("claude") })
        guard let agyRouted = result.antigravity.routedUsage else {
            preconditionFailure("Expected separate AGY routedUsage for Opus")
        }
        precondition(agyRouted.label == "Opus")
        precondition(agyRouted.requests == 1)
        precondition(agyRouted.totalTokens == 55_000)
        precondition(abs(agyRouted.usd - 0.375) < 0.0001)
        precondition(agyRouted.topModels.first?.name == "claude-opus-5-5-medium")

        let agyCycleWindow = try await scanner.scanWindow(.antigravity, start: now.addingTimeInterval(-3600), end: now, force: true)
        precondition(agyCycleWindow.requests == 3 && abs(agyCycleWindow.usd - 0.5325) < 0.0001)
        let agyRoutedWindow = try await scanner.scanWindow(.antigravity, start: now.addingTimeInterval(-3600), end: now, force: true, routedOnly: true)
        precondition(agyRoutedWindow.requests == 1 && abs(agyRoutedWindow.usd - 0.375) < 0.0001)

        // Verify .currentCycle & .all ranges across providers
        let cycleRes = try await scanner.scanProvider(.claude, range: .currentCycle, customStart: now.addingTimeInterval(-3600), force: true, now: now)
        precondition(cycleRes.requests == 1 && cycleRes.buckets.count == UsageTimeRange.currentCycle.bucketCount)
        let allRes = try await scanner.scanProvider(.codex, range: .all, force: true, now: now)
        precondition(allRes.requests == 1 && allRes.buckets.count == UsageTimeRange.all.bucketCount && allRes.periodStart != nil)
    }

    private static func writeSyntheticAGYNativeDB(
        at path: String,
        stepIndex: Int64,
        genIndex: Int64,
        firstTokenSec: UInt64,
        firstTokenNanos: UInt64,
        streamingSec: UInt64,
        streamingNanos: UInt64
    ) throws {
        func varint(_ value: UInt64) -> [UInt8] {
            var v = value
            var out: [UInt8] = []
            repeat {
                var byte = UInt8(v & 0x7F)
                v >>= 7
                if v != 0 { byte |= 0x80 }
                out.append(byte)
            } while v != 0
            return out
        }
        func lenField(_ tag: UInt64, _ payload: [UInt8]) -> [UInt8] {
            varint((tag << 3) | 2) + varint(UInt64(payload.count)) + payload
        }
        func duration(_ sec: UInt64, _ nanos: UInt64) -> [UInt8] {
            var out: [UInt8] = []
            if sec != 0 { out += varint((1 << 3) | 0) + varint(sec) }
            if nanos != 0 { out += varint((2 << 3) | 0) + varint(nanos) }
            return out
        }

        var genRef: [UInt8] = []
        if genIndex != 0 { genRef += varint((3 << 3) | 0) + varint(UInt64(genIndex)) }
        let stepMeta = lenField(20, genRef)

        let respPayload = lenField(11, duration(firstTokenSec, firstTokenNanos))
            + lenField(12, duration(streamingSec, streamingNanos))
        let genMeta = lenField(1, respPayload)

        var db: OpaquePointer?
        precondition(sqlite3_open(path, &db) == SQLITE_OK && db != nil)
        defer { sqlite3_close(db) }
        // Exercise real WAL-mode closed DB behavior (after sqlite3_close removes -wal/-shm, macOS libsqlite3
        // requires `mode=ro&immutable=1` to avoid SQLITE_CANTOPEN).
        precondition(sqlite3_exec(db, "PRAGMA journal_mode=WAL; CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, metadata BLOB); CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB);", nil, nil, nil) == SQLITE_OK)

        var stmt1: OpaquePointer?
        precondition(sqlite3_prepare_v2(db, "INSERT INTO steps (idx, step_type, metadata) VALUES (?, 15, ?)", -1, &stmt1, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt1) }
        sqlite3_bind_int64(stmt1, 1, stepIndex)
        _ = stepMeta.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt1, 2, ptr.baseAddress, Int32(ptr.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        precondition(sqlite3_step(stmt1) == SQLITE_DONE)

        var stmt2: OpaquePointer?
        precondition(sqlite3_prepare_v2(db, "INSERT INTO gen_metadata (idx, data) VALUES (?, ?)", -1, &stmt2, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt2) }
        sqlite3_bind_int64(stmt2, 1, genIndex)
        _ = genMeta.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt2, 2, ptr.baseAddress, Int32(ptr.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        precondition(sqlite3_step(stmt2) == SQLITE_DONE)
    }
}
