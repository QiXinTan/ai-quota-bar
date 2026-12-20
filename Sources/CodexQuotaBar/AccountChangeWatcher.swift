import Darwin
import Foundation

/// Event-driven, zero-polling file-system watcher that notices local account switches
/// across Codex, Claude, and Antigravity within ~1.2 seconds using cheap `stat()` fingerprinting.
final class AccountChangeWatcher {
    private struct FileFingerprint: Equatable {
        let exists: Bool
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: Int64
        let inode: UInt64

        static func capture(path: String) -> FileFingerprint {
            var st = stat()
            guard stat(path, &st) == 0 else {
                return FileFingerprint(exists: false, mtimeSec: 0, mtimeNsec: 0, size: 0, inode: 0)
            }
            return FileFingerprint(
                exists: true,
                mtimeSec: Int(st.st_mtimespec.tv_sec),
                mtimeNsec: Int(st.st_mtimespec.tv_nsec),
                size: Int64(st.st_size),
                inode: UInt64(st.st_ino)
            )
        }
    }

    private struct TargetFile {
        let provider: UsageProvider
        let path: String
        let watchParentDirectory: Bool
    }

    private let queue = DispatchQueue(label: "com.aiquotabar.app.account-watcher", qos: .utility)
    private let onChange: @Sendable (Set<UsageProvider>) -> Void
    private let targets: [TargetFile]

    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var fingerprints: [String: FileFingerprint] = [:]
    private var pendingDebounce: DispatchWorkItem?
    private var isStopped = false

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        onChange: @escaping @Sendable (Set<UsageProvider>) -> Void
    ) {
        self.onChange = onChange

        let codexHome: URL
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
            codexHome = URL(fileURLWithPath: env, isDirectory: true)
        } else {
            codexHome = home.appendingPathComponent(".codex", isDirectory: true)
        }

        targets = [
            TargetFile(
                provider: .codex,
                path: codexHome.appendingPathComponent("auth.json").path,
                watchParentDirectory: true
            ),
            TargetFile(
                provider: .claude,
                path: home.appendingPathComponent("Library/Application Support/Claude/config.json").path,
                watchParentDirectory: true
            ),
            TargetFile(
                provider: .claude,
                path: home.appendingPathComponent(".claude.json").path,
                watchParentDirectory: false
            ),
            TargetFile(
                provider: .agy,
                path: home.appendingPathComponent("Library/Application Support/Antigravity/app_storage.json").path,
                watchParentDirectory: true
            ),
            TargetFile(
                provider: .agy,
                path: home.appendingPathComponent(".gemini/antigravity-cli/cli.log").path,
                watchParentDirectory: true
            ),
        ]
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            for target in self.targets {
                self.fingerprints[target.path] = FileFingerprint.capture(path: target.path)
            }
            self.armWatchers()
        }
    }

    func stop() {
        queue.sync {
            isStopped = true
            pendingDebounce?.cancel()
            pendingDebounce = nil
            for source in sources.values {
                source.cancel()
            }
            sources.removeAll()
        }
    }

    deinit {
        if !sources.isEmpty {
            for source in sources.values {
                source.cancel()
            }
        }
    }

    private func armWatchers() {
        var watchPaths = Set<String>()
        for target in targets {
            let watchPath = target.watchParentDirectory
                ? URL(fileURLWithPath: target.path).deletingLastPathComponent().path
                : target.path
            watchPaths.insert(watchPath)
        }
        for path in watchPaths {
            guard sources[path] == nil else { continue }
            armSource(at: path)
        }
    }

    private func armSource(at path: String) {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self, !self.isStopped else { return }
            let flags = source?.data ?? []
            if flags.contains(.delete) || flags.contains(.rename) {
                self.sources.removeValue(forKey: path)?.cancel()
            }
            self.scheduleCheck()
        }
        source.setCancelHandler {
            close(fd)
        }
        sources[path] = source
        source.resume()
    }

    private func scheduleCheck() {
        pendingDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped else { return }
            self.pendingDebounce = nil
            // Re-arm any watcher whose watched file/directory was replaced atomically.
            self.armWatchers()

            var changedProviders = Set<UsageProvider>()
            for target in self.targets {
                let next = FileFingerprint.capture(path: target.path)
                let prev = self.fingerprints[target.path]
                if prev != next {
                    self.fingerprints[target.path] = next
                    changedProviders.insert(target.provider)
                }
            }
            if !changedProviders.isEmpty {
                self.onChange(changedProviders)
            }
        }
        pendingDebounce = work
        queue.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}
