import Darwin
import Foundation

private final class BoundedStderrBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()

    init(limit: Int = 8192) {
        self.limit = limit
    }

    func append(_ bytes: UnsafeRawBufferPointer) {
        lock.lock()
        defer { lock.unlock() }
        let remaining = limit - data.count
        guard remaining > 0, let base = bytes.baseAddress else { return }
        let take = min(remaining, bytes.count)
        if take > 0 {
            data.append(base.assumingMemoryBound(to: UInt8.self), count: take)
        }
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

enum QuotaSubprocess {
    static func read<Value: Sendable>(
        executable: URL,
        arguments: [String],
        directory: URL? = nil,
        environment: [String: String]? = nil,
        input: Data? = nil,
        timeout: Duration,
        completeResponse: Bool = false,
        parse: @escaping @Sendable (Data) throws -> Value?,
        classifyFailure: (@Sendable (String) -> Error?)? = nil
    ) async throws -> Value {
        try Task.checkCancellation()
        let process = Process()
        let stdin = input.map { _ in Pipe() }
        let stdout = Pipe()
        let stderr = classifyFailure != nil ? Pipe() : nil
        let stderrBuffer = classifyFailure != nil ? BoundedStderrBuffer(limit: 8192) : nil
        let reader = stdout.fileHandleForReading
        let (output, outputContinuation) = AsyncThrowingStream<Data, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(64)
        )
        let (terminated, terminationContinuation) = AsyncStream<Void>.makeStream()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment
        process.qualityOfService = .utility
        process.standardInput = stdin.map { $0 as Any } ?? FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr.map { $0 as Any } ?? FileHandle.nullDevice
        process.terminationHandler = { _ in terminationContinuation.finish() }
        try process.run()

        let pid = process.processIdentifier
        // Only target a process group if this child owns it.
        let ownsProcessGroup = getpgid(pid) == pid
        if let stderrReader = stderr?.fileHandleForReading, let stderrBuffer {
            stderrReader.readabilityHandler = { handle in
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = chunk.withUnsafeMutableBytes { bytes in
                    Darwin.read(handle.fileDescriptor, bytes.baseAddress, bytes.count)
                }
                if count > 0 {
                    chunk.withUnsafeBytes { raw in
                        stderrBuffer.append(UnsafeRawBufferPointer(rebasing: raw.prefix(count)))
                    }
                } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                    handle.readabilityHandler = nil
                }
            }
        }
        reader.readabilityHandler = { handle in
            // A single pipe read returns available bytes without waiting for a full buffer.
            var chunk = Data(count: 16_384)
            let count = chunk.withUnsafeMutableBytes { bytes in
                Darwin.read(handle.fileDescriptor, bytes.baseAddress, bytes.count)
            }
            if count > 0 {
                chunk.count = count
                guard case .dropped = outputContinuation.yield(chunk) else { return }
                handle.readabilityHandler = nil
                outputContinuation.finish(throwing: QuotaError.invalidResponse)
            } else if count == 0 {
                handle.readabilityHandler = nil
                outputContinuation.finish()
            } else if errno != EINTR && errno != EAGAIN {
                let code = POSIXErrorCode(rawValue: errno) ?? .EIO
                handle.readabilityHandler = nil
                outputContinuation.finish(throwing: POSIXError(code))
            }
        }

        var result: Result<Value, Error>
        do {
            try Task.checkCancellation()
            if let input, let writer = stdin?.fileHandleForWriting {
                _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
                try writer.write(contentsOf: input)
                if completeResponse { try writer.close() }
            }
            let value = try await withThrowingTaskGroup(of: Value.self) { group in
                group.addTask {
                    var pending = Data()
                    for try await chunk in output {
                        pending.append(chunk)
                        while !completeResponse, let newline = pending.firstIndex(of: 0x0A) {
                            if let value = try parse(Data(pending[..<newline])) { return value }
                            pending.removeSubrange(...newline)
                        }
                        guard pending.count <= 1_048_576 else { throw QuotaError.invalidResponse }
                    }
                    try Task.checkCancellation()
                    if !pending.isEmpty, let value = try parse(pending) { return value }
                    throw QuotaError.invalidResponse
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw QuotaError.timeout
                }
                defer { group.cancelAll() }
                guard let value = try await group.next() else { throw QuotaError.invalidResponse }
                return value
            }
            result = .success(value)
        } catch {
            result = .failure(error)
        }

        try? stdin?.fileHandleForWriting.close()
        outputContinuation.finish()
        reader.readabilityHandler = nil
        let target = ownsProcessGroup ? -pid : pid
        func isAlive() -> Bool {
            ownsProcessGroup ? kill(target, 0) == 0 : process.isRunning
        }
        if case .success = result, isAlive() {
            // Give a successful CLI a short chance to exit on its own or after stdin closes.
            try? await Task.sleep(for: .milliseconds(200))
        }
        if isAlive() {
            kill(target, SIGTERM)
            try? await Task.sleep(for: .milliseconds(500))
            if isAlive() { kill(target, SIGKILL) }
        }
        // Even on caller cancellation, wait for Foundation to reap the direct child.
        await Task.detached {
            var iterator = terminated.makeAsyncIterator()
            _ = await iterator.next()
        }.value
        if let stderrReader = stderr?.fileHandleForReading, let stderrBuffer {
            stderrReader.readabilityHandler = nil
            let fd = stderrReader.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
            var tail = [UInt8](repeating: 0, count: 4096)
            for _ in 0..<8 {
                let count = tail.withUnsafeMutableBytes { bytes in
                    Darwin.read(fd, bytes.baseAddress, bytes.count)
                }
                if count > 0 {
                    tail.withUnsafeBytes { raw in
                        stderrBuffer.append(UnsafeRawBufferPointer(rebasing: raw.prefix(count)))
                    }
                } else {
                    break
                }
            }
            if case .failure(QuotaError.invalidResponse) = result,
               let classified = classifyFailure?(stderrBuffer.text) {
                result = .failure(classified)
            }
        }
        try Task.checkCancellation()
        return try result.get()
    }
}
