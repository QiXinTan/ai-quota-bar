import CryptoKit
import Darwin
import Foundation
import QuotaZstd

// Adapted from Codenotch v1.27.0's desktop cache reader (MIT).
// Exact Chromium cache keys let us check both request variants without scanning the cache directory.
package struct ClaudeDesktopUsageCache: Sendable {
    static let freshness: TimeInterval = 120
    private static let maxEntryBytes = 512 * 1024
    private static let maxBodyBytes = 256 * 1024
    private static let headerSize = 24
    private static let headerMagic: UInt64 = 0xfcfb_6d1b_a772_5c30
    private static let zstdMagic: [UInt8] = [0x28, 0xb5, 0x2f, 0xfd]
    package let directory: URL

    package init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/Cache/Cache_Data", isDirectory: true)) {
        self.directory = directory
    }

    package func read(
        endpoint: String,
        accountSince: Date,
        notOlderThan: Date?,
        now: Date = Date(),
        freshness: TimeInterval = ClaudeDesktopUsageCache.freshness
    ) -> ClaudeDesktopUsageSnapshot? {
        var newest: ClaudeDesktopUsageSnapshot?

        for prefix in ["1/0/", ""] {
            for query in ["?via=plan", "?skip_spend=1", ""] {
                let key = prefix + endpoint + query
                let path = directory.appendingPathComponent(Self.entryName(for: key))
                guard let data = Self.readEntry(at: path),
                      let reading = Self.decodeEntry(data, key: key),
                      reading.isFresh(at: now, within: freshness),
                      reading.observedAt.addingTimeInterval(2) >= accountSince,
                      reading.observedAt >= (notOlderThan ?? .distantPast),
                      reading.windows.allSatisfy({ $0.isCurrent(at: now) }),
                      reading.observedAt > (newest?.observedAt ?? .distantPast) else { continue }
                newest = reading
            }
        }
        return newest
    }

    package static func entryName(for key: String) -> String {
        // Chromium interprets the first eight SHA-1 bytes as a little-endian integer.
        Insecure.SHA1.hash(data: Data(key.utf8)).prefix(8).reversed()
            .map { String(format: "%02x", $0) }.joined() + "_0"
    }

    private static func readEntry(at url: URL) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > headerSize, info.st_size <= maxEntryBytes else { return nil }
        return try? file.read(upToCount: maxEntryBytes)
    }

    private static func decodeEntry(_ data: Data, key: String) -> ClaudeDesktopUsageSnapshot? {
        let keyBytes = Array(key.utf8)
        let bodyStart = headerSize + keyBytes.count
        guard data.count > bodyStart + zstdMagic.count,
              data.withUnsafeBytes({ $0.loadUnaligned(as: UInt64.self).littleEndian }) == headerMagic,
              data.withUnsafeBytes({ Int($0.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian) }) == keyBytes.count,
              data[headerSize..<bodyStart].elementsEqual(keyBytes),
              data[bodyStart..<(bodyStart + zstdMagic.count)].elementsEqual(zstdMagic) else { return nil }

        return data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress?.advanced(by: bodyStart) else { return nil }
            let compressed = ZSTD_findFrameCompressedSize(start, data.count - bodyStart)
            guard ZSTD_isError(compressed) == 0, compressed > 0, compressed < data.count - bodyStart else { return nil }
            let headers = data.suffix(from: bodyStart + compressed).split(separator: 0)
            guard let field = headers.first(where: { String(decoding: $0.prefix(5), as: UTF8.self).lowercased() == "date:" }),
                  let date = QuotaFormatters.parseHTTPDate(String(decoding: field.dropFirst(5), as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)) else { return nil }
            var body = Data(count: maxBodyBytes)
            let written = body.withUnsafeMutableBytes { destination in
                ZSTD_decompress(destination.baseAddress, destination.count, start, compressed)
            }
            guard ZSTD_isError(written) == 0, written > 0, written <= body.count else { return nil }
            body.count = written
            return try? ClaudeDesktopUsageSnapshot.decode(from: body, observedAt: date, source: .desktopCache)
        }
    }
}
