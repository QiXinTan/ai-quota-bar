import CodexQuotaCore
import Darwin
import Foundation

enum LifecycleSelfTests {
    static func run() async throws {
        testWakeAndStalledRefreshRecovery()
        testQuotaRetentionAndRetry()
        try testSingleInstanceAndRelease()
        try await testQuotaFetchCompletes()
        try await testSlowQuotaFetchCompletes()
        try await testTimeoutDoesNotWaitForReaderAndAllowsRetry()
        try await testCancellationStopsReader()
        try await testTimeoutReapsStubbornProcessGroup()
        try await testAntigravityCommands()
    }

    private static func testWakeAndStalledRefreshRecovery() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        precondition(!RefreshRecoveryPolicy.shouldRecover(
            lastRefreshAt: now, quotaStartedAt: now, costStartedAt: now, now: now
        ))
        precondition(RefreshRecoveryPolicy.shouldRecover(
            lastRefreshAt: now.addingTimeInterval(-600), quotaStartedAt: nil, costStartedAt: nil, now: now
        ))
        precondition(RefreshRecoveryPolicy.shouldRecover(
            lastRefreshAt: now, quotaStartedAt: now.addingTimeInterval(-45), costStartedAt: nil, now: now
        ))
        precondition(RefreshRecoveryPolicy.shouldRecover(
            lastRefreshAt: now, quotaStartedAt: nil, costStartedAt: now.addingTimeInterval(-45), now: now
        ))
        precondition(!RefreshRecoveryPolicy.shouldRecover(
            lastRefreshAt: now, quotaStartedAt: now.addingTimeInterval(-44), costStartedAt: nil, now: now
        ))
    }

    private static func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Tests/CodexQuotaCoreTests/Fixtures/\(name).sh")
    }

    private static func testQuotaRetentionAndRetry() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var state = QuotaRefreshState(now: now)
        precondition(state.shouldRefresh(now: now))
        precondition(state.displayValue(now: now) == "…")
        state.recordAttempt(now: now)
        var failedAt = now.addingTimeInterval(30)
        for delay: TimeInterval in [300, 600, 1200, 1800, 1800] {
            state.recordFailure(now: failedAt)
            precondition(!state.shouldRefresh(now: failedAt.addingTimeInterval(delay - 1)))
            precondition(state.shouldRefresh(now: failedAt.addingTimeInterval(delay)))
            failedAt = failedAt.addingTimeInterval(delay + 30)
        }
        precondition(state.displayValue(now: failedAt) == "—")

        state.recordSuccess(value: "0.4", now: failedAt)
        precondition(!state.shouldRefresh(now: failedAt.addingTimeInterval(299)))
        precondition(state.shouldRefresh(now: failedAt.addingTimeInterval(300)))
        state.recordAttempt(now: failedAt.addingTimeInterval(300))
        state.recordFailure(now: failedAt.addingTimeInterval(330))
        precondition(!state.shouldRefresh(now: failedAt.addingTimeInterval(629)))
        precondition(state.shouldRefresh(now: failedAt.addingTimeInterval(630)))
        precondition(state.displayValue(now: failedAt.addingTimeInterval(331)) == "0.4")
        // Further failures do not extend the age of the last successful reading.
        state.recordAttempt(now: failedAt.addingTimeInterval(630))
        state.recordFailure(now: failedAt.addingTimeInterval(660))
        precondition(state.displayValue(now: failedAt.addingTimeInterval(899)) == "0.4")
        precondition(state.displayValue(now: failedAt.addingTimeInterval(900)) == "—")
        state.recordSuccess(value: "0", now: failedAt.addingTimeInterval(1261))
        precondition(state.displayValue(now: failedAt.addingTimeInterval(2160)) == "0")
        precondition(state.displayValue(now: failedAt.addingTimeInterval(2161)) == "—")
    }

    private static func testSingleInstanceAndRelease() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("quota-lock-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("instance.lock")
        var first = try SingleInstanceLock(url: url)
        precondition(first != nil)
        let second = try SingleInstanceLock(url: url)
        precondition(second == nil)
        first = nil
        let afterRelease = try SingleInstanceLock(url: url)
        precondition(afterRelease != nil)
    }

    private static func testQuotaFetchCompletes() async throws {
        let client = try CodexQuotaClient(executableURL: fixture("quota-backend"), timeout: .seconds(2))
        let result = try await client.fetch()
        precondition(result.remainingPercent == 57)
    }

    private static func testSlowQuotaFetchCompletes() async throws {
        let client = try CodexQuotaClient(executableURL: fixture("slow-quota-backend"))
        let result = try await client.fetch()
        precondition(result.remainingPercent == 57)
    }

    private static func testTimeoutDoesNotWaitForReaderAndAllowsRetry() async throws {
        let client = try CodexQuotaClient(executableURL: fixture("hanging-backend"), timeout: .milliseconds(150))
        for _ in 0..<2 {
            let start = Date()
            do {
                _ = try await client.fetch()
                preconditionFailure("Unresponsive backend should fail")
            } catch {
                precondition(Date().timeIntervalSince(start) < 3)
            }
        }
    }

    private static func testCancellationStopsReader() async throws {
        let client = try CodexQuotaClient(executableURL: fixture("hanging-backend"))
        let task = Task { try await client.fetch() }
        try await Task.sleep(for: .milliseconds(150))
        let start = Date()
        task.cancel()
        _ = await task.result
        precondition(Date().timeIntervalSince(start) < 3)
    }

    private static func testTimeoutReapsStubbornProcessGroup() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("quota-process-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let backend = directory.appendingPathComponent("backend")
        try FileManager.default.copyItem(at: fixture("stubborn-backend"), to: backend)
        let client = try CodexQuotaClient(executableURL: backend, timeout: .seconds(2))
        let start = Date()
        do {
            _ = try await client.fetch()
            preconditionFailure("Unresponsive process group should time out")
        } catch QuotaError.timeout {
            precondition(Date().timeIntervalSince(start) < 5)
        }
        let pids = try String(contentsOf: backend.appendingPathExtension("pids"), encoding: .utf8)
            .split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
        precondition(pids.count == 2)
        for _ in 0..<20 {
            if pids.allSatisfy({ kill($0, 0) == -1 && errno == ESRCH }) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        preconditionFailure("Quota process or its child is still present after timeout")
    }

    private static func testAntigravityCommands() async throws {
        let client = AntigravityQuotaClient(executableURL: fixture("agy-quota"))
        let groups = try await client.fetch()
        precondition(groups.first?.buckets.first?.remainingPercent == 75)

        // Verify atomic per-invocation --log-file identity capture overrides stale cli.log on account switch!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agy-identity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let staleCliRoot = dir.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        try FileManager.default.createDirectory(at: staleCliRoot, withIntermediateDirectories: true)
        try "I1218 17:57:20.509562 1 server_oauth.go:382] applyAuthResult: email=stale-old@example.com, authMethod=consumer\n"
            .write(to: staleCliRoot.appendingPathComponent("cli.log"), atomically: true, encoding: .utf8)

        let modernCLI = dir.appendingPathComponent("agy-modern.sh")
        let modernScript = """
        #!/bin/sh
        log_file=""
        prev=""
        for arg in "$@"; do
            if [ "$prev" = "--log-file" ]; then log_file="$arg"; break; fi
            prev="$arg"
        done
        [ -n "$log_file" ] || exit 1
        [ "$log_file" != "/dev/null" ] || exit 2
        printf 'I1220 13:28:17.803549 1 server_oauth.go:385] applyAuthResult: email=Fresh.Switched@Example.com, authMethod=consumer, quotaProject=\\n' >> "$log_file"
        printf 'I1220 13:28:17.803571 1 server_oauth.go:403] OAuth: authenticated successfully as Fresh.Switched@Example.com\\n' >> "$log_file"
        printf '%s\\n' '{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"name":"Weekly","window":"weekly","remaining_fraction":0.33,"reset_time":"2026-12-20T07:54:29Z"}]}]}}}'
        """
        try modernScript.write(to: modernCLI, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: modernCLI.path)
        let modernClient = AntigravityQuotaClient(executableURL: modernCLI, homeDirectory: dir)
        let modernResult = try await modernClient.fetchWithIdentity()
        precondition(modernResult.groups.first?.buckets.first?.remainingPercent == 33)
        precondition(modernResult.account?.id == "fresh.switched@example.com")
        precondition(modernResult.account?.surface == "cli")

        // Verify fallback to legacy `--print /usage` ALSO captures per-invocation auth log identity!
        let legacyCLI = dir.appendingPathComponent("agy-legacy.sh")
        let legacyScript = """
        #!/bin/sh
        log_file=""
        prev=""
        for arg in "$@"; do
            if [ "$prev" = "--log-file" ]; then log_file="$arg"; break; fi
            prev="$arg"
        done
        case " $* " in
            *' --print /usage '*)
                if [ -n "$log_file" ] && [ "$log_file" != "/dev/null" ]; then
                    printf 'I1220 13:30:00.100000 1 server_oauth.go:385] applyAuthResult: email=legacy-fresh@example.com, authMethod=consumer\\n' >> "$log_file"
                fi
                printf '%s\\n' '{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"name":"Weekly","window":"weekly","remaining_fraction":0.62,"reset_time":"2026-12-20T00:00:00Z"}]}]}}}'
                exit 0
                ;;
            *) exit 2 ;;
        esac
        """
        try legacyScript.write(to: legacyCLI, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacyCLI.path)
        let legacyClient = AntigravityQuotaClient(executableURL: legacyCLI, homeDirectory: dir)
        let legacyResult = try await legacyClient.fetchWithIdentity()
        precondition(legacyResult.groups.first?.buckets.first?.remainingPercent == 62)
        precondition(legacyResult.account?.id == "legacy-fresh@example.com")

        // Verify graceful fallback to cli.log when an older CLI/fixture writes no auth lines to --log-file
        let silentClient = AntigravityQuotaClient(executableURL: fixture("agy-quota"), homeDirectory: dir)
        let silentResult = try await silentClient.fetchWithIdentity()
        precondition(silentResult.groups.first?.buckets.first?.remainingPercent == 75)
        precondition(silentResult.account?.id == "stale-old@example.com")
    }
}
