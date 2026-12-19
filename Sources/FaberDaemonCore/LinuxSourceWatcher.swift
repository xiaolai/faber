#if !FABER_APP_STORE
import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation

/// Build once per stable edit, even when the compiler rejects it. A subsequent
/// change retries automatically. The first sample only establishes a baseline.
struct LinuxSourceStamp {
    private var applied: Int?
    private var pending: Int?

    mutating func changed(_ next: Int) -> Bool {
        if applied == nil { applied = next }
        guard applied != next else { pending = nil; return false }
        guard pending == next else { pending = next; return false }
        pending = nil
        applied = next
        return true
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
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "faber.linux.watch", qos: .utility))
    private let router: DaemonRouter
    // Confined to the serial timer queue. A session never has two builds in flight.
    private var stamps: [String: LinuxSourceStamp] = [:]
    private var unavailable = Set<String>()

    init(router: DaemonRouter) {
        self.router = router
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        timer.activate()
    }

    deinit { timer.cancel() }

    private func poll() {
        guard let runtime = router.runtime as? RuntimeSessions, let sessions = try? router.ledger.sessions(platform: .linux) else { return }
        let active = Set(sessions.map(\.session))
        stamps = stamps.filter { active.contains($0.key) }
        unavailable.formIntersection(active)
        router.linuxRefreshErrors.withLock { errors in
            if !errors.isEmpty { errors = errors.filter { active.contains($0.key) } }
        }
        for session in sessions {
            guard let desktop = LinuxDesktop.allCases.first(where: { $0.defaultDevice == session.device }),
                  let path = session.manifestPath,
                  let live = try? runtime.nativeGuest(session), live.metadata["linuxDesktop"] == desktop.rawValue else { continue }
            let id = session.session
            let root = URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent()
            let signature = try? LinuxSourceStamp.signature(root: root, desktop: desktop)
            do {
                guard let value = signature else { throw JSONRPCError.offline("Missing Linux build inputs.") }
                let resumed = unavailable.remove(id) != nil
                guard stamps[id, default: LinuxSourceStamp()].changed(value) || resumed else { continue }
                _ = try router.applyTarget(["session": .string(id)], session: id, rebuildLinux: true)
                router.linuxRefreshErrors.withLock { $0[id] = nil }
            } catch {
                if signature == nil, !unavailable.insert(id).inserted { continue }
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
#endif
