#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Wave 1A DaemonCore P1 Regressions")
struct Wave1ADaemonRegressionTests {
    private struct StubExecutor: RuntimeCommandExecutor {
        let handler: @Sendable (RuntimeCommandSpec) -> RuntimeCommandOutput
        func execute(_ command: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            handler(command)
        }
    }

    @Test("Defect 2: Dedicated formal browser stop releases standalone host reservation")
    func dedicatedBrowserStopReleasesStandaloneHost() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try GuestReservationStore(url: root.appendingPathComponent("reservations.sqlite"))
        let governor = ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in .max })
        let scheduler = GuestScheduler(governor: governor, store: store, volumeURL: root)

        let request = GuestJobRequest(
            host: "local",
            guest: "web:dedicated:chrome",
            platform: .web,
            workloadKind: .browserChrome,
            jobId: "browser-formal-1",
            standaloneHostPlatform: true
        )
        guard case .admitted(let lease) = try scheduler.submit(request) else {
            Issue.record("Expected standalone browser admission")
            return
        }
        _ = try scheduler.confirmLaunched(leaseId: lease.leaseId, processId: nil, processIdentity: "session-web-1")
        #expect(try store.guestInstance(host: "local", guest: "web:dedicated:chrome")?.state == .running)

        try scheduler.confirmSessionExit(leaseId: lease.leaseId, releaseHost: true)
        #expect(try store.guestInstance(host: "local", guest: "web:dedicated:chrome")?.state == .released)
        #expect(governor.usage.reservedBytes == ResourceGovernor.baselineBytes)
    }

    @Test("Defect 2: Browser rollback and pre-launch refusal preserve warm .running VM")
    func recordStartFailurePreservesWarmRunningVM() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try GuestReservationStore(url: root.appendingPathComponent("reservations.sqlite"))
        let governor = ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in .max })
        let scheduler = GuestScheduler(governor: governor, store: store, volumeURL: root)

        let guestName = "faber-macos-warm"
        let warmReq = GuestJobRequest(host: "local", guest: guestName, platform: .macos, workloadKind: .vmGuest, jobId: "vm-boot")
        guard case .admitted(let warmLease) = try scheduler.submit(warmReq) else {
            Issue.record("Expected warm VM admission")
            return
        }
        _ = try scheduler.confirmLaunched(leaseId: warmLease.leaseId, processId: nil, processIdentity: "vm-1")
        try scheduler.confirmExit(leaseId: warmLease.leaseId, verified: true, releaseHostIfIdle: false)
        #expect(try store.guestInstance(host: "local", guest: guestName)?.state == .running)

        // 1) Browser rollback path (confirmSessionExit releaseHost: true on shared macOS VM) keeps VM .running
        let browserReq = GuestJobRequest(
            host: "local", guest: guestName, platform: .web,
            workloadKind: .browserChrome, jobId: "browser-1", standaloneHostPlatform: false
        )
        guard case .admitted(let browserLease) = try scheduler.submit(browserReq) else {
            Issue.record("Expected browser admission on warm VM")
            return
        }
        try scheduler.confirmSessionExit(leaseId: browserLease.leaseId, releaseHost: true)
        #expect(try store.guestInstance(host: "local", guest: guestName)?.state == .running)

        // 2) Pre-launch refusal (.unavailable) on warm macOS VM keeps VM .running
        let preLaunchReq = GuestJobRequest(
            host: "local", guest: guestName, platform: .macos,
            workloadKind: .vmGuest, jobId: "vm-2"
        )
        guard case .admitted(let preLaunchLease) = try scheduler.submit(preLaunchReq) else {
            Issue.record("Expected second VM admission on warm VM")
            return
        }
        _ = scheduler.recordStartFailure(
            leaseId: preLaunchLease.leaseId,
            error: LiveRuntimeError.unavailable("pre-launch refusal")
        )
        #expect(try store.guestInstance(host: "local", guest: guestName)?.state == .running)
    }

    @Test("Defect 4: Windows qemu-rfb capture bypass respects thenInspect: true")
    func windowsQemuRfbBypassRespectsThenInspect() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = DaemonPaths(rootURL: root)
        let executor = StubExecutor { _ in .init(exitCode: 0) }
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: executor, vmRootDirectory: root))
        let router = try DaemonRouter(paths: paths, runtime: runtime, governor: .init(physicalRAM: 64 << 30, capacity: { _ in .max }))

        let failed = RuntimeCapability(
            platform: .windows,
            fingerprint: String(repeating: "a", count: 64),
            checkedAt: "2026-12-20",
            status: "INCOMPATIBLE",
            passed: [],
            quarantined: CanaryRequirements(.windows).all.sorted(),
            remediation: nil
        )
        try router.ledger.saveRuntimeCapability(failed)

        let live = LiveSession(
            sessionId: "win-rfb-1",
            platform: .windows,
            device: "faber-windows-11",
            posture: .desktop,
            host: "127.0.0.1:2222",
            status: "running",
            startedAt: "2026-12-20T00:00:00Z",
            metadata: ["transport": "qemu-rfb", "vmPID": "12345", "targetId": "windows"]
        )
        let session = Session(
            session: "win-rfb-1",
            targetId: "windows",
            platform: .windows,
            device: "faber-windows-11",
            posture: "desktop",
            captureKind: .continuousVideo,
            epoch: 1,
            status: "running",
            manifestPath: nil
        )
        try FileManager.default.createDirectory(at: root.appending(path: "state"), withIntermediateDirectories: true)
        try JSONEncoder().encode([live]).write(to: root.appending(path: "state/live-sessions.json"))

        // Capture without thenInspect bypasses SSH/UIA gate via qemu-rfb
        try router.requireCapability(.capture, for: session, thenInspect: false)
        // Capture WITH thenInspect must NOT bypass
        #expect(throws: JSONRPCError.self) {
            try router.requireCapability(.capture, for: session, thenInspect: true)
        }
    }

    @Test("Defect 5: External/BYO Linux hosts start preview producer and missing nativeGuest does not abort media.subscribe")
    func byoLinuxPreviewProducerAndPersistedSubscribe() throws {
        #expect(DaemonRouter.needsPreviewProducer(.linux, device: "byo-ubuntu", remote: true) == true)
        #expect(DaemonRouter.needsPreviewProducer(.linux, device: "byo-ubuntu", remote: false) == false)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = DaemonPaths(rootURL: root)
        let executor = StubExecutor { _ in .init(exitCode: 0) }
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: executor, vmRootDirectory: root))
        let router = try DaemonRouter(paths: paths, runtime: runtime, governor: .init(physicalRAM: 64 << 30, capacity: { _ in .max }))

        let session = try router.ledger.startSession(
            targetId: "linux",
            platform: .linux,
            device: "byo-ubuntu"
        )
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let frame = try DaemonRouter.previewFrame(NativeFrame(png: png, scale: 1.0, captureKind: .continuousVideo), session: session.session, epoch: session.epoch)
        try router.media.publish(frame)

        // nativeGuest is absent in memory, yet media.subscribe succeeds for the cached epoch-matched frame.
        let reply = try router.handle(
            "media.subscribe",
            .object(["session": .string(session.session), "binding": .string("token")])
        )
        if case .object(let obj) = reply {
            #expect(obj["streamToken"] != nil)
            #expect(obj["generation"] != nil)
        } else {
            Issue.record("Expected subscription object")
        }
    }

    @Test("Defect 6: LinuxPreview allows dev-prefixed managed VMs under dev profile and rejects under stable")
    func linuxPreviewAllowsDevPrefixedManagedVMInConsoleOnlyMode() throws {
        for desktop in LinuxDesktop.allCases {
            let devName = "dev-faber-linux-" + desktop.rawValue
            try FaberRuntimeProfile.$currentOverride.withValue(.dev) {
                let preview = try LinuxPreview(path: nil, targetId: "linux", device: devName, bundle: nil)
                #expect(preview == nil)
            }
            FaberRuntimeProfile.$currentOverride.withValue(.stable) {
                #expect(throws: JSONRPCError.self) {
                    _ = try LinuxPreview(path: nil, targetId: "linux", device: devName, bundle: nil)
                }
            }
        }
    }
}
#endif
