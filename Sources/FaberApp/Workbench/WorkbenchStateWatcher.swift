import Darwin
import Foundation

/// Parent-directory `DispatchSource` watcher for `<dataDir>/workbench-state.json`.
/// Survives atomic rename swaps and initial file creation, with 75 ms debounce and 1.0 s fallback stat poll.
final class WorkbenchStateWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "review.faber.workbench.state-watcher", qos: .utility)
    private let stateURL: URL
    private let debounceInterval: TimeInterval
    private let fallbackPollInterval: TimeInterval
    private let onChange: @MainActor () -> Void

    private var parentFD: Int32 = -1
    private var parentSource: DispatchSourceFileSystemObject?
    private var fallbackTimer: DispatchSourceTimer?
    private var debounceWorkItem: DispatchWorkItem?
    private var lastSignature: String?
    private var started = false

    init(
        stateURL: URL,
        debounceInterval: TimeInterval = 0.075,
        fallbackPollInterval: TimeInterval = 1.0,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.stateURL = stateURL
        self.debounceInterval = debounceInterval
        self.fallbackPollInterval = fallbackPollInterval
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    func start() {
        queue.sync {
            guard !started else { return }
            started = true
            lastSignature = Self.statSignature(for: stateURL)
            armParentLocked()
            armFallbackTimerLocked()
        }
    }

    func stop() {
        queue.sync {
            started = false
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            fallbackTimer?.cancel()
            fallbackTimer = nil
            parentSource?.cancel()
            parentSource = nil
            parentFD = -1
            lastSignature = nil
        }
    }

    private func armParentLocked() {
        let dirPath = Self.resolvedPath(stateURL.deletingLastPathComponent().path)
        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }
        parentFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self, self.started else { return }
            self.scheduleNotifyLocked()
        }
        source.setCancelHandler {
            close(fd)
        }
        parentSource = source
        source.resume()
    }

    private func armFallbackTimerLocked() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let intervalMs = max(150, Int((fallbackPollInterval * 1000).rounded()))
        timer.schedule(deadline: .now() + .milliseconds(intervalMs), repeating: .milliseconds(intervalMs))
        timer.setEventHandler { [weak self] in
            guard let self, self.started else { return }
            if self.parentSource == nil {
                self.armParentLocked()
            }
            let sig = Self.statSignature(for: self.stateURL)
            if sig != self.lastSignature {
                self.lastSignature = sig
                self.scheduleNotifyLocked()
            }
        }
        fallbackTimer = timer
        timer.resume()
    }

    private func scheduleNotifyLocked() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.started else { return }
            self.lastSignature = Self.statSignature(for: self.stateURL)
            let callback = self.onChange
            Task { @MainActor in
                callback()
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

    private static func statSignature(for url: URL) -> String {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return "missing" }
        return "\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
    }
}
