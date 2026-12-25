import CodexQuotaCore
import Foundation
import SQLite3

@main
struct CodexQuotaProbe {
    static func main() async throws {
        if CommandLine.arguments.contains("--self-test") {
            try runSelfTest()
            try runMultiAccountSelfTest()
            try runQuotaResetInferenceSelfTest()
            try await runLocalCostSelfTest()
            try await runMultiAccountCostSelfTest()
            try ClaudeCacheSelfTest.run()
            print("ok")
            return
        }
        if CommandLine.arguments.contains("--accounts") {
            try await runAccountsProbe()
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

        let cliUsageJSON = Data(#"{"conversation_id":"","status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Workspace Info"},{"name":"Claude and GPT models","buckets":[{"name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.99,"reset_time":"2026-12-22T13:07:35Z"},{"name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"disabled":true}]},{"name":"Gemini Models","buckets":[{"name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.625,"reset_time":"2026-12-19T21:54:26Z"},{"name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.93,"reset_time":"2026-12-16T11:06:34Z"}]}]}}}"#.utf8)
        let cliGroups = AntigravityQuotaClient.decodeCommandResponse(cliUsageJSON) ?? []
        precondition(cliGroups.count == 2 && cliGroups[0].name == "Gemini Models" && cliGroups[1].name == "Claude and GPT models")
        precondition(cliGroups[0].buckets.first(where: { $0.window == "weekly" })?.remainingPercent == 62.5)
        precondition(cliGroups[1].buckets.first(where: { $0.window == "5h" })?.isDisabled == true)
        precondition(cliGroups[1].activeBuckets.count == 1)
        let cliGroupsRoundTrip = try JSONDecoder().decode([AntigravityQuotaGroup].self, from: JSONEncoder().encode(cliGroups))
        precondition(cliGroupsRoundTrip == cliGroups)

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
        var alarmCal = Calendar(identifier: .gregorian)
        alarmCal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let t0 = alarmCal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9, minute: 0))!
        let onceTarget = alarmCal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9, minute: 30))!
        var onceAlarm = ReminderAlarm(title: "喝水", targetDate: onceTarget, repeatRule: .once)
        precondition(onceAlarm.dueTriggerKey(at: t0, calendar: alarmCal) == nil)
        precondition(onceAlarm.nextFireDate(after: t0, calendar: alarmCal) == onceTarget)
        let dueKey = onceAlarm.dueTriggerKey(at: onceTarget, calendar: alarmCal)
        precondition(dueKey == "once:2026-12-03_09:30")
        onceAlarm.lastTriggeredKey = dueKey
        precondition(onceAlarm.dueTriggerKey(at: onceTarget, calendar: alarmCal) == nil)

        var dailyAlarm = ReminderAlarm(title: "日报", targetDate: onceTarget, repeatRule: .daily)
        precondition(dailyAlarm.nextFireDate(after: t0, calendar: alarmCal) == onceTarget)
        let dailyKey = dailyAlarm.dueTriggerKey(at: onceTarget, calendar: alarmCal)
        precondition(dailyKey == "daily:2026-12-03")
        dailyAlarm.lastTriggeredKey = dailyKey
        let nextDayFire = dailyAlarm.nextFireDate(after: onceTarget, calendar: alarmCal)!
        precondition(alarmCal.component(.day, from: nextDayFire) == 4 && alarmCal.component(.hour, from: nextDayFire) == 9 && alarmCal.component(.minute, from: nextDayFire) == 30)

        let expiryTarget = alarmCal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 10, minute: 0))!
        let pre3Alarm = ReminderAlarm(title: "订阅续费", targetDate: expiryTarget, repeatRule: .beforeExpiry3Days)
        let tBeforeWindow = alarmCal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 10, minute: 0))!
        precondition(pre3Alarm.dueTriggerKey(at: tBeforeWindow, calendar: alarmCal) == nil)
        let tWindowDay1 = alarmCal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10, minute: 0))!
        precondition(pre3Alarm.dueTriggerKey(at: tWindowDay1, calendar: alarmCal) == "pre3:2026-12-03|2026-12-06")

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
        let cal = Calendar.autoupdatingCurrent
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let daySubpath = String(format: "%04d/%02d/%02d", comps.year ?? 2026, comps.month ?? 12, comps.day ?? 15)
        let codexDir = root.appendingPathComponent(".codex/sessions/\(daySubpath)", isDirectory: true)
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
        precondition(abs(result.claude.usd - 0.10) < 0.0001, "Expected Claude Opus 5.5 $0.10, got \(result.claude.usd)")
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
        precondition(abs(agyRouted.usd - 0.30) < 0.0001, "Expected AGY routed Opus 5.5 $0.30, got \(agyRouted.usd)")
        precondition(agyRouted.topModels.first?.name == "claude-opus-5-5-medium")

        let agyCycleWindow = try await scanner.scanWindow(.antigravity, start: now.addingTimeInterval(-3600), end: now, force: true)
        precondition(agyCycleWindow.requests == 3 && abs(agyCycleWindow.usd - 0.5325) < 0.0001)
        let agyRoutedWindow = try await scanner.scanWindow(.antigravity, start: now.addingTimeInterval(-3600), end: now, force: true, routedOnly: true)
        precondition(agyRoutedWindow.requests == 1 && abs(agyRoutedWindow.usd - 0.30) < 0.0001)

        // Verify .currentCycle & .all ranges across providers
        let cycleRes = try await scanner.scanProvider(.claude, range: .currentCycle, customStart: now.addingTimeInterval(-3600), force: true, now: now)
        precondition(cycleRes.requests == 1 && cycleRes.buckets.count == UsageTimeRange.currentCycle.bucketCount)
        let allRes = try await scanner.scanProvider(.codex, range: .all, force: true, now: now)
        precondition(allRes.requests == 1 && allRes.buckets.count == UsageTimeRange.all.bucketCount && allRes.periodStart != nil)

        // Verify GPT-6.3 Astra pricing: Codex Standard, API Long-Context (>272K + cache write), Fast Mode (2x), and Healthcare variant
        let gpt63Root = FileManager.default.temporaryDirectory.appendingPathComponent("gpt63-cost-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: gpt63Root) }
        let gpt63Dir = gpt63Root.appendingPathComponent(".codex/sessions/\(daySubpath)", isDirectory: true)
        try fm.createDirectory(at: gpt63Dir, withIntermediateDirectories: true)

        // 1) Codex subscription Standard: 50K uncached ($0.40) + 50K cached ($0.02) + 10K output ($0.40) = $0.82
        let stdJSONL = """
        {"timestamp":"\(tsCodexStart)","type":"session_meta","payload":{"id":"s-63-std","creator_account_id":"acct-63-std"}}
        {"timestamp":"\(tsCodexStart)","type":"turn_context","payload":{"model":"gpt-6.3-astra"}}
        {"timestamp":"\(tsCodexEnd)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"cache_write_input_tokens":10000,"output_tokens":10000},"last_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"cache_write_input_tokens":10000,"output_tokens":10000}}}}
        """
        try stdJSONL.write(to: gpt63Dir.appendingPathComponent("rollout-63-std.jsonl"), atomically: true, encoding: .utf8)

        // 2) API Key Long-Context (>272K) + cache write:
        //    input=300K, cached=200K, cache_write=50K => uncached=50K
        //    Long-context multipliers: 2x input/cached/cacheWrite, 1.5x output
        //    50K*$16 ($0.80) + 200K*$0.80 ($0.16) + 50K*$20 ($1.00) + 10K*$60 ($0.60) = $2.56
        let apiLongJSONL = """
        {"timestamp":"\(tsCodexStart)","type":"session_meta","payload":{"id":"s-63-api","auth_mode":"api_key","creator_account_id":"acct-63-api"}}
        {"timestamp":"\(tsCodexStart)","type":"turn_context","payload":{"model":"gpt-6.3-astra"}}
        {"timestamp":"\(tsCodexEnd)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":300000,"cached_input_tokens":200000,"cache_write_input_tokens":50000,"output_tokens":10000},"last_token_usage":{"input_tokens":300000,"cached_input_tokens":200000,"cache_write_input_tokens":50000,"output_tokens":10000}}}}
        """
        try apiLongJSONL.write(to: gpt63Dir.appendingPathComponent("rollout-63-api-long.jsonl"), atomically: true, encoding: .utf8)

        // 3) Fast Mode (service_tier: priority -> 2x): 50K uncached ($0.80) + 50K cached ($0.04) + 10K output ($0.80) = $1.64
        let fastJSONL = """
        {"timestamp":"\(tsCodexStart)","type":"session_meta","payload":{"id":"s-63-fast","creator_account_id":"acct-63-fast"}}
        {"timestamp":"\(tsCodexStart)","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-6.3-astra","service_tier":"priority"}}}
        {"timestamp":"\(tsCodexStart)","type":"turn_context","payload":{"model":"gpt-6.3-astra"}}
        {"timestamp":"\(tsCodexEnd)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000},"last_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000}}}}
        """
        try fastJSONL.write(to: gpt63Dir.appendingPathComponent("rollout-63-fast.jsonl"), atomically: true, encoding: .utf8)

        // 4) Healthcare variant: same $8 / $0.40 / $40 -> $0.82
        let hcJSONL = """
        {"timestamp":"\(tsCodexStart)","type":"session_meta","payload":{"id":"s-63-hc","creator_account_id":"acct-63-hc"}}
        {"timestamp":"\(tsCodexStart)","type":"turn_context","payload":{"model":"gpt-6.3-astra-healthcare"}}
        {"timestamp":"\(tsCodexEnd)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000},"last_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000}}}}
        """
        try hcJSONL.write(to: gpt63Dir.appendingPathComponent("rollout-63-hc.jsonl"), atomically: true, encoding: .utf8)

        let gpt63Scanner = LocalUsageCostScanner(homeDirectory: gpt63Root)
        let stdSummary = try await gpt63Scanner.scanProvider(.codex, range: .day, force: true, now: now, accountFilter: .codexAccount("acct-63-std"))
        precondition(stdSummary.requests == 1 && abs(stdSummary.usd - 0.82) < 0.0001, "Expected GPT-6.3 Standard $0.82, got \(stdSummary.usd)")
        let apiLongSummary = try await gpt63Scanner.scanProvider(.codex, range: .day, force: true, now: now, accountFilter: .codexAccount("acct-63-api"))
        precondition(apiLongSummary.requests == 1 && abs(apiLongSummary.usd - 2.56) < 0.0001, "Expected GPT-6.3 API Long-Context $2.56, got \(apiLongSummary.usd)")
        let fastSummary = try await gpt63Scanner.scanProvider(.codex, range: .day, force: true, now: now, accountFilter: .codexAccount("acct-63-fast"))
        precondition(fastSummary.requests == 1 && abs(fastSummary.usd - 1.64) < 0.0001, "Expected GPT-6.3 Fast Mode $1.64, got \(fastSummary.usd)")
        let hcSummary = try await gpt63Scanner.scanProvider(.codex, range: .day, force: true, now: now, accountFilter: .codexAccount("acct-63-hc"))
        precondition(hcSummary.requests == 1 && abs(hcSummary.usd - 0.82) < 0.0001, "Expected GPT-6.3 Healthcare $0.82, got \(hcSummary.usd)")
        let totalWindow = try await gpt63Scanner.scanWindow(.codex, start: now.addingTimeInterval(-3600), end: now, force: true)
        precondition(totalWindow.requests == 4 && abs(totalWindow.usd - 5.84) < 0.0001, "Expected combined window $5.84, got \(totalWindow.usd)")

        // Verify Claude 5.6 (Opus 5.6, Sonnet 5.6, 1M flat, Fast Mode 2x, US geo 1.1x) & Haiku 5.5 (<=100K vs >100K 5x)
        let claude56Root = FileManager.default.temporaryDirectory.appendingPathComponent("claude56-cost-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: claude56Root) }
        let claude56Dir = claude56Root.appendingPathComponent(".claude/projects/claude56", isDirectory: true)
        try fm.createDirectory(at: claude56Dir, withIntermediateDirectories: true)
        let claude56JSONL = """
        {"type":"assistant","uuid":"c1","timestamp":"\(tsClaudeEnd)","message":{"id":"m_opus56_std","model":"claude-opus-5-6","usage":{"input_tokens":10000,"cache_read_input_tokens":100000,"cache_creation_input_tokens":30000,"cache_creation":{"ephemeral_5m_input_tokens":20000,"ephemeral_1h_input_tokens":10000},"output_tokens":5000,"speed":"standard","inference_geo":"global"}}}
        {"type":"assistant","uuid":"c2","timestamp":"\(tsClaudeEnd)","message":{"id":"m_opus56_1m","model":"claude-opus-5-6[1m]","usage":{"input_tokens":50000,"cache_read_input_tokens":300000,"cache_creation_input_tokens":0,"output_tokens":5000,"speed":"standard","inference_geo":"global"}}}
        {"type":"assistant","uuid":"c3","timestamp":"\(tsClaudeEnd)","message":{"id":"m_opus56_fast","model":"claude-opus-5-6","usage":{"input_tokens":10000,"cache_read_input_tokens":100000,"cache_creation_input_tokens":0,"output_tokens":5000,"speed":"fast","inference_geo":"global"}}}
        {"type":"assistant","uuid":"c4","timestamp":"\(tsClaudeEnd)","message":{"id":"m_opus56_us","model":"claude-opus-5-6","usage":{"input_tokens":10000,"cache_read_input_tokens":100000,"cache_creation_input_tokens":0,"output_tokens":2000,"speed":"standard","inference_geo":"us"}}}
        {"type":"assistant","uuid":"c5","timestamp":"\(tsClaudeEnd)","message":{"id":"m_sonnet56","model":"claude-sonnet-5-6","usage":{"input_tokens":10000,"cache_read_input_tokens":100000,"cache_creation_input_tokens":30000,"cache_creation":{"ephemeral_5m_input_tokens":20000,"ephemeral_1h_input_tokens":10000},"output_tokens":5000}}}
        {"type":"assistant","uuid":"c6","timestamp":"\(tsClaudeEnd)","message":{"id":"m_haiku55_short","model":"claude-haiku-5-5","usage":{"input_tokens":20000,"cache_read_input_tokens":80000,"cache_creation_input_tokens":0,"output_tokens":4000}}}
        {"type":"assistant","uuid":"c7","timestamp":"\(tsClaudeEnd)","message":{"id":"m_haiku55_long","model":"claude-haiku-5-5","usage":{"input_tokens":20000,"cache_read_input_tokens":90000,"cache_creation_input_tokens":0,"output_tokens":4000}}}
        """
        try claude56JSONL.write(to: claude56Dir.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)
        let claude56Scanner = LocalUsageCostScanner(homeDirectory: claude56Root)
        let claude56Summary = try await claude56Scanner.scanProvider(.claude, range: .day, force: true, now: now)
        precondition(claude56Summary.requests == 7, "Expected 7 Claude 5.6/5.5 requests, got \(claude56Summary.requests)")
        precondition(claude56Summary.unpricedTokens == 0, "Expected 0 unpriced tokens, got \(claude56Summary.unpricedTokens)")
        // 0.34 + 0.36 + 0.32 + 0.11 + 0.17 + 0.0048 + 0.0245 = 1.3293
        precondition(abs(claude56Summary.usd - 1.3293) < 0.0001, "Expected Claude 5.6/5.5 total $1.3293, got \(claude56Summary.usd)")
        let claude56Window = try await claude56Scanner.scanWindow(.claude, start: now.addingTimeInterval(-3600), end: now, force: true)
        precondition(claude56Window.requests == 7 && abs(claude56Window.usd - 1.3293) < 0.0001, "Expected Claude 5.6 window $1.3293, got \(claude56Window.usd)")
    }

    private static func runMultiAccountSelfTest() throws {
        // 1. AccountProfile shared-prefix disambiguation + custom alias + widget tag
        let pA = AccountProfile(id: "acc-a", email: "user_demo2023@example.com")
        let pB = AccountProfile(id: "acc-b", email: "user_demo_official@example.com")
        let peers = [pA, pB]
        let labelA = pA.shortLabel(among: peers)
        let labelB = pB.shortLabel(among: peers)
        precondition(labelA != labelB)
        precondition(labelA == "·2023" && labelB == "·official")
        precondition(pA.widgetTag(among: peers) == "2023")
        precondition(pB.widgetTag(among: peers) != pA.widgetTag(among: peers))
        var pAliased = pA
        pAliased.customAlias = "主号"
        precondition(pAliased.shortLabel(among: peers) == "主号")
        precondition(pAliased.widgetTag(among: peers) == "主号")

        // 2. DesktopWidgetSlotSelection.accountSlot storage & Codable round-trip
        let acctSlot = DesktopWidgetSlotSelection.accountSlot(
            providerRaw: "codex",
            accountID: "876b03f5-c02e-4567-89ab-cdef01234567",
            metric: .weekly
        )
        precondition(acctSlot.storageString == "acct:codex:weekly:876b03f5-c02e-4567-89ab-cdef01234567")
        precondition(DesktopWidgetSlotSelection(storageString: acctSlot.storageString) == acctSlot)
        let agySlot = DesktopWidgetSlotSelection.accountSlot(
            providerRaw: "agy",
            accountID: "alpha@example.com",
            metric: .fiveHours
        )
        let encodedSlots = try JSONEncoder().encode([acctSlot, agySlot])
        let decodedSlots = try JSONDecoder().decode([DesktopWidgetSlotSelection].self, from: encodedSlots)
        precondition(decodedSlots == [acctSlot, agySlot])

        // 3. AccountSwitchEvent surface ownership (AGY Desktop + CLI simultaneous + CLI switch)
        let switchEvents = [
            AccountSwitchEvent(surface: "desktop", accountID: "alpha@example.com", timestamp: 100),
            AccountSwitchEvent(surface: "cli", accountID: "alpha@example.com", timestamp: 200),
            AccountSwitchEvent(surface: "cli", accountID: "beta@example.com", timestamp: 500),
        ]
        let ownAlpha = AccountSwitchEvent.ownership(for: "alpha@example.com", from: switchEvents)
        let ownBeta = AccountSwitchEvent.ownership(for: "beta@example.com", from: switchEvents)
        precondition(ownAlpha.matches(surface: "desktop", timestamp: 50))
        precondition(ownAlpha.matches(surface: "desktop", timestamp: 999))
        precondition(ownAlpha.matches(surface: "cli", timestamp: 300))
        precondition(!ownAlpha.matches(surface: "cli", timestamp: 600))
        precondition(!ownBeta.matches(surface: "desktop", timestamp: 600))
        precondition(!ownBeta.matches(surface: "cli", timestamp: 300))
        precondition(ownBeta.matches(surface: "cli", timestamp: 600))

        // 4. Antigravity GetUserStatus decoding + cli.log auth timeline parsing
        let userStatusJSON = Data(#"{"userStatus":{"email":"User.Alpha@Example.com","name":"Alpha User","planStatus":{"planInfo":{"planName":"Pro"}}}}"#.utf8)
        let agyIdentity = AntigravityQuotaClient.decodeUserStatus(userStatusJSON, surface: "desktop")
        precondition(agyIdentity?.id == "user.alpha@example.com")
        precondition(agyIdentity?.email == "User.Alpha@Example.com")
        precondition(agyIdentity?.displayName == "Alpha User")
        precondition(agyIdentity?.planType == "Pro")
        precondition(agyIdentity?.surface == "desktop")

        var refCal = Calendar(identifier: .gregorian)
        refCal.timeZone = TimeZone.current
        let refDate = refCal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 10, minute: 0))!
        let cliLogSample = """
        I1205 10:00:00.123456 100 auth.go:42] applyAuthResult: email=alpha@example.com, authMethod=oauth
        I1205 10:00:10.000000 100 auth.go:42] applyAuthResult: email=alpha@example.com, authMethod=oauth
        ERROR: logging before google.Init: I1209 14:30:00.654321 101 oauth.go:88] OAuth: authenticated successfully as Beta@Example.com
        """
        let cliTimeline = AntigravityQuotaClient.parseCLIAuthLogLines(cliLogSample, referenceDate: refDate)
        precondition(cliTimeline.count == 2)
        precondition(cliTimeline[0].accountID == "alpha@example.com" && cliTimeline[0].surface == "cli")
        precondition(cliTimeline[1].accountID == "beta@example.com" && cliTimeline[1].timestamp > cliTimeline[0].timestamp)

        // 4b. Antigravity Desktop app_storage.json account detection (works on v2.41+ without --csrf_token)
        let agyHome = FileManager.default.temporaryDirectory.appendingPathComponent("agy-desktop-acct-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: agyHome) }
        let agyAppSupport = agyHome.appendingPathComponent("Library/Application Support/Antigravity", isDirectory: true)
        try FileManager.default.createDirectory(at: agyAppSupport, withIntermediateDirectories: true)
        precondition(AntigravityQuotaClient.readDesktopAccount(home: agyHome) == nil)
        let agyStorageURL = agyAppSupport.appendingPathComponent("app_storage.json")
        try #"{"agy.onboarding.lastLoginUsername":"User.One@Example.com"}"#.write(to: agyStorageURL, atomically: true, encoding: .utf8)
        let deskAcct1 = AntigravityQuotaClient.readDesktopAccount(home: agyHome)
        precondition(deskAcct1?.id == "user.one@example.com" && deskAcct1?.email == "User.One@Example.com" && deskAcct1?.surface == "desktop")
        try #"{"agy.onboarding.lastLoginUsername":"user.two@example.com"}"#.write(to: agyStorageURL, atomically: true, encoding: .utf8)
        let deskAcct2 = AntigravityQuotaClient.readDesktopAccount(home: agyHome)
        precondition(deskAcct2?.id == "user.two@example.com" && deskAcct2?.surface == "desktop")
        try #"{"agy.onboarding.lastLoginUsername":"not-an-email"}"#.write(to: agyStorageURL, atomically: true, encoding: .utf8)
        precondition(AntigravityQuotaClient.readDesktopAccount(home: agyHome) == nil)

        // 4c. Claude Desktop vs Claude Code account priority & mismatch isolation
        let claudeHome = FileManager.default.temporaryDirectory.appendingPathComponent("claude-acct-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: claudeHome) }
        let claudeDesktopDir = claudeHome.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDesktopDir, withIntermediateDirectories: true)
        let acctA = "11111111-1111-1111-1111-111111111111"
        let orgA = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        let acctB = "22222222-2222-2222-2222-222222222222"
        let orgB = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        let orgC = "cccccccc-cccc-cccc-cccc-cccccccccccc"
        let claudeCodeJSON = """
        {"oauthAccount":{"accountUuid":"\(acctA)","organizationUuid":"\(orgA)","emailAddress":"alice@example.com","displayName":"Alice","planDisplayName":"Max"}}
        """
        try claudeCodeJSON.write(to: claudeHome.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        // Without Desktop config.json, falls back to ~/.claude.json
        let claudeCodeOnly = ClaudeDesktopUsageClient.currentAccountIdentity(home: claudeHome)
        precondition(claudeCodeOnly?.id == acctA && claudeCodeOnly?.email == "alice@example.com" && claudeCodeOnly?.planType == "Max")
        // When Desktop config.json matches ~/.claude.json, enriches Desktop identity with email/name/plan
        try #"{"lastKnownAccountUuid":"\#(acctA)","lastActiveOrgUuid":"\#(orgA)"}"#
            .write(to: claudeDesktopDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        let claudeMatched = ClaudeDesktopUsageClient.currentAccountIdentity(home: claudeHome)
        precondition(claudeMatched?.id == acctA && claudeMatched?.email == "alice@example.com" && claudeMatched?.displayName == "Alice")
        precondition(ClaudeDesktopUsageClient.resolveDesktopOrganizationUUID(home: claudeHome) == orgA)
        // When user switches Claude Desktop to Account B while ~/.claude.json is still Account A:
        // MUST detect Account B and NEVER leak Account A's email/id!
        try #"{"lastKnownAccountUuid":"\#(acctB)","lastActiveOrgUuid":"\#(orgB)"}"#
            .write(to: claudeDesktopDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        let claudeSwitched = ClaudeDesktopUsageClient.currentAccountIdentity(home: claudeHome)
        precondition(claudeSwitched?.id == acctB && claudeSwitched?.email == nil)
        precondition(ClaudeDesktopUsageClient.resolveDesktopOrganizationUUID(home: claudeHome) == orgB)
        let claudeByOrgB = ClaudeDesktopUsageClient.accountIdentity(forOrganization: orgB, home: claudeHome)
        precondition(claudeByOrgB.id == acctB && claudeByOrgB.email == nil)
        let claudeByOrgA = ClaudeDesktopUsageClient.accountIdentity(forOrganization: orgA, home: claudeHome)
        precondition(claudeByOrgA.id == acctA && claudeByOrgA.email == "alice@example.com")
        let claudeByOrgUnknown = ClaudeDesktopUsageClient.accountIdentity(forOrganization: orgC, home: claudeHome)
        precondition(claudeByOrgUnknown.id == orgC && claudeByOrgUnknown.email == nil)

        // 5. Codex auth.json dual-JWT (access_token + id_token) decode + creator_account_id local session isolation
        let codexRoot = FileManager.default.temporaryDirectory.appendingPathComponent("codex-multi-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: codexRoot) }
        let fm = FileManager.default
        let now = Date()
        let cal = Calendar.autoupdatingCurrent
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let daySubpath = String(format: "%04d/%02d/%02d", comps.year ?? 2026, comps.month ?? 12, comps.day ?? 20)
        let sessionsDir = codexRoot.appendingPathComponent("sessions/\(daySubpath)", isDirectory: true)
        try fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

        func makeFakeJWT(_ claims: [String: Any]) throws -> String {
            func b64url(_ obj: [String: Any]) throws -> String {
                try JSONSerialization.data(withJSONObject: obj)
                    .base64EncodedString()
                    .replacingOccurrences(of: "+", with: "-")
                    .replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "=", with: "")
            }
            return try "\(b64url(["alg": "none"])).\(b64url(claims)).sig"
        }

        let idToken = try makeFakeJWT([
            "email": "alpha.codex@example.com",
            "name": "Alpha Codex",
            "https://api.openai.com/auth": [
                "chatgpt_plan_type": "plus",
                "chatgpt_account_id": "acc-alpha",
            ],
        ])
        let accessToken = try makeFakeJWT([
            "https://api.openai.com/auth": [
                "chatgpt_plan_type": "pro",
                "chatgpt_account_id": "acc-alpha",
            ],
        ])
        let authPayload: [String: Any] = [
            "tokens": [
                "account_id": "acc-alpha",
                "id_token": idToken,
                "access_token": accessToken,
            ],
        ]
        let authData = try JSONSerialization.data(withJSONObject: authPayload)
        try authData.write(to: codexRoot.appendingPathComponent("auth.json"))

        let decodedAuth = CodexQuotaClient.currentAccountIdentity(codexHome: codexRoot)
        precondition(decodedAuth?.id == "acc-alpha")
        precondition(decodedAuth?.email == "alpha.codex@example.com")
        precondition(decodedAuth?.displayName == "Alpha Codex")
        // Fresher access_token plan overrides stale id_token plan
        precondition(decodedAuth?.planType == "pro")

        // Also verify access_token-only auth.json (when id_token is omitted) still resolves account_id & plan
        let accessOnlyAuthData = try JSONSerialization.data(withJSONObject: ["tokens": ["access_token": accessToken]])
        try accessOnlyAuthData.write(to: codexRoot.appendingPathComponent("auth.json"))
        let decodedAccessOnly = CodexQuotaClient.currentAccountIdentity(codexHome: codexRoot)
        precondition(decodedAccessOnly?.id == "acc-alpha" && decodedAccessOnly?.planType == "pro")
        // Restore full auth.json for session isolation checks
        try authData.write(to: codexRoot.appendingPathComponent("auth.json"))

        let tsAlpha = QuotaFormatters.formatISO8601(now.addingTimeInterval(-300))
        let tsBeta = QuotaFormatters.formatISO8601(now.addingTimeInterval(-30))
        let tsUnattributed = QuotaFormatters.formatISO8601(now.addingTimeInterval(-5))
        let alphaSession = """
        {"timestamp":"\(tsAlpha)","type":"session_meta","payload":{"id":"s-alpha","creator_account_id":"acc-alpha"}}
        {"timestamp":"\(tsAlpha)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":20,"window_minutes":300,"resets_at":1800018000},"secondary":{"used_percent":10,"window_minutes":10080,"resets_at":1800604800},"plan_type":"plus"}}}
        """
        let betaSession = """
        {"timestamp":"\(tsBeta)","type":"session_meta","payload":{"id":"s-beta","creator_account_id":"acc-beta"}}
        {"timestamp":"\(tsBeta)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":85,"window_minutes":300,"resets_at":1800018000},"secondary":{"used_percent":70,"window_minutes":10080,"resets_at":1800604800},"plan_type":"pro"}}}
        """
        let unattributedSession = """
        {"timestamp":"\(tsUnattributed)","type":"session_meta","payload":{"id":"s-exec","originator":"codex_exec"}}
        {"timestamp":"\(tsUnattributed)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":5,"window_minutes":300,"resets_at":1800018000},"secondary":{"used_percent":2,"window_minutes":10080,"resets_at":1800604800},"plan_type":"plus"}}}
        """
        try alphaSession.write(to: sessionsDir.appendingPathComponent("rollout-alpha.jsonl"), atomically: true, encoding: .utf8)
        try betaSession.write(to: sessionsDir.appendingPathComponent("rollout-beta.jsonl"), atomically: true, encoding: .utf8)
        try unattributedSession.write(to: sessionsDir.appendingPathComponent("rollout-exec.jsonl"), atomically: true, encoding: .utf8)

        // Querying acc-beta MUST return ONLY acc-beta's quota (must NOT inherit newer unattributed codex_exec session!)
        let snapForBeta = CodexQuotaClient.readLocalSessionSnapshot(codexHome: codexRoot, expectedAccountID: "acc-beta")
        precondition(snapForBeta?.accountIdentifier == "acc-beta")
        precondition(snapForBeta?.fiveHourRemainingPercent == 15 && snapForBeta?.weeklyRemainingPercent == 30)
        precondition(snapForBeta?.planType == "pro")

        // Remove unattributed session to verify exact acc-alpha vs acc-beta isolation
        try fm.removeItem(at: sessionsDir.appendingPathComponent("rollout-exec.jsonl"))

        // Even though betaSession is newer, querying default (auth = acc-alpha) must return ONLY acc-alpha's quota!
        let snapForActive = CodexQuotaClient.readLocalSessionSnapshot(codexHome: codexRoot)
        precondition(snapForActive?.accountIdentifier == "acc-alpha")
        precondition(snapForActive?.fiveHourRemainingPercent == 80 && snapForActive?.weeklyRemainingPercent == 90)
        precondition(snapForActive?.accountEmail == "alpha.codex@example.com")

        let allLocalSnaps = CodexQuotaClient.readLatestLocalSnapshotsByAccount(codexHome: codexRoot)
        precondition(allLocalSnaps.count == 2)
        precondition(allLocalSnaps["acc-alpha"]?.weeklyRemainingPercent == 90)
        precondition(allLocalSnaps["acc-beta"]?.weeklyRemainingPercent == 30)

        // Verify 30 KB real-world Codex Desktop session_meta lines (large base_instructions) still extract creator_account_id
        let padding = String(repeating: "x", count: 28_000)
        let largeSessionFile = sessionsDir.appendingPathComponent("rollout-large.jsonl")
        let largeLine = #"{"timestamp":"\#(tsBeta)","type":"session_meta","payload":{"id":"s-large","creator_account_id":"acc-large-30k","base_instructions":"\#(padding)"}}"#
        try (largeLine + "\n").write(to: largeSessionFile, atomically: true, encoding: .utf8)
        precondition(CodexQuotaClient.readSessionCreatorAccountID(from: largeSessionFile) == "acc-large-30k")
    }

    private static func runMultiAccountCostSelfTest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("multi-cost-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let now = Date()

        // 1. Codex SQLite (acc-alpha + acc-beta) + newer JSONL overlay for acc-alpha
        let sqliteDir = root.appendingPathComponent(".codex-usage", isDirectory: true)
        try fm.createDirectory(at: sqliteDir, withIntermediateDirectories: true)
        let dbPath = sqliteDir.appendingPathComponent("usage-index.sqlite").path
        var db: OpaquePointer?
        precondition(sqlite3_open(dbPath, &db) == SQLITE_OK && db != nil)
        let tSQLiteAlphaMs = Int64((now.addingTimeInterval(-3600).timeIntervalSince1970 * 1000).rounded())
        let tSQLiteBetaMs = Int64((now.addingTimeInterval(-1800).timeIntervalSince1970 * 1000).rounded())
        let createSQL = """
        CREATE TABLE events (
            id INTEGER PRIMARY KEY,
            account_id TEXT NOT NULL DEFAULT '',
            timestamp_ms INTEGER NOT NULL,
            model TEXT NOT NULL,
            total INTEGER NOT NULL,
            input INTEGER NOT NULL,
            cached INTEGER NOT NULL,
            cache_write INTEGER NOT NULL DEFAULT 0,
            output INTEGER NOT NULL,
            reasoning INTEGER NOT NULL,
            cost_available INTEGER NOT NULL DEFAULT 1,
            cost_priced_tokens INTEGER NOT NULL DEFAULT 0,
            cost_unpriced_tokens INTEGER NOT NULL DEFAULT 0,
            cost_total REAL NOT NULL DEFAULT 0
        );
        INSERT INTO events (account_id, timestamp_ms, model, total, input, cached, cache_write, output, reasoning, cost_available, cost_priced_tokens, cost_unpriced_tokens, cost_total)
        VALUES ('acc-alpha', \(tSQLiteAlphaMs), 'gpt-5.4', 110000, 100000, 0, 0, 10000, 0, 1, 110000, 0, 1.25);
        INSERT INTO events (account_id, timestamp_ms, model, total, input, cached, cache_write, output, reasoning, cost_available, cost_priced_tokens, cost_unpriced_tokens, cost_total)
        VALUES ('acc-beta', \(tSQLiteBetaMs), 'gpt-5.4', 220000, 200000, 0, 0, 20000, 0, 1, 220000, 0, 3.50);
        """
        precondition(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        // Newer JSONL event for acc-alpha AFTER global SQLite high-water mark (tSQLiteBetaMs)
        let cal = Calendar.autoupdatingCurrent
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let daySubpath = String(format: "%04d/%02d/%02d", comps.year ?? 2026, comps.month ?? 12, comps.day ?? 20)
        let codexDir = root.appendingPathComponent(".codex/sessions/\(daySubpath)", isDirectory: true)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let tsOverlay = QuotaFormatters.formatISO8601(now.addingTimeInterval(-120))
        let codexOverlayJSONL = """
        {"timestamp":"\(tsOverlay)","type":"session_meta","payload":{"id":"s-overlay","creator_account_id":"acc-alpha"}}
        {"timestamp":"\(tsOverlay)","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}
        {"timestamp":"\(tsOverlay)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000},"last_token_usage":{"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":10000}}}}
        """
        try codexOverlayJSONL.write(to: codexDir.appendingPathComponent("overlay.jsonl"), atomically: true, encoding: .utf8)

        let discoveredCodex = LocalUsageCostScanner.discoverCodexAccountIDs(home: root)
        precondition(Set(discoveredCodex) == Set(["acc-alpha", "acc-beta"]))

        let scanner = LocalUsageCostScanner(homeDirectory: root)
        let alphaRes = try await scanner.scanProvider(.codex, range: .day, force: true, now: now, accountFilter: .codexAccount("acc-alpha"))
        let betaRes = try await scanner.scanProvider(.codex, range: .day, force: true, now: now, accountFilter: .codexAccount("acc-beta"))
        let allRes = try await scanner.scanProvider(.codex, range: .day, force: true, now: now, accountFilter: .all)
        // acc-alpha = 1.25 (SQLite) + 0.205 (JSONL overlay) = 1.455
        precondition(alphaRes.requests == 2 && abs(alphaRes.usd - 1.455) < 0.001)
        // acc-beta = 3.50 (SQLite only)
        precondition(betaRes.requests == 1 && abs(betaRes.usd - 3.50) < 0.001)
        // all = 1.455 + 3.50 = 4.955
        precondition(allRes.requests == 3 && abs(allRes.usd - 4.955) < 0.001)
        // Also verify cycle scanWindow per-account isolation on SQLite + overlay
        let alphaWin = try await scanner.scanWindow(.codex, start: now.addingTimeInterval(-7200), end: now, force: true, accountFilter: .codexAccount("acc-alpha"))
        let betaWin = try await scanner.scanWindow(.codex, start: now.addingTimeInterval(-7200), end: now, force: true, accountFilter: .codexAccount("acc-beta"))
        precondition(alphaWin.requests == 2 && abs(alphaWin.usd - 1.455) < 0.001)
        precondition(betaWin.requests == 1 && abs(betaWin.usd - 3.50) < 0.001)

        // 2. AGY Desktop vs CLI surface ownership + CLI switch timestamp split
        let switchTime = now.addingTimeInterval(-600)
        let tsBefore = QuotaFormatters.formatISO8601(now.addingTimeInterval(-1200))
        let tsAfter = QuotaFormatters.formatISO8601(now.addingTimeInterval(-120))

        let deskDir = root.appendingPathComponent(".gemini/antigravity/brain/desk-1/.system_generated/logs", isDirectory: true)
        let cliBeforeDir = root.appendingPathComponent(".gemini/antigravity-cli/brain/cli-1/.system_generated/logs", isDirectory: true)
        let cliAfterDir = root.appendingPathComponent(".gemini/antigravity-cli/brain/cli-2/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: deskDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cliBeforeDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cliAfterDir, withIntermediateDirectories: true)

        let deskLine = #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\#(tsAfter)","model":"gemini-4-neon-xhigh","input_tokens":100000,"cache_read_tokens":0,"output_tokens":10000}"#
        let cliBeforeLine = #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\#(tsBefore)","model":"gemini-4-neon-xhigh","input_tokens":50000,"cache_read_tokens":0,"output_tokens":5000}"#
        let cliAfterLine = #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\#(tsAfter)","model":"gemini-4-neon-xhigh","input_tokens":200000,"cache_read_tokens":0,"output_tokens":20000}"#
        try deskLine.write(to: deskDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        try cliBeforeLine.write(to: cliBeforeDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        try cliAfterLine.write(to: cliAfterDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let agyEvents = [
            AccountSwitchEvent(surface: "desktop", accountID: "alpha@example.com", timestamp: now.addingTimeInterval(-3600).timeIntervalSince1970),
            AccountSwitchEvent(surface: "cli", accountID: "alpha@example.com", timestamp: now.addingTimeInterval(-3600).timeIntervalSince1970),
            AccountSwitchEvent(surface: "cli", accountID: "beta@example.com", timestamp: switchTime.timeIntervalSince1970),
        ]
        let agyAlpha = try await scanner.scanProvider(
            .antigravity, range: .day, force: true, now: now,
            accountFilter: .surfaceOwnership(AccountSwitchEvent.ownership(for: "alpha@example.com", from: agyEvents))
        )
        let agyBeta = try await scanner.scanProvider(
            .antigravity, range: .day, force: true, now: now,
            accountFilter: .surfaceOwnership(AccountSwitchEvent.ownership(for: "beta@example.com", from: agyEvents))
        )
        let agyAll = try await scanner.scanProvider(.antigravity, range: .day, force: true, now: now, accountFilter: .all)
        // alpha owns desk-1 + cli-1 (2 requests), beta owns cli-2 (1 request)
        precondition(agyAlpha.requests == 2 && agyBeta.requests == 1 && agyAll.requests == 3)
        precondition(abs((agyAlpha.usd + agyBeta.usd) - agyAll.usd) < 0.0001)
    }

    private static func runQuotaResetInferenceSelfTest() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. Offline cached reading whose resetsAt has passed + 0 post-reset spend -> inferred ~100% + cadence next reset
        let passedReset = now.addingTimeInterval(-3600 * 20)
        let oldObs = QuotaWindowObservation(
            period: .weekly,
            remainingPercent: 12,
            observedAt: now.addingTimeInterval(-4 * 86_400),
            resetsAt: passedReset
        )
        let projPassed = QuotaResetInference.project(
            observation: oldObs,
            memory: nil,
            period: .weekly,
            isAccountLiveActive: false,
            lastLocalActivityAt: now.addingTimeInterval(-4 * 86_400),
            now: now
        )
        precondition(projPassed.status == .inferredResetPassed)
        precondition(projPassed.isEstimated && projPassed.effectiveRemainingPercent == 100)
        precondition(projPassed.inferredResetAt == passedReset)
        precondition(projPassed.estimatedNextResetAt == passedReset.addingTimeInterval(7 * 86_400))

        // 2. Offline cached reading whose resetsAt passed BUT local spend occurred after reset -> spend-adjusted estimate
        let projSpent = QuotaResetInference.project(
            observation: oldObs,
            memory: nil,
            period: .weekly,
            isAccountLiveActive: false,
            lastLocalActivityAt: now.addingTimeInterval(-3600),
            postResetSpendUSD: 30,
            historicalImpliedMaxUSD: 150,
            now: now
        )
        precondition(projSpent.status == .inferredResetWithLocalSpend)
        precondition(abs((projSpent.effectiveRemainingPercent ?? 0) - 80.0) < 0.01)

        // 3. Cached reading without resetsAt older than 7 days -> inferredResetElapsed ~100%
        let noResetObs = QuotaWindowObservation(
            period: .weekly,
            remainingPercent: 40,
            observedAt: now.addingTimeInterval(-9 * 86_400),
            resetsAt: nil
        )
        let projElapsed = QuotaResetInference.project(
            observation: noResetObs,
            memory: nil,
            period: .weekly,
            isAccountLiveActive: false,
            now: now
        )
        precondition(projElapsed.status == .inferredResetElapsed && projElapsed.effectiveRemainingPercent == 100)

        // 4. History-only (no real logged-in snapshot at all): MUST NEVER speculate ~100%!
        let projHistOld = QuotaResetInference.project(
            observation: nil,
            memory: nil,
            period: .weekly,
            isAccountLiveActive: false,
            lastLocalActivityAt: now.addingTimeInterval(-11 * 86_400),
            now: now
        )
        precondition(projHistOld.status == .unknownPending && projHistOld.effectiveRemainingPercent == nil)

        let projHistRecent = QuotaResetInference.project(
            observation: nil,
            memory: nil,
            period: .weekly,
            isAccountLiveActive: false,
            lastLocalActivityAt: now.addingTimeInterval(-2 * 86_400),
            now: now
        )
        precondition(projHistRecent.status == .unknownPending && projHistRecent.effectiveRemainingPercent == nil)
        precondition(projHistRecent.estimatedNextResetAt == now.addingTimeInterval(5 * 86_400))

        // 5. Unexpected Quota Surge ("额度突然暴增"): 18% -> 96% BEFORE scheduled resetsAt!
        let futureReset = now.addingTimeInterval(3 * 86_400)
        let prevObs = QuotaWindowObservation(
            period: .weekly,
            remainingPercent: 18,
            observedAt: now.addingTimeInterval(-3600),
            resetsAt: futureReset
        )
        let surgeObs = QuotaWindowObservation(
            period: .weekly,
            remainingPercent: 96,
            observedAt: now,
            resetsAt: futureReset
        )
        let (memAfterSurge, surgeEvent) = QuotaResetInference.recordObservation(
            previous: prevObs,
            current: surgeObs,
            memory: nil
        )
        precondition(surgeEvent?.kind == .quotaSurge)
        precondition(abs((surgeEvent?.deltaPercent ?? 0) - 78.0) < 0.01)
        precondition(memAfterSurge.lastSurgeCycleStartWeekly == now)
        let officialStart = futureReset.addingTimeInterval(-7 * 86_400)
        let effectiveStart = QuotaResetInference.effectiveCycleStart(
            officialStart: officialStart,
            period: .weekly,
            memory: memAfterSurge,
            now: now.addingTimeInterval(600)
        )
        precondition(effectiveStart == now)
        let liveWithSurge = QuotaResetInference.project(
            observation: surgeObs,
            memory: memAfterSurge,
            period: .weekly,
            isAccountLiveActive: true,
            now: now.addingTimeInterval(600)
        )
        precondition(!liveWithSurge.isEstimated && liveWithSurge.recentSurge?.kind == .quotaSurge)
        precondition(liveWithSurge.badgeText == "突增 +78%")

        // 6. Expected Scheduled Rollover (resetsAt shifts forward by 7d): NOT flagged as unexpected quotaSurge, records cadence!
        let prevScheduled = QuotaWindowObservation(
            period: .weekly,
            remainingPercent: 15,
            observedAt: now.addingTimeInterval(-7200),
            resetsAt: now.addingTimeInterval(-600)
        )
        let nextScheduled = QuotaWindowObservation(
            period: .weekly,
            remainingPercent: 100,
            observedAt: now,
            resetsAt: now.addingTimeInterval(-600 + 7 * 86_400)
        )
        let (memRolled, rolledEvent) = QuotaResetInference.recordObservation(
            previous: prevScheduled,
            current: nextScheduled,
            memory: nil
        )
        precondition(rolledEvent?.kind == .windowRolledOver)
        precondition(memRolled.observedWeeklyIntervals.count == 1)
        precondition(memRolled.latestSurge(for: .weekly, now: now) == nil)
    }

    private static func runAccountsProbe() async throws {
        func maskEmail(_ raw: String?) -> String {
            guard let raw, let at = raw.firstIndex(of: "@") else { return raw ?? "—" }
            let local = String(raw[..<at])
            let domain = String(raw[at...])
            let prefix = String(local.prefix(2))
            let suffix = local.count > 4 ? String(local.suffix(3)) : ""
            return "\(prefix)***\(suffix)\(domain)"
        }

        print("=== Codex ===")
        let codexActive = CodexQuotaClient.currentAccountIdentity()
        print("  active: id=\(codexActive?.id.prefix(8) ?? "—") email=\(maskEmail(codexActive?.email)) plan=\(codexActive?.planType ?? "—")")
        let codexActivity = LocalUsageCostScanner.discoverCodexAccountsWithLastActivity()
        let codexIDs = codexActivity.sorted { $0.value > $1.value }.map(\.key)
        let codexSnaps = CodexQuotaClient.readLatestLocalSnapshotsByAccount(targetAccountIDs: Set(codexIDs))
        let scanner = LocalUsageCostScanner()
        let now = Date()
        for aid in codexIDs {
            let summary = try await scanner.scanProvider(.codex, range: .all, force: true, accountFilter: .codexAccount(aid))
            let snap = codexSnaps[aid]
            let wkObs = snap?.weeklyRemainingPercent.map {
                QuotaWindowObservation(period: .weekly, remainingPercent: $0, observedAt: snap!.observedAt, resetsAt: snap!.weeklyResetsAt)
            }
            let wkProj = QuotaResetInference.project(
                observation: wkObs,
                memory: nil,
                period: .weekly,
                isAccountLiveActive: aid == codexActive?.id,
                lastLocalActivityAt: codexActivity[aid],
                now: now
            )
            let snapDesc = snap.map { "raw5h=\($0.fiveHourRemainingPercent.map { String(format: "%.0f%%", $0) } ?? "—") rawWk=\($0.weeklyRemainingPercent.map { String(format: "%.0f%%", $0) } ?? "—") plan=\($0.planType ?? "—")" } ?? "no-local-snap"
            let projDesc = "projWk=\(wkProj.effectiveRemainingPercent.map { String(format: "%@%.0f%%", wkProj.isEstimated ? "~" : "", $0) } ?? "—")[\(wkProj.status.rawValue)]"
            print("  account=\(aid.prefix(8))… req=\(summary.requests) allUSD=\(QuotaFormatters.usd(summary.usd)) \(snapDesc) | \(projDesc)")
        }

        print("=== Antigravity (AGY) ===")
        let agyClient = AntigravityQuotaClient()
        if let deskStorage = AntigravityQuotaClient.readDesktopAccount() {
            print("  desktop-app-storage: id=\(maskEmail(deskStorage.email ?? deskStorage.id)) observed=\(QuotaFormatters.formatISO8601(deskStorage.observedAt))")
        } else {
            print("  desktop-app-storage: unavailable")
        }
        if let desk = try? await agyClient.fetchRunningQuotaWithIdentity(desktop: true) {
            print("  desktop-rpc: id=\(maskEmail(desk.account?.email ?? desk.account?.id)) plan=\(desk.account?.planType ?? "—") groups=\(desk.groups.count)")
        } else {
            print("  desktop-rpc: not running / unavailable")
        }
        if let cli = try? await agyClient.fetchRunningQuotaWithIdentity(desktop: false) {
            print("  cli-rpc: id=\(maskEmail(cli.account?.email ?? cli.account?.id)) plan=\(cli.account?.planType ?? "—") groups=\(cli.groups.count)")
        } else {
            print("  cli-rpc: not running / unavailable")
        }
        if agyClient.isAvailable, let cmdRes = try? await agyClient.fetchWithIdentity() {
            let nativeWeekly = AntigravityQuotaGroup.nativeGroupsOnly(cmdRes.groups)
                .flatMap(\.activeBuckets)
                .first(where: { $0.window == "weekly" })?.remainingPercent
            let wkText = nativeWeekly.map { String(format: "%.1f%%", $0) } ?? "—"
            print("  cli-usage-live: id=\(maskEmail(cmdRes.account?.email ?? cmdRes.account?.id)) groups=\(cmdRes.groups.count) nativeWeekly=\(wkText)")
        } else {
            print("  cli-usage-live: unavailable")
        }
        let cliTimeline = AntigravityQuotaClient.readCLIAuthTimeline()
        print("  cli.log timeline count=\(cliTimeline.count)")
        for ev in cliTimeline.suffix(5) {
            let d = QuotaFormatters.formatISO8601(Date(timeIntervalSince1970: ev.timestamp))
            print("    [\(d)] \(ev.surface) -> \(maskEmail(ev.accountID))")
        }

        print("=== Claude ===")
        if let claudeID = ClaudeDesktopUsageClient.currentAccountIdentity() {
            print("  active: id=\(claudeID.id.prefix(8))… email=\(maskEmail(claudeID.email)) plan=\(claudeID.planType ?? "—")")
        } else {
            print("  active: none")
        }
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
