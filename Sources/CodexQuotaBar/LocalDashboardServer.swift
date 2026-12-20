import AppKit
import CodexQuotaCore
import Foundation
import Network

/// Zero-dependency, strictly loopback (`127.0.0.1`) on-demand HTTP server that powers
/// the multi-AI detailed usage web dashboard (Codex + Claude + Antigravity + External Harnesses).
/// Never runs until the user opens the web dashboard; stops cleanly on app termination.
@MainActor
final class LocalDashboardServer {
    private static let preferredPort: UInt16 = 3789
    nonisolated private static let maxBodyBytes = 262_144

    private weak var store: QuotaStore?
    private let costScanner: LocalUsageCostScanner
    private let legacyUsageClient: CodexUsageClient
    private let queue = DispatchQueue(label: "ai.quota.bar.dashboard.http", qos: .userInitiated)

    private var listener: NWListener?
    private var activePort: UInt16?

    init(
        store: QuotaStore,
        costScanner: LocalUsageCostScanner,
        legacyUsageClient: CodexUsageClient
    ) {
        self.store = store
        self.costScanner = costScanner
        self.legacyUsageClient = legacyUsageClient
    }

    func ensureStarted(initialTab: String? = nil) async throws -> URL {
        if let port = activePort, listener != nil {
            return makeDashboardURL(port: port, tab: initialTab)
        }

        let boundPort: UInt16
        do {
            boundPort = try await startListener(preferredPort: Self.preferredPort)
        } catch {
            boundPort = try await startListener(preferredPort: nil)
        }
        activePort = boundPort
        return makeDashboardURL(port: boundPort, tab: initialTab)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        activePort = nil
    }

    private func makeDashboardURL(port: UInt16, tab: String?) -> URL {
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = Int(port)
        comps.path = "/"
        if let tab, !tab.isEmpty {
            comps.queryItems = [URLQueryItem(name: "tab", value: tab)]
        }
        return comps.url ?? URL(string: "http://127.0.0.1:\(port)/")!
    }

    private func startListener(preferredPort: UInt16?) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let portValue = preferredPort, let nwPort = NWEndpoint.Port(rawValue: portValue) {
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        } else {
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        }

        let newListener = try NWListener(using: params)
        newListener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            self.accept(connection)
        }

        let readyPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let gate = ResumeOnceGate()
            newListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard gate.claim() else { return }
                    if let port = newListener.port?.rawValue {
                        continuation.resume(returning: port)
                    } else {
                        continuation.resume(throwing: DashboardServerError.bindFailed)
                    }
                case let .failed(error):
                    guard gate.claim() else { return }
                    newListener.cancel()
                    continuation.resume(throwing: error)
                case .cancelled:
                    guard gate.claim() else { return }
                    continuation.resume(throwing: DashboardServerError.bindFailed)
                default:
                    break
                }
            }
            newListener.start(queue: queue)
        }

        // Clear startup-only continuation handler while keeping listener active.
        newListener.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                Task { @MainActor [weak self] in
                    self?.stop()
                }
            }
        }
        listener = newListener
        return readyPort
    }

    nonisolated private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    nonisolated private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var next = buffer
            if let chunk, !chunk.isEmpty {
                next.append(chunk)
            }
            if next.count > Self.maxBodyBytes + 16_384 {
                self.sendResponse(
                    on: connection,
                    status: "413 Payload Too Large",
                    contentType: "application/json; charset=utf-8",
                    body: Data(#"{"error":"Payload too large"}"#.utf8)
                )
                return
            }

            if let parsed = Self.tryParseHTTPRequest(next) {
                Task { @MainActor [weak self] in
                    guard let self else {
                        connection.cancel()
                        return
                    }
                    let response = await self.route(parsed)
                    self.sendResponse(
                        on: connection,
                        status: response.status,
                        contentType: response.contentType,
                        body: response.body
                    )
                }
                return
            }

            if isComplete {
                connection.cancel()
            } else {
                self.receiveRequest(on: connection, buffer: next)
            }
        }
    }

    nonisolated private func sendResponse(
        on connection: NWConnection,
        status: String,
        contentType: String,
        body: Data
    ) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Cache-Control: no-store, max-age=0\r\n"
        header += "X-Content-Type-Options: nosniff\r\n"
        header += "Connection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - HTTP Request Parser & Routing

    private struct HTTPRequest: Sendable {
        let method: String
        let path: String
        let queryItems: [String: String]
        let headers: [String: String]
        let body: Data
    }

    private struct HTTPResponse: Sendable {
        let status: String
        let contentType: String
        let body: Data

        static func json(_ data: Data, status: String = "200 OK") -> HTTPResponse {
            HTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: data)
        }

        static func error(_ message: String, status: String = "400 Bad Request") -> HTTPResponse {
            let escaped = (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data(#"{"error":"error"}"#.utf8)
            return HTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: escaped)
        }
    }

    nonisolated private static func tryParseHTTPRequest(_ data: Data) -> HTTPRequest? {
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        guard let headerRange = data.range(of: sep) else { return nil }
        let headerData = data[..<headerRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headerRange.upperBound
        guard data.count - bodyStart >= contentLength else { return nil }
        let body = contentLength > 0 ? Data(data[bodyStart..<(bodyStart + contentLength)]) : Data()

        let comps = URLComponents(string: "http://127.0.0.1" + rawTarget)
        let path = comps?.path ?? "/"
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        return HTTPRequest(method: method, path: path, queryItems: query, headers: headers, body: body)
    }

    private func isAllowedHost(_ headers: [String: String]) -> Bool {
        guard let host = headers["host"]?.lowercased() else { return true }
        return host.hasPrefix("127.0.0.1") || host.hasPrefix("localhost") || host.hasPrefix("[::1]")
    }

    private func route(_ req: HTTPRequest) async -> HTTPResponse {
        guard isAllowedHost(req.headers) else {
            return .error("Forbidden host", status: "403 Forbidden")
        }

        if req.method == "GET" && (req.path == "/" || req.path == "/index.html") {
            return HTTPResponse(
                status: "200 OK",
                contentType: "text/html; charset=utf-8",
                body: Data(LocalDashboardHTML.page.utf8)
            )
        }

        if req.method == "GET" && req.path == "/api/health" {
            let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "2.7.0"
            let payload = #"{"service":"ai-quota-bar","version":"\#(version)","ok":true}"#
            return .json(Data(payload.utf8))
        }

        if req.method == "GET" && req.path == "/api/overview" {
            let rangeParam = req.queryItems["range"] ?? "currentCycle"
            let force = req.queryItems["force"] == "1" || req.queryItems["force"] == "true"
            let range = parseRange(rangeParam)
            let scope = req.queryItems["scope"].flatMap(UsageCostScope.init(rawValue:))
            let accountOverrides: [UsageProvider: String] = [
                .codex: req.queryItems["codexAccount"],
                .claude: req.queryItems["claudeAccount"],
                .agy: req.queryItems["agyAccount"],
            ].compactMapValues { ($0?.isEmpty == false) ? $0 : nil }
            return await buildOverviewResponse(
                range: range,
                force: force,
                scopeOverride: scope,
                accountOverrides: accountOverrides
            )
        }

        if req.method == "POST" && req.path == "/api/refresh" {
            store?.refreshAllManual()
            return .json(Data(#"{"ok":true}"#.utf8))
        }

        if req.method == "POST" && req.path == "/api/harnesses" {
            return handleSaveHarness(body: req.body)
        }

        if req.method == "DELETE" && req.path.hasPrefix("/api/harnesses/") {
            let rawID = String(req.path.dropFirst("/api/harnesses/".count))
                .removingPercentEncoding ?? ""
            return handleDeleteHarness(id: rawID)
        }

        if req.method == "POST" && req.path == "/api/open-harnesses-folder" {
            store?.openCustomHarnessesFolder()
            return .json(Data(#"{"ok":true}"#.utf8))
        }

        if req.method == "POST" && req.path == "/api/open-legacy-codex" {
            do {
                let url = try await legacyUsageClient.dashboardURL()
                var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                comps?.queryItems = nil
                let target = comps?.url ?? url
                NSWorkspace.shared.open(target)
                return .json(Data(#"{"ok":true}"#.utf8))
            } catch {
                return .error("本地 codex-usage 服务未启动或不可用", status: "503 Service Unavailable")
            }
        }

        return .error("Not Found", status: "404 Not Found")
    }

    private func parseRange(_ raw: String) -> UsageTimeRange {
        switch raw {
        case "currentCycle": .currentCycle
        case "day", "today": .day
        case "week": .week
        case "month": .month
        case "all": .all
        default: .currentCycle
        }
    }

    // MARK: - Overview Payload Builder

    private func buildOverviewResponse(
        range: UsageTimeRange,
        force: Bool,
        scopeOverride: UsageCostScope? = nil,
        accountOverrides: [UsageProvider: String] = [:]
    ) async -> HTTPResponse {
        guard let store else {
            return .error("Store unavailable", status: "503 Service Unavailable")
        }
        store.syncLiveLocalIdentities(triggerSwitchRefresh: true)
        let now = Date()
        let ttl: TimeInterval = range == .all ? 300 : 45
        let effectiveScope = scopeOverride ?? store.selectedCostScope

        let codexAccountID = accountOverrides[.codex] ?? store.effectiveViewingAccountID(for: .codex)
        let claudeAccountID = accountOverrides[.claude] ?? store.effectiveViewingAccountID(for: .claude)
        let agyAccountID = accountOverrides[.agy] ?? store.effectiveViewingAccountID(for: .agy)

        let codexFilter = store.costAccountFilter(
            for: .codex, accountID: codexAccountID, forceSingleAccount: range == .currentCycle, scopeOverride: effectiveScope
        )
        let claudeFilter = store.costAccountFilter(
            for: .claude, accountID: claudeAccountID, forceSingleAccount: range == .currentCycle, scopeOverride: effectiveScope
        )
        let agyFilter = store.costAccountFilter(
            for: .agy, accountID: agyAccountID, forceSingleAccount: range == .currentCycle, scopeOverride: effectiveScope
        )
        let codexCycleFilter = store.costAccountFilter(for: .codex, accountID: codexAccountID, forceSingleAccount: true)
        let claudeCycleFilter = store.costAccountFilter(for: .claude, accountID: claudeAccountID, forceSingleAccount: true)
        let agyCycleFilter = store.costAccountFilter(for: .agy, accountID: agyAccountID, forceSingleAccount: true)

        let codexStart = range == .currentCycle ? store.currentCycleBounds(for: .codex, accountID: codexAccountID, now: now)?.start : nil
        let claudeStart = range == .currentCycle ? store.currentCycleBounds(for: .claude, accountID: claudeAccountID, now: now)?.start : nil
        let agyStart = range == .currentCycle ? store.currentCycleBounds(for: .agy, accountID: agyAccountID, now: now)?.start : nil

        let codexCustomStart = store.hasCustomCycleStart(for: .codex, accountID: codexAccountID, now: now)
        let claudeCustomStart = store.hasCustomCycleStart(for: .claude, accountID: claudeAccountID, now: now)
        let agyCustomStart = store.hasCustomCycleStart(for: .agy, accountID: agyAccountID, now: now)

        // Scan all three providers concurrently on background actors.
        async let codexUsageTask: ProviderCostSummary? = try? costScanner.scanProvider(
            .codex, range: range, customStart: codexStart, ttl: ttl, force: force, now: now, accountFilter: codexFilter
        )
        async let claudeUsageTask: ProviderCostSummary? = try? costScanner.scanProvider(
            .claude, range: range, customStart: claudeStart, ttl: ttl, force: force, now: now, accountFilter: claudeFilter
        )
        async let agyUsageTask: ProviderCostSummary? = try? costScanner.scanProvider(
            .antigravity, range: range, customStart: agyStart, ttl: ttl, force: force, now: now, accountFilter: agyFilter
        )

        // Also ensure cycle spend windows for all three providers are up-to-date for quota ring cards (strictly single-account).
        let codex5Bounds = store.cycleWindowBounds(for: .codex, period: .fiveHours, accountID: codexAccountID, now: now)
        let codexWBounds = store.cycleWindowBounds(for: .codex, period: .weekly, accountID: codexAccountID, now: now)
        let claude5Bounds = store.cycleWindowBounds(for: .claude, period: .fiveHours, accountID: claudeAccountID, now: now)
        let claudeWBounds = store.cycleWindowBounds(for: .claude, period: .weekly, accountID: claudeAccountID, now: now)
        let agy5Bounds = store.cycleWindowBounds(for: .agy, period: .fiveHours, accountID: agyAccountID, now: now)
        let agyWBounds = store.cycleWindowBounds(for: .agy, period: .weekly, accountID: agyAccountID, now: now)
        let agyRouted5Bounds = store.agyRoutedCycleBounds(period: .fiveHours, accountID: agyAccountID, now: now)
        let agyRoutedWBounds = store.agyRoutedCycleBounds(period: .weekly, accountID: agyAccountID, now: now)

        async let c5Cycle: CycleWindowUsage? = codex5Bounds.asyncMap {
            try? await costScanner.scanWindow(.codex, start: $0.start, end: now, ttl: ttl, force: force, accountFilter: codexCycleFilter)
        }
        async let cWCycle: CycleWindowUsage? = codexWBounds.asyncMap {
            try? await costScanner.scanWindow(.codex, start: $0.start, end: now, ttl: ttl, force: force, accountFilter: codexCycleFilter)
        }
        async let cl5Cycle: CycleWindowUsage? = claude5Bounds.asyncMap {
            try? await costScanner.scanWindow(.claude, start: $0.start, end: now, ttl: ttl, force: force, accountFilter: claudeCycleFilter)
        }
        async let clWCycle: CycleWindowUsage? = claudeWBounds.asyncMap {
            try? await costScanner.scanWindow(.claude, start: $0.start, end: now, ttl: ttl, force: force, accountFilter: claudeCycleFilter)
        }
        async let a5Cycle: CycleWindowUsage? = agy5Bounds.asyncMap {
            try? await costScanner.scanWindow(.antigravity, start: $0.start, end: now, ttl: ttl, force: force, accountFilter: agyCycleFilter)
        }
        async let aWCycle: CycleWindowUsage? = agyWBounds.asyncMap {
            try? await costScanner.scanWindow(.antigravity, start: $0.start, end: now, ttl: ttl, force: force, accountFilter: agyCycleFilter)
        }
        async let ar5Cycle: CycleWindowUsage? = agyRouted5Bounds.asyncMap {
            try? await costScanner.scanWindow(.antigravity, start: $0.start, end: now, ttl: ttl, force: force, routedOnly: true, accountFilter: agyCycleFilter)
        }
        async let arWCycle: CycleWindowUsage? = agyRoutedWBounds.asyncMap {
            try? await costScanner.scanWindow(.antigravity, start: $0.start, end: now, ttl: ttl, force: force, routedOnly: true, accountFilter: agyCycleFilter)
        }

        let (codexUsage, claudeUsage, agyUsage) = await (codexUsageTask, claudeUsageTask, agyUsageTask)
        let (c5U, cWU, cl5U, clWU, a5U, aWU) = await (c5Cycle, cWCycle, cl5Cycle, clWCycle, a5Cycle, aWCycle)
        let (ar5U, arWU) = await (ar5Cycle, arWCycle)

        let harnesses = CustomHarnessLoader.loadAll()
        store.refreshCustomHarnesses()

        let codexCard = makeCodexPayload(
            store: store, accountID: codexAccountID, now: now, usage: codexUsage, isCustomStart: codexCustomStart,
            fiveUsage: c5U, weekUsage: cWU
        )
        let claudeCard = makeClaudePayload(
            store: store, accountID: claudeAccountID, now: now, usage: claudeUsage, isCustomStart: claudeCustomStart,
            fiveUsage: cl5U, weekUsage: clWU
        )
        let agyCard = makeAGYPayload(
            store: store, accountID: agyAccountID, now: now, usage: agyUsage, isCustomStart: agyCustomStart,
            fiveUsage: a5U, weekUsage: aWU,
            routedFiveUsage: ar5U, routedWeekUsage: arWU
        )

        let alarmsPayload = store.reminderAlarms.map { alarm in
            AlarmPayload(
                id: alarm.id.uuidString,
                title: alarm.title,
                repeatTitle: alarm.repeatRule.title,
                isEnabled: alarm.isEnabled,
                nextFireAt: alarm.nextFireDate(after: now)
            )
        }

        let legacyCLI = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("codex-usage/src/cli.js").path
        let legacyAvailable = FileManager.default.fileExists(atPath: legacyCLI)

        let payload = OverviewPayload(
            generatedAt: now,
            range: range.rawValue,
            costScope: effectiveScope.rawValue,
            harnessesDir: "~/.config/ai-quota-bar/harnesses",
            legacyCodexAvailable: legacyAvailable,
            providers: [codexCard, claudeCard, agyCard],
            harnesses: harnesses,
            alarms: alarmsPayload
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(payload) else {
            return .error("Failed to encode overview", status: "500 Internal Server Error")
        }
        return .json(data)
    }

    private func makeAccountPayloads(for provider: UsageProvider, store: QuotaStore, now: Date) -> [AccountItemPayload] {
        let accounts = store.orderedAccounts(for: provider)
        return accounts.map { profile in
            let proj = store.primaryRemainingProjection(for: provider, accountID: profile.id, now: now)
            return AccountItemPayload(
                id: profile.id,
                shortLabel: profile.shortLabel(among: accounts),
                fullLabel: profile.fullLabel,
                email: profile.email,
                plan: profile.planType?.uppercased(),
                isActive: store.isAccountActive(profile.id, for: provider),
                surfaceBadge: store.accountSurfaceBadge(profile.id, for: provider),
                headlinePercent: proj.effectiveRemainingPercent,
                isEstimated: proj.isEstimated,
                projectionBadge: proj.badgeText,
                hasRecentSurge: store.recentSurgeEvent(for: provider, accountID: profile.id, now: now) != nil
            )
        }
    }

    private func makeCodexPayload(
        store: QuotaStore,
        accountID: String?,
        now: Date,
        usage: ProviderCostSummary?,
        isCustomStart: Bool,
        fiveUsage: CycleWindowUsage?,
        weekUsage: CycleWindowUsage?
    ) -> ProviderPayload {
        let snap = store.codexSnapshot(forAccount: accountID)
        let fiveProj = store.codexProjection(forAccount: accountID, period: .fiveHours, now: now)
        let weekProj = store.codexProjection(forAccount: accountID, period: .weekly, now: now)

        let fiveWin = makeWindowPayload(
            store: store, provider: .codex, period: .fiveHours,
            projection: fiveProj,
            scannedUsage: fiveUsage, accountID: accountID, now: now
        )
        let weekWin = makeWindowPayload(
            store: store, provider: .codex, period: .weekly,
            projection: weekProj,
            scannedUsage: weekUsage, accountID: accountID, now: now
        )
        return ProviderPayload(
            id: "codex",
            title: "Codex",
            shortTitle: "Codex",
            subtitle: "OpenAI · ChatGPT",
            accent: "#10B981",
            accentSecondary: "#14B8A6",
            plan: snap?.planType?.uppercased() ?? store.accountProfile(for: accountID, provider: .codex)?.planType?.uppercased(),
            error: store.codexError,
            activeAccountId: store.activeAccountID(for: .codex),
            viewingAccountId: accountID,
            accounts: makeAccountPayloads(for: .codex, store: store, now: now),
            recentSurgeSummary: store.recentSurgeEvent(for: .codex, accountID: accountID, now: now)?.summaryZh,
            fiveHour: fiveWin,
            weekly: weekWin,
            extraWindows: [],
            groups: [],
            routedGroups: [],
            usage: makeUsagePayload(usage, isCustomStart: isCustomStart)
        )
    }

    private func makeClaudePayload(
        store: QuotaStore,
        accountID: String?,
        now: Date,
        usage: ProviderCostSummary?,
        isCustomStart: Bool,
        fiveUsage: CycleWindowUsage?,
        weekUsage: CycleWindowUsage?
    ) -> ProviderPayload {
        let snap = store.claudeSnapshot(forAccount: accountID)
        let fiveProj = store.claudeProjection(forAccount: accountID, period: .fiveHours, now: now)
        let weekProj = store.claudeProjection(forAccount: accountID, period: .weekly, now: now)
        let extras = (snap?.windows ?? [])
            .filter { $0.scope != nil && $0.isCurrent(at: now) }
            .map { ExtraWindowPayload(label: $0.scope ?? "模型", remaining: $0.remainingPercent, used: $0.usedPercent, resetsAt: $0.resetsAt) }

        let fiveWin = makeWindowPayload(
            store: store, provider: .claude, period: .fiveHours,
            projection: fiveProj,
            scannedUsage: fiveUsage, accountID: accountID, now: now
        )
        let weekWin = makeWindowPayload(
            store: store, provider: .claude, period: .weekly,
            projection: weekProj,
            scannedUsage: weekUsage, accountID: accountID, now: now
        )
        return ProviderPayload(
            id: "claude",
            title: "Claude",
            shortTitle: "Claude",
            subtitle: "Anthropic",
            accent: "#E6804D",
            accentSecondary: "#F59E0B",
            plan: snap?.extraUsage?.enabled == true ? "EXTRA ON" : store.accountProfile(for: accountID, provider: .claude)?.planType?.uppercased(),
            error: store.claudeError,
            activeAccountId: store.activeAccountID(for: .claude),
            viewingAccountId: accountID,
            accounts: makeAccountPayloads(for: .claude, store: store, now: now),
            recentSurgeSummary: store.recentSurgeEvent(for: .claude, accountID: accountID, now: now)?.summaryZh,
            fiveHour: fiveWin,
            weekly: weekWin,
            extraWindows: extras,
            groups: [],
            routedGroups: [],
            usage: makeUsagePayload(usage, isCustomStart: isCustomStart)
        )
    }

    private func makeAGYPayload(
        store: QuotaStore,
        accountID: String?,
        now: Date,
        usage: ProviderCostSummary?,
        isCustomStart: Bool,
        fiveUsage: CycleWindowUsage?,
        weekUsage: CycleWindowUsage?,
        routedFiveUsage: CycleWindowUsage?,
        routedWeekUsage: CycleWindowUsage?
    ) -> ProviderPayload {
        let reading = store.agyReading(forAccount: accountID, routedOnly: false)
        let routedReading = store.agyReading(forAccount: accountID, routedOnly: true)
        let groups = (reading?.groups ?? []).map { group -> AGYGroupPayload in
            let fiveB = group.buckets.first { $0.window == "5h" && reading?.isValid($0, now: now) == true }
            let weekB = group.buckets.first { $0.window == "weekly" && reading?.isValid($0, now: now) == true }
            return AGYGroupPayload(
                name: group.name,
                fiveHourRemaining: fiveB?.remainingPercent,
                fiveHourResetsAt: fiveB?.resetsAt,
                fiveHourDisabled: fiveB.map { !$0.isActive } ?? false,
                fiveHourUsedUSD: fiveUsage?.usd,
                fiveHourMaxUSD: nil,
                weeklyRemaining: weekB?.remainingPercent,
                weeklyResetsAt: weekB?.resetsAt,
                weeklyDisabled: weekB.map { !$0.isActive } ?? false,
                weeklyUsedUSD: weekUsage?.usd,
                weeklyMaxUSD: nil
            )
        }
        let routedGroups = (routedReading?.groups ?? []).map { group -> AGYGroupPayload in
            let weekB = group.buckets.first { $0.window == "weekly" && routedReading?.isValid($0, now: now) == true }
            let fiveRaw = group.buckets.first { $0.window == "5h" && routedReading?.isValid($0, now: now) == true }
            let fiveDisabled: Bool = {
                if let fiveRaw {
                    return !fiveRaw.isActive || (fiveRaw.resetsAt == nil && (weekB?.remainingPercent ?? 100) <= 0.0001)
                }
                return (weekB?.remainingPercent ?? 100) <= 0.0001
            }()
            let fiveRem = fiveRaw?.remainingPercent ?? (fiveDisabled ? 100.0 : nil)
            let fiveUsed = routedFiveUsage?.usd
            let weekUsed = routedWeekUsage?.usd
            let fiveImplied: Double? = {
                guard !fiveDisabled, let rem = fiveRem, let usd = fiveUsed, usd > 0.01 else { return nil }
                let usedPct = max(0, min(100, 100 - rem))
                return (usedPct >= 2.0 && usedPct < 99.5) ? (usd / (usedPct / 100.0)) : nil
            }()
            let weekImplied: Double? = {
                guard weekB?.isActive == true, let rem = weekB?.remainingPercent, let usd = weekUsed, usd > 0.01 else { return nil }
                let usedPct = max(0, min(100, 100 - rem))
                return (usedPct >= 2.0 && usedPct < 99.5) ? (usd / (usedPct / 100.0)) : nil
            }()
            return AGYGroupPayload(
                name: group.name,
                fiveHourRemaining: fiveRem,
                fiveHourResetsAt: fiveRaw?.resetsAt,
                fiveHourDisabled: fiveDisabled,
                fiveHourUsedUSD: fiveUsed,
                fiveHourMaxUSD: fiveImplied,
                weeklyRemaining: weekB?.remainingPercent,
                weeklyResetsAt: weekB?.resetsAt,
                weeklyDisabled: weekB.map { !$0.isActive } ?? false,
                weeklyUsedUSD: weekUsed,
                weeklyMaxUSD: weekImplied
            )
        }

        let fiveProj = store.agyProjection(forAccount: accountID, period: .fiveHours, now: now)
        let weekProj = store.agyProjection(forAccount: accountID, period: .weekly, now: now)

        let fiveWin = makeWindowPayload(
            store: store, provider: .agy, period: .fiveHours,
            projection: fiveProj,
            scannedUsage: fiveUsage, accountID: accountID, now: now
        )
        let weekWin = makeWindowPayload(
            store: store, provider: .agy, period: .weekly,
            projection: weekProj,
            scannedUsage: weekUsage, accountID: accountID, now: now
        )
        return ProviderPayload(
            id: "agy",
            title: "Antigravity",
            shortTitle: "AGY",
            subtitle: "Google Gemini · AGY",
            accent: "#8B5CF6",
            accentSecondary: "#3B82F6",
            plan: reading?.accountPlan ?? store.accountProfile(for: accountID, provider: .agy)?.planType ?? reading?.source,
            error: store.agyError,
            activeAccountId: store.activeAccountID(for: .agy),
            viewingAccountId: accountID,
            accounts: makeAccountPayloads(for: .agy, store: store, now: now),
            recentSurgeSummary: store.recentSurgeEvent(for: .agy, accountID: accountID, now: now)?.summaryZh,
            fiveHour: fiveWin,
            weekly: weekWin,
            extraWindows: [],
            groups: groups,
            routedGroups: routedGroups,
            usage: makeUsagePayload(usage, isCustomStart: isCustomStart)
        )
    }

    private func makeWindowPayload(
        store: QuotaStore,
        provider: UsageProvider,
        period: StatusQuotaPeriod,
        projection: QuotaWindowProjection,
        scannedUsage: CycleWindowUsage?,
        accountID: String?,
        now: Date
    ) -> WindowPayload {
        let remaining = projection.effectiveRemainingPercent
        let resetsAt = projection.officialResetsAt ?? projection.estimatedNextResetAt
        let usedPct = remaining.map { max(0, min(100, 100 - $0)) }
        let config = store.cycleBudgetConfig(for: provider, period: period, accountID: accountID)
        let customStart = config.effectiveCustomStart(for: resetsAt)
        let localUSD = scannedUsage?.usd ?? 0
        let extraUSD = config.effectiveExtraUsed(for: resetsAt)
        let totalUsed = max(0, localUSD + extraUSD)
        let impliedMax: Double? = {
            if !projection.isEstimated, let usedPct, usedPct >= 2.0, totalUsed > 0.01 {
                return totalUsed / (usedPct / 100.0)
            }
            return nil
        }()
        let effectiveMax = config.maxUSD ?? impliedMax
        let duration: TimeInterval = period == .fiveHours ? 5 * 3600 : 7 * 86400
        let start = scannedUsage?.start ?? customStart ?? projection.inferredResetAt ?? resetsAt?.addingTimeInterval(-duration)

        return WindowPayload(
            remaining: remaining,
            used: usedPct,
            resetsAt: resetsAt,
            cycleUsedUSD: totalUsed,
            cycleMaxUSD: effectiveMax,
            isMaxEstimated: config.maxUSD == nil && impliedMax != nil,
            cycleStart: start,
            isCustomStart: customStart != nil,
            isEstimated: projection.isEstimated,
            projectionBadge: projection.badgeText,
            projectionNote: projection.isEstimated ? projection.resetCaption : nil,
            projectionDetail: projection.detailExplanation
        )
    }

    private func makePerformancePayload(_ perf: PerformanceStats) -> PerformancePayload? {
        guard perf.hasAnyMetric else { return nil }
        return PerformancePayload(
            ttftMedianMs: perf.ttftMedianMs,
            ttftP95Ms: perf.ttftP95Ms,
            ttftSamples: perf.ttftSampleCount,
            tps: perf.tps,
            speedSamples: perf.speedSampleCount,
            isEstimated: perf.isEstimated
        )
    }

    private func makeUsagePayload(_ summary: ProviderCostSummary?, isCustomStart: Bool) -> UsagePayload {
        guard let summary else {
            return UsagePayload(
                usd: 0, totalTokens: 0, inputTokens: 0, cachedTokens: 0, outputTokens: 0,
                pricedTokens: 0, unpricedTokens: 0, requests: 0, cacheHitRate: nil,
                periodStart: nil, periodEnd: nil, isCustomStart: isCustomStart,
                buckets: [], models: [], performance: nil, routedUsage: nil
            )
        }
        let routedPayload = summary.routedUsage.map { routed in
            RoutedUsagePayload(
                label: routed.label,
                usd: routed.usd,
                totalTokens: routed.totalTokens,
                inputTokens: routed.inputTokens,
                cachedTokens: routed.cachedTokens,
                outputTokens: routed.outputTokens,
                pricedTokens: routed.pricedTokens,
                unpricedTokens: routed.unpricedTokens,
                requests: routed.requests,
                cacheHitRate: routed.cacheHitRate,
                buckets: routed.buckets.map {
                    BucketPayload(label: $0.label, rangeLabel: $0.rangeLabel, usd: $0.usd, tokens: $0.tokens, requests: $0.requests)
                },
                models: routed.topModels.map {
                    ModelPayload(
                        name: $0.name,
                        shortName: $0.shortName,
                        usd: $0.usd,
                        tokens: $0.tokens,
                        ttftMedianMs: $0.ttftMedianMs,
                        tps: $0.tps,
                        isTimingEstimated: $0.isTimingEstimated
                    )
                },
                performance: makePerformancePayload(routed.performance)
            )
        }
        return UsagePayload(
            usd: summary.usd,
            totalTokens: summary.totalTokens,
            inputTokens: summary.inputTokens,
            cachedTokens: summary.cachedTokens,
            outputTokens: summary.outputTokens,
            pricedTokens: summary.pricedTokens,
            unpricedTokens: summary.unpricedTokens,
            requests: summary.requests,
            cacheHitRate: summary.cacheHitRate,
            periodStart: summary.periodStart,
            periodEnd: summary.periodEnd,
            isCustomStart: isCustomStart,
            buckets: summary.buckets.map {
                BucketPayload(label: $0.label, rangeLabel: $0.rangeLabel, usd: $0.usd, tokens: $0.tokens, requests: $0.requests)
            },
            models: summary.topModels.map {
                ModelPayload(
                    name: $0.name,
                    shortName: $0.shortName,
                    usd: $0.usd,
                    tokens: $0.tokens,
                    ttftMedianMs: $0.ttftMedianMs,
                    tps: $0.tps,
                    isTimingEstimated: $0.isTimingEstimated
                )
            },
            performance: makePerformancePayload(summary.performance),
            routedUsage: routedPayload
        )
    }

    // MARK: - External Harness CRUD

    private struct HarnessUpsertRequest: Decodable {
        let id: String
        let name: String
        let shortName: String?
        let symbol: String?
        let accentHex: String?
        let primaryLabel: String?
        let primaryRemainingPercent: Double?
        let primaryResetsAt: String?
        let secondaryLabel: String?
        let secondaryRemainingPercent: Double?
        let spendUSD: Double?
        let budgetUSD: Double?
        let tokens: Int64?
        let requests: Int?
        let note: String?
    }

    private func handleSaveHarness(body: Data) -> HTTPResponse {
        guard let req = try? JSONDecoder().decode(HarnessUpsertRequest.self, from: body) else {
            return .error("JSON 格式错误，请检查必填字段 id 与 name")
        }
        let resetsAt = req.primaryResetsAt.flatMap { QuotaFormatters.parseISO8601($0) }
        let snapshot = CustomHarnessSnapshot(
            id: req.id,
            name: req.name,
            shortName: req.shortName ?? req.name,
            symbol: req.symbol,
            accentHex: req.accentHex,
            primaryLabel: req.primaryLabel,
            primaryRemainingPercent: req.primaryRemainingPercent,
            primaryResetsAt: resetsAt,
            secondaryLabel: req.secondaryLabel,
            secondaryRemainingPercent: req.secondaryRemainingPercent,
            spendUSD: req.spendUSD,
            budgetUSD: req.budgetUSD,
            tokens: req.tokens,
            requests: req.requests,
            note: req.note,
            updatedAt: Date()
        )
        do {
            try CustomHarnessLoader.save(snapshot)
            store?.refreshCustomHarnesses()
            let updated = CustomHarnessLoader.loadAll()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(["harnesses": updated])
            return .json(data)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    private func handleDeleteHarness(id: String) -> HTTPResponse {
        do {
            try CustomHarnessLoader.delete(id: id)
            store?.refreshCustomHarnesses()
            let updated = CustomHarnessLoader.loadAll()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(["harnesses": updated])
            return .json(data)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    // MARK: - Encodable Wire Models

    private struct OverviewPayload: Encodable {
        let generatedAt: Date
        let range: String
        let costScope: String
        let harnessesDir: String
        let legacyCodexAvailable: Bool
        let providers: [ProviderPayload]
        let harnesses: [CustomHarnessSnapshot]
        let alarms: [AlarmPayload]
    }

    private struct AccountItemPayload: Encodable {
        let id: String
        let shortLabel: String
        let fullLabel: String
        let email: String?
        let plan: String?
        let isActive: Bool
        let surfaceBadge: String?
        let headlinePercent: Double?
        let isEstimated: Bool
        let projectionBadge: String?
        let hasRecentSurge: Bool
    }

    private struct ProviderPayload: Encodable {
        let id: String
        let title: String
        let shortTitle: String
        let subtitle: String
        let accent: String
        let accentSecondary: String
        let plan: String?
        let error: String?
        let activeAccountId: String?
        let viewingAccountId: String?
        let accounts: [AccountItemPayload]
        let recentSurgeSummary: String?
        let fiveHour: WindowPayload
        let weekly: WindowPayload
        let extraWindows: [ExtraWindowPayload]
        let groups: [AGYGroupPayload]
        let routedGroups: [AGYGroupPayload]
        let usage: UsagePayload
    }

    private struct WindowPayload: Encodable {
        let remaining: Double?
        let used: Double?
        let resetsAt: Date?
        let cycleUsedUSD: Double
        let cycleMaxUSD: Double?
        let isMaxEstimated: Bool
        let cycleStart: Date?
        let isCustomStart: Bool
        let isEstimated: Bool
        let projectionBadge: String?
        let projectionNote: String?
        let projectionDetail: String?
    }

    private struct ExtraWindowPayload: Encodable {
        let label: String
        let remaining: Double
        let used: Double
        let resetsAt: Date?
    }

    private struct AGYGroupPayload: Encodable {
        let name: String
        let fiveHourRemaining: Double?
        let fiveHourResetsAt: Date?
        let fiveHourDisabled: Bool
        let fiveHourUsedUSD: Double?
        let fiveHourMaxUSD: Double?
        let weeklyRemaining: Double?
        let weeklyResetsAt: Date?
        let weeklyDisabled: Bool
        let weeklyUsedUSD: Double?
        let weeklyMaxUSD: Double?
    }

    private struct PerformancePayload: Encodable {
        let ttftMedianMs: Double?
        let ttftP95Ms: Double?
        let ttftSamples: Int
        let tps: Double?
        let speedSamples: Int
        let isEstimated: Bool
    }

    private struct UsagePayload: Encodable {
        let usd: Double
        let totalTokens: Int64
        let inputTokens: Int64
        let cachedTokens: Int64
        let outputTokens: Int64
        let pricedTokens: Int64
        let unpricedTokens: Int64
        let requests: Int
        let cacheHitRate: Double?
        let periodStart: Date?
        let periodEnd: Date?
        let isCustomStart: Bool
        let buckets: [BucketPayload]
        let models: [ModelPayload]
        let performance: PerformancePayload?
        let routedUsage: RoutedUsagePayload?
    }

    private struct RoutedUsagePayload: Encodable {
        let label: String
        let usd: Double
        let totalTokens: Int64
        let inputTokens: Int64
        let cachedTokens: Int64
        let outputTokens: Int64
        let pricedTokens: Int64
        let unpricedTokens: Int64
        let requests: Int
        let cacheHitRate: Double?
        let buckets: [BucketPayload]
        let models: [ModelPayload]
        let performance: PerformancePayload?
    }

    private struct BucketPayload: Encodable {
        let label: String
        let rangeLabel: String
        let usd: Double
        let tokens: Int64
        let requests: Int
    }

    private struct ModelPayload: Encodable {
        let name: String
        let shortName: String
        let usd: Double
        let tokens: Int64
        let ttftMedianMs: Double?
        let tps: Double?
        let isTimingEstimated: Bool
    }

    private struct AlarmPayload: Encodable {
        let id: String
        let title: String
        let repeatTitle: String
        let isEnabled: Bool
        let nextFireAt: Date?
    }
}

private final class ResumeOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}

private enum DashboardServerError: Error, LocalizedError {
    case bindFailed

    var errorDescription: String? {
        switch self {
        case .bindFailed: "无法绑定本机回环端口"
        }
    }
}

private extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async -> T?) async -> T? {
        guard let value = self else { return nil }
        return await transform(value)
    }
}
