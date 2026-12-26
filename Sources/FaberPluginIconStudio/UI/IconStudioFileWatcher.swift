import FaberIconCore
import Darwin
import Foundation

/// Parent-directory + `Assets/` `DispatchSource` watcher surviving atomic renames (`rename(2)`),
/// with 150 ms coalescing debounce and a 1.5 s fallback stat poll.
final class IconStudioFileWatcher: @unchecked Sendable {
    struct Target: Equatable, Sendable {
        let directory: URL
        let manifestName: String?
        let isStandalone: Bool
        let singleFileURL: URL?
        let activeIconID: String?
    }

    private let queue = DispatchQueue(label: "review.faber.icon-studio.watcher", qos: .utility)
    private let queueKey = DispatchSpecificKey<Void>()
    private let onChange: @MainActor (Target) -> Void
    private let debounceInterval: TimeInterval
    private let fallbackPollInterval: TimeInterval

    private var target: Target?
    private var parentFD: Int32 = -1
    private var parentSource: DispatchSourceFileSystemObject?
    private var assetsFD: Int32 = -1
    private var assetsSource: DispatchSourceFileSystemObject?
    private var assetsInode: ino_t = 0
    private var fallbackTimer: DispatchSourceTimer?
    private var debounceWorkItem: DispatchWorkItem?
    private var lastStatFingerprint: String?

    init(
        debounceInterval: TimeInterval = 0.15,
        fallbackPollInterval: TimeInterval = 1.5,
        onChange: @escaping @MainActor (Target) -> Void
    ) {
        self.debounceInterval = debounceInterval
        self.fallbackPollInterval = fallbackPollInterval
        self.onChange = onChange
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            target = nil
            tearDownLocked()
        } else {
            queue.sync {
                target = nil
                tearDownLocked()
            }
        }
    }

    func updateTarget(_ newTarget: Target?) {
        let apply = {
            if self.target == newTarget { return }
            self.tearDownLocked()
            self.target = newTarget
            guard let newTarget else { return }
            self.lastStatFingerprint = Self.statFingerprint(for: newTarget)
            self.armParentLocked(for: newTarget)
            self.armAssetsLocked(for: newTarget)
            self.armFallbackTimerLocked(for: newTarget)
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            apply()
        } else {
            queue.sync(execute: apply)
        }
    }

    func stop() {
        let apply = {
            self.target = nil
            self.tearDownLocked()
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            apply()
        } else {
            queue.sync(execute: apply)
        }
    }

    private func tearDownLocked() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        fallbackTimer?.cancel()
        fallbackTimer = nil
        parentSource?.cancel()
        parentSource = nil
        parentFD = -1
        assetsSource?.cancel()
        assetsSource = nil
        assetsFD = -1
        assetsInode = 0
        lastStatFingerprint = nil
    }

    private func armParentLocked(for target: Target) {
        let dirPath = Self.resolvedPath(target.directory.path)
        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }
        parentFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self, let current = self.target, current == target else { return }
            self.rearmAssetsIfNeededLocked(for: current)
            self.scheduleNotifyLocked(for: current)
        }
        source.setCancelHandler {
            close(fd)
        }
        parentSource = source
        source.resume()
    }

    private func armAssetsLocked(for target: Target) {
        guard target.manifestName != nil else { return }
        let assetsPath = Self.resolvedPath(target.directory.appendingPathComponent("Assets").path)
        var st = stat()
        guard lstat(assetsPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return }
        let fd = open(assetsPath, O_EVTONLY)
        guard fd >= 0 else { return }
        assetsFD = fd
        assetsInode = st.st_ino
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self, let current = self.target, current == target else { return }
            self.scheduleNotifyLocked(for: current)
        }
        source.setCancelHandler {
            close(fd)
        }
        assetsSource = source
        source.resume()
    }

    private func rearmAssetsIfNeededLocked(for target: Target) {
        guard target.manifestName != nil else { return }
        let assetsPath = Self.resolvedPath(target.directory.appendingPathComponent("Assets").path)
        var st = stat()
        let existsDir = lstat(assetsPath, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
        if !existsDir {
            assetsSource?.cancel()
            assetsSource = nil
            assetsFD = -1
            assetsInode = 0
            return
        }
        if assetsSource == nil || st.st_ino != assetsInode {
            assetsSource?.cancel()
            assetsSource = nil
            assetsFD = -1
            assetsInode = 0
            armAssetsLocked(for: target)
        }
    }

    private func armFallbackTimerLocked(for target: Target) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let intervalMs = max(200, Int((fallbackPollInterval * 1000).rounded()))
        timer.schedule(deadline: .now() + .milliseconds(intervalMs), repeating: .milliseconds(intervalMs))
        timer.setEventHandler { [weak self] in
            guard let self, let current = self.target, current == target else { return }
            if self.parentSource == nil {
                self.armParentLocked(for: current)
            }
            self.rearmAssetsIfNeededLocked(for: current)
            let fingerprint = Self.statFingerprint(for: current)
            if fingerprint != self.lastStatFingerprint {
                self.lastStatFingerprint = fingerprint
                self.scheduleNotifyLocked(for: current)
            }
        }
        fallbackTimer = timer
        timer.resume()
    }

    private func scheduleNotifyLocked(for target: Target) {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let current = self.target, current == target else { return }
            self.lastStatFingerprint = Self.statFingerprint(for: current)
            let callback = self.onChange
            Task { @MainActor in
                callback(current)
            }
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    private static func resolvedPath(_ path: String) -> String {
        guard let ptr = realpath(path, nil) else { return path }
        defer { free(ptr) }
        return String(cString: ptr)
    }

    private static func statFingerprint(for target: Target) -> String {
        func sig(_ path: String) -> String {
            var st = stat()
            guard lstat(path, &st) == 0 else { return "missing" }
            return "\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
        }
        if let singleFile = target.singleFileURL {
            return "file|\(sig(singleFile.path))"
        }
        guard let manifestName = target.manifestName else { return "none" }
        let manifestPath = target.directory.appendingPathComponent(manifestName).path
        let assetsDir = target.directory.appendingPathComponent("Assets")
        var parts = [sig(manifestPath), sig(assetsDir.path)]
        if let names = try? FileManager.default.contentsOfDirectory(atPath: assetsDir.path).filter({ !$0.hasPrefix(".") }).sorted() {
            for name in names {
                parts.append("\(name)=\(sig(assetsDir.appendingPathComponent(name).path))")
            }
        }
        return parts.joined(separator: "|")
    }
}
