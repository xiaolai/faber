import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Target lifecycle daemon RPCs (runtime.capabilities & target.provision)")
struct TargetLifecycleRPCTests {
    @Test("runtime.capabilities returns all platforms from SQLiteLedger without side effects")
    func runtimeCapabilitiesRPC() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-cap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))

        struct Envelope: Decodable {
            let capabilities: [String: DaemonRuntimeCapability]
        }

        let initial = try router.handle("runtime.capabilities", .object([:])).decode(Envelope.self)
        #expect(initial.capabilities.count == FaberPlatform.allCases.count)
        for platform in FaberPlatform.allCases {
            #expect(initial.capabilities[platform.rawValue]?.status == "UNKNOWN")
        }

        let verifiedMac = RuntimeCapability(
            platform: .macos,
            fingerprint: String(repeating: "a", count: 64),
            checkedAt: "2026-12-18T22:00:00Z",
            status: "VERIFIED",
            passed: ["clone", "boot", "screenCaptureKit"],
            quarantined: [],
            remediation: nil
        )
        let incompatibleAndroid = RuntimeCapability(
            platform: .android,
            fingerprint: String(repeating: "b", count: 64),
            checkedAt: "2026-12-18T22:01:00Z",
            status: "INCOMPATIBLE",
            passed: [],
            quarantined: ["scrcpy"],
            remediation: "Install scrcpy via faber target provision android."
        )
        try router.ledger.saveRuntimeCapability(verifiedMac)
        try router.ledger.saveRuntimeCapability(incompatibleAndroid)

        let updated = try router.handle("runtime.capabilities", .object([:])).decode(Envelope.self)
        #expect(updated.capabilities["macos"]?.status == "VERIFIED")
        #expect(updated.capabilities["macos"]?.checkedAt == "2026-12-18T22:00:00Z")
        #expect(updated.capabilities["macos"]?.quarantined.isEmpty == true)
        #expect(updated.capabilities["android"]?.status == "INCOMPATIBLE")
        #expect(updated.capabilities["android"]?.quarantined == ["scrcpy"])
        #expect(updated.capabilities["android"]?.remediation == "Install scrcpy via faber target provision android.")
        #expect(updated.capabilities["web"]?.status == "UNKNOWN")
    }

    @Test("target.provision dry-run returns a TargetProvisionReceipt and validates platform")
    func targetProvisionRPC() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-prov-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))

        let receipt = try router.handle("target.provision", .object([
            "platform": .string("web"),
            "dryRun": .bool(true),
        ])).decode(TargetProvisionReceipt.self)

        #expect(receipt.ok == true)
        #expect(receipt.status == "planned")
        #expect(receipt.platform == "web")
        #expect(!receipt.steps.isEmpty)

        #expect(throws: JSONRPCError.self) {
            _ = try router.handle("target.provision", .object([
                "platform": .string("   "),
                "dryRun": .bool(true),
            ]))
        }
    }

    @Test("Bug #8: target.snapshot on lan_ssh macOS/Windows fails honestly without demanding local hypervisors")
    func targetSnapshotOnRemoteSSHDoesNotDemandLocalHypervisor() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        final class RecordingExecutor: RuntimeCommandExecutor {
            let executedSpecs = Mutex<[RuntimeCommandSpec]>([])
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                executedSpecs.withLock { $0.append(spec) }
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "unexpected command")
            }
        }
        let paths = DaemonPaths(rootURL: root)
        let recorder = RecordingExecutor()
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: recorder, vmRootDirectory: root))
        let router = try DaemonRouter(paths: paths, runtime: runtime)
        let manager = LiveSessionManager(sessionsFileURL: paths.liveSessionsURL)

        for platform in [FaberPlatform.macos, .windows] {
            try router.ledger.saveRuntimeCapability(RuntimeCapability(
                platform: platform,
                fingerprint: String(repeating: "a", count: 64),
                checkedAt: "2026-12-25T00:00:00Z",
                status: "INCOMPATIBLE",
                passed: [],
                quarantined: ["verifiedStop"],
                remediation: "local hypervisor incompatible"
            ))
            let livePlatform = try #require(LivePlatform(rawValue: platform.rawValue))
            let session = try router.ledger.startSession(targetId: "\(platform.rawValue)-remote", platform: platform, device: "remote-desktop")
            let live = LiveSession(
                sessionId: session.session,
                platform: livePlatform,
                device: "remote-desktop",
                posture: .desktop,
                host: "studio-runner",
                status: "running",
                startedAt: "2026-12-25T00:00:00Z",
                metadata: [:]
            )
            try manager.sessionStore.mutateSessions { $0 + [live] }

            do {
                _ = try router.handle("target.snapshot", .object(["session": .string(session.session)]))
                Issue.record("Expected remote SSH checkpoint refusal for \(platform.rawValue)")
            } catch let error as JSONRPCError {
                #expect(error.code == -32003)
                #expect(error.message.contains("VM checkpoints (`target snapshot`) are only supported on local VMs."))
                #expect(error.message.contains("studio-runner"))
                #expect(error.message.contains("faber inspect"))
                #expect(!error.message.contains("tart"))
                #expect(!error.message.contains("qemuHVF"))
                #expect(!error.message.contains("verifiedStop"))
            }
        }
        let commands = recorder.executedSpecs.withLock { $0 }
        #expect(!commands.contains { $0.executable.contains("tart") || $0.executable.contains("qemu") })
    }

    @Test("Bug #8: suspended local VM stays classified as local even if machines.json switches to lan_ssh")
    func suspendedLocalVMIgnoresLaterLanSSHSwitch() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-susp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        final class RecordingExecutor: RuntimeCommandExecutor {
            let executedSpecs = Mutex<[RuntimeCommandSpec]>([])
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                executedSpecs.withLock { $0.append(spec) }
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "mock tart unavailable")
            }
        }
        let paths = DaemonPaths(rootURL: root)
        let mockExecutor = RecordingExecutor()
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: mockExecutor, vmRootDirectory: root))
        let governor = ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in 100 << 30 })
        let router = try DaemonRouter(paths: paths, runtime: runtime, governor: governor)
        let manager = LiveSessionManager(sessionsFileURL: paths.liveSessionsURL)

        let macRAM = ResourceGovernor.Reservation(platform: .macos).ramBytes
        let session = try router.ledger.startSession(
            targetId: "mac-local",
            platform: .macos,
            device: "faber-macos",
            ramReservedBytes: macRAM
        )
        try router.ledger.confirmSuspension(session.session)
        try governor.admit(.init(platform: .macos, guestRAMBytes: macRAM), id: session.session, at: root)
        governor.markSuspended(session.session)
        let suspended = LiveSession(
            sessionId: session.session,
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "local",
            status: "suspended",
            startedAt: "2026-12-25T00:00:00Z",
            metadata: ["vmName": "faber-macos"]
        )
        try manager.sessionStore.mutateSessions { $0 + [suspended] }

        // Switch machines.json to lan_ssh after suspension only when isolated inside the fixture root.
        let rootPath = root.standardizedFileURL.path
        let cfgPath = paths.machinesConfigURL.standardizedFileURL.path
        guard cfgPath == rootPath || cfgPath.hasPrefix(rootPath + "/") else {
            Issue.record("machinesConfigURL \(cfgPath) escaped fixture root \(rootPath)")
            return
        }
        let machinesDir = paths.machinesConfigURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: machinesDir, withIntermediateDirectories: true)
        let json = """
        {"schemaVersion":1,"machines":[{"id":"m2","name":"m2","kind":"lan_ssh","platforms":["macos"],"host":"macmini-002","transport":"ssh","warmHelperInstalled":false,"enabled":true}],"platforms":{"macos":{"activeMode":"lan_ssh","selectedMachineId":"m2"}}}
        """
        try Data(json.utf8).write(to: paths.machinesConfigURL)

        do {
            _ = try router.handle("target.resume", .object(["session": .string(session.session)]))
            Issue.record("Expected local resume failure from mock tart executor")
        } catch let error as JSONRPCError {
            #expect(error.message == "Resume was not confirmed. RAM remains reserved until a verified stop.")
            #expect(!error.message.contains("only supported on local VMs"))
            #expect(!error.message.contains("macmini-002"))
        }
        let recorded = mockExecutor.executedSpecs.withLock { $0 }
        #expect(recorded.contains { $0.executable == "tart" })
        #expect(!recorded.contains { $0.executable.hasSuffix("ssh") })
    }

    @Test("Stopped Lima reuse coordinates admission and retry through a real shared GuestScheduler")
    func stoppedLimaReuseUsesRealGuestScheduler() throws {
        let vmRoot = FileManager.default.temporaryDirectory.appendingPathComponent("faber-gs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: vmRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vmRoot) }
        let paths = DaemonPaths(rootURL: vmRoot)
        let governor = ResourceGovernor(physicalRAM: 32 << 30, capacity: { _ in 100 << 30 })
        let scheduler = try GuestScheduler.sharedPersistentScheduler(paths: paths, governor: governor, volumeURL: vmRoot)

        let stoppedJSON = #"[{"name":"faber-linux","status":"Stopped","vmType":"qemu","memory":4294967296}]"#
        let runningJSON = #"[{"name":"faber-linux","status":"Running","vmType":"qemu","memory":4294967296}]"#
        final class LimaExec: RuntimeCommandExecutor {
            let stoppedJSON: String
            let runningJSON: String
            let failOnce = Mutex(true)
            let isRunning = Mutex(false)
            init(stopped: String, running: String) {
                self.stoppedJSON = stopped
                self.runningJSON = running
            }
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                if spec.executable == "limactl", spec.arguments.first == "list" {
                    let payload = isRunning.withLock { $0 } ? runningJSON : stoppedJSON
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: payload)
                }
                if spec.executable == "limactl", spec.arguments.first == "start" {
                    if failOnce.withLock({ let f = $0; $0 = false; return f }) {
                        return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "transient start error")
                    }
                    isRunning.withLock { $0 = true }
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
                }
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "")
            }
        }
        let exec = LimaExec(stopped: stoppedJSON, running: runningJSON)
        var provisioner = TargetProvisioner(
            executor: exec,
            vmRoot: vmRoot,
            availableBytes: { .max },
            governor: governor,
            reservationCoordinator: scheduler
        )
        provisioner.sourceRoot = nil

        // Competing reservation leaves insufficient RAM -> refused by real GuestScheduler.
        let competingRAM = max(UInt64(1 << 30), governor.ceilingBytes - ResourceGovernor.baselineBytes - (4 << 30))
        guard case .admitted(let competitor) = try scheduler.submit(GuestJobRequest(
            host: "local", guest: "vm:macos:faber-macos", platform: .macos, workloadKind: .vmGuest,
            jobId: "comp", hostGuestRAMBytes: competingRAM, requiresExclusiveForeground: true, standaloneHostPlatform: false
        ), at: vmRoot) else {
            Issue.record("Expected competing reservation admission")
            return
        }
        let refused = provisioner.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(refused.status == "failed")
        _ = try scheduler.confirmExit(leaseId: competitor.leaseId, verified: true, releaseHostIfIdle: true)

        // First start fails with VM still Stopped -> reservation settles cleanly so retry succeeds.
        let failedStart = provisioner.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(failedStart.status == "failed")
        #expect(try scheduler.store.activeRecords().isEmpty)

        let retried = provisioner.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(retried.status == "provisioned")

        // Same-guest contention: competing startup lease on vm:linux:faber-linux MUST survive refused provision.
        let contendedRoot = FileManager.default.temporaryDirectory.appendingPathComponent("faber-gs2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: contendedRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: contendedRoot) }
        let g2 = ResourceGovernor(physicalRAM: 32 << 30, capacity: { _ in 100 << 30 })
        let s2 = try GuestScheduler.sharedPersistentScheduler(paths: DaemonPaths(rootURL: contendedRoot), governor: g2, volumeURL: contendedRoot)
        let stayStoppedExec = LimaExec(stopped: stoppedJSON, running: stoppedJSON)
        var p2 = TargetProvisioner(executor: stayStoppedExec, vmRoot: contendedRoot, availableBytes: { .max }, governor: g2, reservationCoordinator: s2)
        p2.sourceRoot = nil
        guard case .admitted(let sameGuestLease) = try s2.submit(GuestJobRequest(
            host: "local", guest: "vm:linux:faber-linux", platform: .linux, workloadKind: .vmGuest,
            jobId: "other-caller", hostGuestRAMBytes: 4 << 30, requiresExclusiveForeground: true, standaloneHostPlatform: false
        ), at: contendedRoot) else {
            Issue.record("Expected same-guest lease admission")
            return
        }
        let ramBeforeRefusal = g2.usage.reservedBytes
        let denied = p2.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(denied.status == "failed")
        #expect(try s2.store.activeRecords().contains { $0.leaseId == sameGuestLease.leaseId })
        #expect(g2.usage.reservedBytes == ramBeforeRefusal)

        // limactl start exits 0 while inventory remains Stopped: BOTH durable guest instance AND RAM charge MUST be released.
        _ = try s2.confirmExit(leaseId: sameGuestLease.leaseId, verified: true, releaseHostIfIdle: true)
        stayStoppedExec.failOnce.withLock { $0 = false }
        let stillStopped = p2.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(stillStopped.status == "failed")
        #expect(try s2.store.activeRecords().isEmpty)
        #expect(try s2.store.activeGuestInstances().isEmpty)
        #expect(g2.usage.reservedBytes == ResourceGovernor.baselineBytes)

        // Delayed cleanup from settled startup lease A MUST NOT release newer startup lease B's running guest instance.
        let leaseA = try s2.reserveVMStart(platform: .linux, guestId: "vm:linux:faber-linux", hostGuestRAMBytes: 4 << 30, at: contendedRoot)
        try s2.confirmVMStarted(leaseId: leaseA, guestId: "vm:linux:faber-linux", configuredRAMBytes: 4 << 30, processId: nil, processIdentity: "id#\(leaseA)")
        _ = try s2.store.updateGuestInstanceState(host: "local", guest: "vm:linux:faber-linux", state: .running, processIdentity: "id#leaseB")
        try s2.confirmVMStopped(leaseId: leaseA, platform: .linux, guestId: "vm:linux:faber-linux", verified: true, expectedProcessIdentity: "id#\(leaseA)")
        #expect(try s2.store.activeGuestInstances().contains { $0.guest == "vm:linux:faber-linux" && $0.processIdentity == "id#leaseB" })
        #expect(g2.usage.reservedBytes > ResourceGovernor.baselineBytes)

        // Governor-only mode (no coordinator): failed limactl start with Stopped inventory cleans up workload for retry.
        let gOnly = ResourceGovernor(physicalRAM: 32 << 30, capacity: { _ in 100 << 30 })
        let govExec = LimaExec(stopped: stoppedJSON, running: runningJSON)
        var pGov = TargetProvisioner(executor: govExec, vmRoot: contendedRoot, availableBytes: { .max }, governor: gOnly, reservationCoordinator: nil)
        pGov.sourceRoot = nil
        let govFailed = pGov.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(govFailed.status == "failed")
        #expect(gOnly.usage.reservedBytes == ResourceGovernor.baselineBytes)
        let govRetry = pGov.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(govRetry.status == "provisioned")
    }
}
