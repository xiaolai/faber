import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation
import FaberRust

/// Build once per stable edit, even when the compiler rejects it. A subsequent
/// change retries automatically. The first sample only establishes a baseline.
struct LinuxSourceStamp {
    private var applied: Int?
    private var pending: Int?

    mutating func changed(_ next: Int) -> Bool {
        switch faber_linux_stamp_v1(applied != nil, applied == next, pending == next) {
        case 1: pending = next
        case 2:
            pending = nil
            applied = next
            return true
        default:
            pending = nil
            applied = next
        }
        return false
    }

    static func signature(root: URL, desktop: LinuxDesktop) throws -> Int {
        var hash = Hasher()
        for file in try LinuxDesktopEvidence.sources(for: root, desktop: desktop) {
            let attributes = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            hash.combine(file.path)
            hash.combine(attributes.contentModificationDate)
            hash.combine(attributes.fileSize)
        }
        return hash.finalize()
    }
}

final class LinuxSourceWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "faber.linux.watch", qos: .utility)
    private let stateLock = NSLock()
    private var timer: DispatchSourceTimer?
    private let router: DaemonRouter
    // Confined to `queue`. A session never has two builds in flight.
    private var stamps: [String: LinuxSourceStamp] = [:]
    private var unavailable = Set<String>()

    init(router: DaemonRouter) {
        self.router = router
        if let sessions = try? router.ledger.sessions(platform: .linux), !sessions.isEmpty {
            wake()
        }
    }

    deinit {
        goDormant()
    }

    var isActive: Bool {
        stateLock.withLock { timer != nil }
    }

    func wake() {
        stateLock.withLock {
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.setEventHandler { [weak self] in self?.poll() }
            source.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
            source.activate()
            timer = source
        }
    }

    private func goDormant() {
        let existing: DispatchSourceTimer? = stateLock.withLock {
            let current = timer
            timer = nil
            return current
        }
        existing?.cancel()
    }

    private func poll() {
        guard let runtime = router.runtime as? RuntimeSessions, let sessions = try? router.ledger.sessions(platform: .linux) else { return }
        if sessions.isEmpty {
            stamps.removeAll()
            unavailable.removeAll()
            router.linuxRefreshErrors.withLock { errors in
                if !errors.isEmpty { errors.removeAll() }
            }
            goDormant()
            return
        }
        let active = Set(sessions.map(\.session))
        stamps = stamps.filter { active.contains($0.key) }
        unavailable.formIntersection(active)
        router.linuxRefreshErrors.withLock { errors in
            if !errors.isEmpty { errors = errors.filter { active.contains($0.key) } }
        }
        for session in sessions {
            let desktop = LinuxDesktop.allCases.first { $0.defaultDevice == session.device }
            guard let live = try? runtime.nativeGuest(session),
                  faber_observe_linux_watch_v1(active.contains(session.session), session.manifestPath != nil, desktop != nil,
                    live.metadata["linuxDesktop"] == desktop?.rawValue),
                  let desktop, let path = session.manifestPath else { continue }
            let id = session.session
            let root = URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent()
            let signature = try? LinuxSourceStamp.signature(root: root, desktop: desktop)
            do {
                guard let value = signature else { throw JSONRPCError.offline("Missing Linux build inputs.") }
                let resumed = unavailable.remove(id) != nil
                guard faber_linux_refresh_v1(stamps[id, default: LinuxSourceStamp()].changed(value), resumed, false, false) == 1 else { continue }
                _ = try router.applyTarget(["session": .string(id)], session: id, rebuildLinux: true)
                router.linuxRefreshErrors.withLock { $0[id] = nil }
            } catch {
                if signature == nil, faber_linux_refresh_v1(false, false, true, !unavailable.insert(id).inserted) == 0 { continue }
                router.linuxRefreshErrors.withLock {
                    $0[id] = signature == nil ? "Missing Linux build inputs." : "Preview refresh failed. Check the guest build log."
                }
                FaberErrorLog.log(level: .error, source: .daemon, component: "linux.preview",
                    message: "\(desktop.title) refresh failed. Check the guest build log and reopen if the process changed.",
                    directory: router.paths.logsURL)
            }
        }
    }
}
