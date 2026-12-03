import AppKit
import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication
import Security
import SQLite3

struct ClaudeSessionCredentials: Sendable {
    let organization: String
    let sessionKey: String
    let desktopPID: pid_t
    fileprivate let cookieRevisions: [String: Int64]

    var changedAt: Date {
        Date(timeIntervalSince1970: Double(cookieRevisions.values.max() ?? 0) / 1_000_000 - 11_644_473_600)
    }
}

enum ClaudeSessionReader {
    private static let desktopHome = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude", isDirectory: true)

    private struct Cookie {
        let host: String
        let plain: String?
        let encrypted: Data?
        let revision: Int64
    }

    private struct DesktopAccount: Decodable {
        let lastKnownAccountUuid: UUID?
    }

    private struct CodeAccount: Decodable {
        struct Profile: Decodable {
            let accountUuid: UUID?
            let organizationUuid: String?
        }
        let oauthAccount: Profile?
    }

    static func readCachedUsage(
        notOlderThan: Date?,
        freshness: TimeInterval = ClaudeDesktopUsageCache.freshness,
        allowInactiveDesktop: Bool = false
    ) throws -> ClaudeDesktopUsageSnapshot? {
        // Like Codenotch, use non-secret account metadata to find the Desktop cache.
        let decoder = JSONDecoder()
        let desktop = try decoder.decode(DesktopAccount.self, from: Data(contentsOf: desktopHome.appendingPathComponent("config.json")))
        let code = try decoder.decode(CodeAccount.self, from: Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude.json")))
        guard let account = desktop.lastKnownAccountUuid, account == code.oauthAccount?.accountUuid,
              let organization = code.oauthAccount?.organizationUuid, UUID(uuidString: organization) != nil else { return nil }
        let endpoint = ClaudeDesktopUsageClient.usageEndpoint(for: organization)
        if allowInactiveDesktop && NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").isEmpty {
            return ClaudeDesktopUsageCache().read(
                endpoint: endpoint, accountSince: .distantPast, notOlderThan: notOlderThan, freshness: freshness
            )
        }
        let (pid, cookies) = try readCookies(includeValues: false)
        let revisions = cookies.mapValues(\.revision)
        let changedAt = Date(timeIntervalSince1970: Double(revisions.values.max() ?? 0) / 1_000_000 - 11_644_473_600)
        let reading = ClaudeDesktopUsageCache().read(
            endpoint: endpoint,
            accountSince: changedAt,
            notOlderThan: notOlderThan,
            freshness: freshness
        )
        guard let reading, reading.observedAt.addingTimeInterval(2) >= changedAt else { return nil }
        let (activePID, current) = try readCookies(includeValues: false)
        guard pid == activePID, current.mapValues(\.revision) == revisions else { return nil }
        return reading
    }

    static func read(allowKeychainInteraction: Bool) throws -> ClaudeSessionCredentials {
        let (pid, cookies) = try readCookies()
        var values: [String: String] = [:]
        var key: Data?
        for (name, cookie) in cookies {
            if let plain = cookie.plain {
                values[name] = plain
            } else if let encrypted = cookie.encrypted {
                let decryptionKey = try key ?? encryptionKey(allowKeychainInteraction: allowKeychainInteraction)
                key = decryptionKey
                values[name] = try decrypt(encrypted, host: cookie.host, key: decryptionKey)
            }
        }
        guard let organization = values["lastActiveOrg"], UUID(uuidString: organization) != nil,
              let sessionKey = values["sessionKey"], !sessionKey.isEmpty,
              sessionKey.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 && $0.value != 59 }) else {
            throw ClaudeDesktopUsageError.sessionUnavailable
        }
        return ClaudeSessionCredentials(organization: organization, sessionKey: sessionKey,
                                        desktopPID: pid, cookieRevisions: cookies.mapValues(\.revision))
    }

    static func confirmCurrent(_ credentials: ClaudeSessionCredentials) throws {
        // A session switch during the request must not publish the previous account's result.
        let (pid, cookies) = try readCookies(includeValues: false)
        guard pid == credentials.desktopPID, cookies.mapValues(\.revision) == credentials.cookieRevisions else {
            throw ClaudeDesktopUsageError.sessionChanged
        }
    }

    private static func readCookies(includeValues: Bool = true) throws -> (pid_t, [String: Cookie]) {
        // Only the active desktop session's two usage-related cookies are read.
        // Neither decrypted cookies nor the Keychain password are persisted/logged.
        guard let application = NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first else {
            throw ClaudeDesktopUsageError.sessionUnavailable
        }
        let path = desktopHome.appendingPathComponent("Cookies").path
        var database: OpaquePointer?
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let database { sqlite3_close(database) }
            throw ClaudeDesktopUsageError.sessionUnavailable
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 1_000)
        var statement: OpaquePointer?
        let values = includeValues ? "value,encrypted_value" : "NULL,NULL"
        let sql = """
        SELECT host_key,name,\(values),last_update_utc FROM cookies
        WHERE host_key IN ('.claude.ai','claude.ai') AND path='/'
          AND name IN ('sessionKey','lastActiveOrg') AND top_frame_site_key=''
          AND (has_expires=0 OR expires_utc > ?)
        ORDER BY (host_key='claude.ai') DESC,last_update_utc DESC
        """
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ClaudeDesktopUsageError.sessionUnavailable
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64((Date().timeIntervalSince1970 + 11_644_473_600) * 1_000_000))
        var cookies: [String: Cookie] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let hostPointer = sqlite3_column_text(statement, 0),
                  let namePointer = sqlite3_column_text(statement, 1) else { continue }
            let host = String(cString: hostPointer)
            let name = String(cString: namePointer)
            guard cookies[name] == nil else { continue }
            let plain = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
            let encrypted = sqlite3_column_blob(statement, 3).map {
                Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, 3)))
            }
            guard !includeValues || !plain.isEmpty || encrypted != nil else { continue }
            cookies[name] = Cookie(host: host, plain: plain.isEmpty ? nil : plain,
                                   encrypted: encrypted, revision: sqlite3_column_int64(statement, 4))
            if cookies.count == 2 { break }
        }
        guard cookies.count == 2 else { throw ClaudeDesktopUsageError.sessionUnavailable }
        return (application.processIdentifier, cookies)
    }

    private static func encryptionKey(allowKeychainInteraction: Bool) throws -> Data {
        // Claude Safe Storage is a legacy login-keychain item. Its ACL can block in
        // SecItemCopyMatching even when the LAContext alone disallows interaction.
        var wasAllowed = DarwinBoolean(true)
        guard SecKeychainGetUserInteractionAllowed(&wasAllowed) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(allowKeychainInteraction) == errSecSuccess else {
            throw ClaudeDesktopUsageError.keychainAccess
        }
        defer { SecKeychainSetUserInteractionAllowed(wasAllowed.boolValue) }
        let context = LAContext()
        context.interactionNotAllowed = !allowKeychainInteraction
        context.localizedReason = "读取 Claude 当前账户的额度（登录信息仅在内存中使用）"
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "Claude Safe Storage",
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecUseAuthenticationContext: context,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let password = result as? Data else { throw ClaudeDesktopUsageError.keychainAccess }
        var key = Data(count: 16)
        let salt = Data("saltysalt".utf8)
        let status = password.withUnsafeBytes { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                key.withUnsafeMutableBytes { keyBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                        passwordBytes.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                        keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), 16)
                }
            }
        }
        guard status == kCCSuccess else { throw ClaudeDesktopUsageError.unsupportedEncryption }
        return key
    }

    private static func decrypt(_ encrypted: Data, host: String, key: Data) throws -> String {
        guard encrypted.prefix(3) == Data("v10".utf8) else {
            throw ClaudeDesktopUsageError.unsupportedEncryption
        }
        let cipher = Data(encrypted.dropFirst(3))
        let iv = Data(repeating: 32, count: 16)
        let capacity = cipher.count + kCCBlockSizeAES128
        var plain = Data(count: capacity)
        var written = 0
        let status = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                cipher.withUnsafeBytes { cipherBytes in
                    plain.withUnsafeMutableBytes { plainBytes in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                                cipherBytes.baseAddress, cipher.count, plainBytes.baseAddress, capacity, &written)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw ClaudeDesktopUsageError.unsupportedEncryption }
        plain = Data(plain.prefix(written))
        // Chromium cookie DB v24 binds the decrypted value to its domain hash.
        guard plain.prefix(32) == Data(SHA256.hash(data: Data(host.utf8))),
              let value = String(data: plain.dropFirst(32), encoding: .utf8) else {
            throw ClaudeDesktopUsageError.unsupportedEncryption
        }
        return value
    }

    static func desktopProxy(for pid: pid_t) throws -> (host: String, port: Int)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-p", String(pid), "-o", "command="]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let command = String(data: data, encoding: .utf8) else {
            throw ClaudeDesktopUsageError.proxyUnavailable
        }
        guard let range = command.range(of: "--proxy-server=") else { return nil }
        let value = command[range.upperBound...].split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        guard let url = URLComponents(string: value), url.scheme == "http",
              let host = url.host, ["127.0.0.1", "localhost", "::1"].contains(host),
              let port = url.port, (1...65535).contains(port), url.user == nil, url.password == nil else {
            throw ClaudeDesktopUsageError.proxyUnavailable
        }
        return (host, port)
    }
}
