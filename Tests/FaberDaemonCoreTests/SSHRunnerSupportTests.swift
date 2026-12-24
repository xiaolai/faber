import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("SSH runner support for macOS and Windows")
struct SSHRunnerSupportTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("faber-ssh-runner-tests-\(UUID().uuidString)")

    private func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    private func writeSiblingRunners(in directory: URL, macHost: String? = nil, winHost: String? = nil) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var runners: [String: [String: Any]] = [:]
        if let macHost {
            runners["macos"] = [
                "transport": "ssh",
                "host": macHost,
                "enabled": true,
            ]
        }
        if let winHost {
            runners["windows"] = [
                "transport": "ssh",
                "host": winHost,
                "enabled": true,
            ]
        }
        let doc: [String: Any] = [
            "schemaVersion": "1.0",
            "runners": runners,
        ]
        let data = try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent("runners.json"), options: .atomic)
    }

    @Test func liveSessionManagerUsesExplicitRunnersConfigAndFallsBackToDefaultWhenAbsent() throws {
        defer { cleanup() }
        let withRunnersDir = root.appendingPathComponent("with-runners")
        try writeSiblingRunners(
            in: withRunnersDir,
            macHost: "mac-sibling.example.com",
            winHost: "win-sibling.example.com"
        )
        let explicitSessions = withRunnersDir.appendingPathComponent("live-sessions.json")
        let explicitRunners = withRunnersDir.appendingPathComponent("runners.json")
        let explicitManager = LiveSessionManager(sessionsFileURL: explicitSessions, runnersConfigURL: explicitRunners)
        #expect(try explicitManager.runnerRegistry.resolvedHost(for: .macos, explicitHost: nil) == "mac-sibling.example.com")
        #expect(try explicitManager.runnerRegistry.resolvedHost(for: .windows, explicitHost: nil) == "win-sibling.example.com")
        #expect(explicitManager.runnerRegistry.configURL == explicitRunners.standardizedFileURL)

        let withoutRunnersDir = root.appendingPathComponent("without-runners")
        try FileManager.default.createDirectory(at: withoutRunnersDir, withIntermediateDirectories: true)
        let fallbackSessions = withoutRunnersDir.appendingPathComponent("live-sessions.json")
        let fallbackManager = LiveSessionManager(sessionsFileURL: fallbackSessions)
        let expectedDefaultURL = FaberPaths.envRunnersConfigURL?.standardizedFileURL
            ?? (MachinesRegistry.usesMachinesStoreForDefaultRunnersPath()
                ? MachinesRegistry.defaultConfigURL.standardizedFileURL
                : RunnerProfileRegistry.defaultConfigURL.standardizedFileURL)
        #expect(fallbackManager.runnerRegistry.configURL == expectedDefaultURL)
    }

    @Test func admissionPinsRunnerUntilLaunchAndRejectsDamagedConfiguration() throws {
        defer { cleanup() }
        let paths = DaemonPaths(rootURL: root)
        let directory = paths.runnersConfigURL.deletingLastPathComponent()
        try writeSiblingRunners(in: directory, macHost: "first.example.com", winHost: "win.example.com")
        let sessions = RuntimeSessions(paths: paths)
        let pinned = try sessions.pinnedForStart()
        try writeSiblingRunners(in: directory, macHost: "second.example.com", winHost: "win.example.com")
        #expect(pinned.remoteSSHHost(for: .macos) == "first.example.com")
        #expect(try sessions.pinnedForStart().remoteSSHHost(for: .macos) == "second.example.com")
        try Data("broken".utf8).write(to: paths.runnersConfigURL)
        #expect(throws: (any Error).self) { try sessions.pinnedForStart() }
        #expect(pinned.remoteSSHHost(for: .macos) == "first.example.com")
    }

    @Test func remoteToolAvailabilityCannotCertifyLocalVirtualization() throws {
        defer { cleanup() }
        let paths = DaemonPaths(rootURL: root)
        try writeSiblingRunners(in: paths.runnersConfigURL.deletingLastPathComponent(),
                                macHost: "first.example.com", winHost: "win.example.com")
        let capacity = ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in 100 << 30 })
        let doctor = try RuntimeDoctor(paths: paths, governor: capacity)
        for platform: FaberPlatform in [.macos, .windows] {
            let report = try doctor.run(platform: platform, deep: true)
            #expect(!report.ok && report.exitCode == 3)
            #expect(report.platforms[0].passed.isEmpty)
            #expect(report.platforms[0].remediation?.contains("SSH") == true)
            #expect(capacity.usage.activeHeavyVMs == 0)
        }
    }

    @Test func runtimeSessionsResolvesRemoteSSHHostAndAvoidsLocalRAMReservation() throws {
        defer { cleanup() }
        let paths = DaemonPaths(rootURL: root)
        let dbDir = paths.runnersConfigURL.deletingLastPathComponent()
        try writeSiblingRunners(
            in: dbDir,
            macHost: "mac-runner.example.com",
            winHost: "win-runner.example.com"
        )
        let sessions = RuntimeSessions(paths: paths)
        #expect(sessions.remoteSSHHost(for: .macos) == "mac-runner.example.com")
        #expect(sessions.remoteSSHHost(for: .windows) == "win-runner.example.com")
        #expect(sessions.remoteSSHHost(for: .linux) == nil)

        let macRequest = SessionStart(
            targetId: "mac-target",
            platform: .macos,
            device: nil,
            posture: nil,
            viewport: nil,
            baseURL: nil,
            bundleId: nil,
            manifestPath: nil
        )
        let macReservation = try sessions.reservation(for: macRequest)
        #expect(!macReservation.heavy && macReservation.ramBytes == 0 && macReservation.growthBytes == 0)
        #expect(ResourceGovernor.Reservation(platform: .macos, guestRAMBytes: 0).heavy)

        let router = try DaemonRouter(
            paths: paths,
            runtime: sessions,
            governor: .init(physicalRAM: 64 << 30, capacity: { _ in .max })
        )
        let job = try router.guestJobRequest(for: macRequest, charge: macReservation)
        #expect(job.host == "mac-runner.example.com")
        #expect(job.hostGuestRAMBytes == nil)
        let scheduler = try router.guestScheduler()
        for id in ["gnome", "kde"] {
            try router.governor.admit(.init(platform: .linux), id: id)
        }
        #expect(router.governor.usage.activeHeavyVMs == 2)
        #expect(scheduler.dryRun(job).availability == .available)
        let winRequest = SessionStart(
            targetId: "win-target", platform: .windows, device: nil, posture: nil,
            viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil
        )
        let winJob = try router.guestJobRequest(for: winRequest, charge: sessions.reservation(for: winRequest))
        #expect(scheduler.dryRun(winJob).availability == .available)
        for request in [job, winJob] {
            let budget = request.workloadBudget(leaseId: request.jobId)
            #expect(!budget.hostGuestReservation.heavy)
            #expect(budget.requiresExclusiveForeground)
            try router.governor.admitWorkload(budget)
        }
        #expect(router.governor.usage.activeHeavyVMs == 2)
        #expect(throws: (any Error).self) {
            try router.governor.admit(.init(platform: .macos), id: "another-local-vm")
        }
    }

    @Test func capabilityGateBypassesLocalDoctorChecksForRemoteSSHRunners() throws {
        defer { cleanup() }
        let paths = DaemonPaths(rootURL: root)
        let dbDir = paths.runnersConfigURL.deletingLastPathComponent()
        try writeSiblingRunners(
            in: dbDir,
            macHost: "mac-runner.example.com",
            winHost: "win-runner.example.com"
        )
        let sessions = RuntimeSessions(paths: paths)
        let router = try DaemonRouter(
            paths: paths,
            runtime: sessions,
            governor: .init(physicalRAM: 64 << 30, capacity: { _ in .max })
        )

        // Seed failing local doctor records so local capability gate would reject.
        let macFailing = RuntimeCapability(
            platform: .macos,
            fingerprint: String(repeating: "a", count: 64),
            checkedAt: "2026-12-19T00:00:00Z",
            status: "INCOMPATIBLE",
            passed: [],
            quarantined: CanaryRequirements(.macos).all.sorted(),
            remediation: "local tart missing"
        )
        let winFailing = RuntimeCapability(
            platform: .windows,
            fingerprint: String(repeating: "b", count: 64),
            checkedAt: "2026-12-19T00:00:00Z",
            status: "INCOMPATIBLE",
            passed: [],
            quarantined: CanaryRequirements(.windows).all.sorted(),
            remediation: "local qemu missing"
        )
        try router.ledger.saveRuntimeCapability(macFailing)
        try router.ledger.saveRuntimeCapability(winFailing)

        // Start capability bypasses local tart/qemu checks when SSH host is configured.
        try router.requireStartCapability(SessionStart(
            targetId: "mac-app", platform: .macos, device: nil, posture: nil,
            viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil
        ))
        try router.requireStartCapability(SessionStart(
            targetId: "win-app", platform: .windows, device: nil, posture: nil,
            viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil
        ))

        // Persist remote macOS, remote Windows, and local-QEMU Windows sessions.
        let liveSessionsURL = paths.liveSessionsURL
        try FileManager.default.createDirectory(at: liveSessionsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let remoteMacLive = LiveSession(
            sessionId: "sess-mac-remote",
            platform: .macos,
            device: "mac-runner",
            posture: nil,
            host: "mac-runner.example.com",
            status: "live",
            startedAt: "2026-12-19T00:00:00Z",
            metadata: ["mode": "remote-host"]
        )
        let remoteWinLive = LiveSession(
            sessionId: "sess-win-remote",
            platform: .windows,
            device: "win-runner",
            posture: nil,
            host: "win-runner.example.com",
            status: "live",
            startedAt: "2026-12-19T00:00:00Z",
            metadata: ["mode": "remote-host"]
        )
        let localQemuWinLive = LiveSession(
            sessionId: "sess-win-local-qemu",
            platform: .windows,
            device: "faber-windows",
            posture: nil,
            host: "faber@127.0.0.1:2222",
            status: "live",
            startedAt: "2026-12-19T00:00:00Z",
            metadata: ["vmName": "faber-windows", "vmPID": "4242"]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode([remoteMacLive, remoteWinLive, localQemuWinLive]).write(to: liveSessionsURL, options: .atomic)

        let macSession = Session(
            session: "sess-mac-remote",
            targetId: "mac-app",
            platform: .macos,
            device: "mac-runner",
            posture: nil,
            captureKind: .sampledPreview,
            epoch: 1,
            status: "live",
            manifestPath: nil,
            ramReservedBytes: 0,
            diskReservedBytes: 0
        )
        let winRemoteSession = Session(
            session: "sess-win-remote",
            targetId: "win-app",
            platform: .windows,
            device: "win-runner",
            posture: nil,
            captureKind: .sampledPreview,
            epoch: 1,
            status: "live",
            manifestPath: nil,
            ramReservedBytes: 0,
            diskReservedBytes: 0
        )
        let winLocalQemuSession = Session(
            session: "sess-win-local-qemu",
            targetId: "win-local",
            platform: .windows,
            device: "faber-windows",
            posture: nil,
            captureKind: .sampledPreview,
            epoch: 1,
            status: "live",
            manifestPath: nil,
            ramReservedBytes: 0,
            diskReservedBytes: 0
        )

        for op in [CapabilityOperation.capture, .inspect, .act] {
            try router.requireCapability(op, for: macSession, thenInspect: true)
            try router.requireCapability(op, for: winRemoteSession, thenInspect: true)
            #expect(throws: JSONRPCError.self) {
                try router.requireCapability(op, for: winLocalQemuSession, thenInspect: false)
            }
        }
    }

    @Test func desktopObservationDriverSkipsObservedEvidenceForRemoteHostWithoutEnforceFlag() throws {
        let driver = DesktopObservationDriver()
        let remoteSession = LiveSession(
            sessionId: "sess-mac-remote",
            platform: .macos,
            device: "mac-runner",
            posture: nil,
            host: "mac-runner.example.com",
            status: "live",
            startedAt: "2026-12-19T00:00:00Z",
            metadata: ["mode": "remote-host"]
        )
        #expect(try driver.observedEvidence(remoteSession) == nil)
    }

    private struct FakeFontExecutor: RuntimeCommandExecutor {
        let output: String
        let exitCode: Int32

        func execute(_ command: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            RuntimeCommandOutput(
                exitCode: exitCode,
                stdout: Data(output.utf8),
                stderr: Data()
            )
        }
    }

    @Test func linuxPreviewProbeVerifiesNotoSansCJKSCForAuditOperation() throws {
        defer { cleanup() }
        let manifestURL = root.appendingPathComponent("faber.yaml")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifestYAML = """
        version: 1
        project: {id: demo, name: Demo}
        targets:
          linux-gnome:
            platform: linux
            desktop: gnome
            app: linux/gnome/build/mochie-gnome
            sourcePaths: [linux/gnome, core]
            build: {on: target, argv: [make, -C, linux/gnome, build], timeoutMs: 300000}
        """
        try Data(manifestYAML.utf8).write(to: manifestURL)
        let preview = try #require(try LinuxPreview(
            path: manifestURL.path,
            targetId: "linux-gnome",
            device: LinuxDesktop.gnome.defaultDevice,
            bundle: nil
        ))
        let live = LiveSession(
            sessionId: "sess-linux-gnome",
            platform: .linux,
            device: LinuxDesktop.gnome.defaultDevice,
            posture: .desktop,
            host: "local",
            status: "live",
            startedAt: "2026-12-19T00:00:00Z",
            metadata: [:]
        )

        try preview.probe(
            .audit,
            live: live,
            executor: FakeFontExecutor(output: "DejaVu Sans\nNoto Sans CJK SC\n", exitCode: 0)
        )
        #expect(throws: JSONRPCError.self) {
            try preview.probe(
                .audit,
                live: live,
                executor: FakeFontExecutor(output: "DejaVu Sans\nNoto Sans CJK JP\nLiberation Sans\n", exitCode: 0)
            )
        }
    }

    private struct FakeSSHStartExecutor: RuntimeCommandExecutor {
        func execute(_ command: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            #expect(command.executable == "/usr/bin/ssh")
            if command.displayString.contains("sw_vers") {
                return RuntimeCommandOutput(exitCode: 0, stdout: Data("15.4\n".utf8), stderr: Data())
            }
            if let encodedToken = command.arguments.last?
                .split(separator: " ")
                .last(where: { $0.count > 20 }),
               let rawData = Data(base64Encoded: String(encodedToken).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))),
               let script = String(data: rawData, encoding: .utf16LittleEndian),
               let match = script.firstMatch(of: /windows-[a-f0-9]+/) {
                let json = #"{"ok":true,"action":"start","session":"\#(match.output)"}"#
                return RuntimeCommandOutput(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
            }
            return RuntimeCommandOutput(exitCode: 1, stdout: Data(), stderr: Data("unexpected".utf8))
        }
    }

    @Test func sessionStartHonorsEnabledSSHRunnersWithoutLocalTartOrQemu() throws {
        defer { cleanup() }
        let paths = DaemonPaths(rootURL: root)
        let dbDir = paths.runnersConfigURL.deletingLastPathComponent()
        try writeSiblingRunners(
            in: dbDir,
            macHost: "mac-ssh-runner.example.com",
            winHost: "win-ssh-runner.example.com"
        )
        let sessions = RuntimeSessions(
            paths: paths,
            windows: LocalVMManager(executor: FakeSSHStartExecutor(), vmRootDirectory: root.appendingPathComponent("vms"))
        )
        let router = try DaemonRouter(
            paths: paths,
            runtime: sessions,
            governor: .init(physicalRAM: 64 << 30, capacity: { _ in .max })
        )
        try router.ledger.saveRuntimeCapability(RuntimeCapability(
            platform: .macos,
            fingerprint: String(repeating: "c", count: 64),
            checkedAt: "2026-12-24T00:00:00Z",
            status: "UNKNOWN",
            passed: [],
            quarantined: ["boot", "clone", "tart", "verifiedStop"],
            remediation: "local tart missing"
        ))

        let macReply = try router.handle("session.start", .object([
            "targetId": .string("mac-remote"),
            "platform": .string("macos"),
        ]))
        guard case .object(let macObj) = macReply,
              case .string(let macSessionId) = macObj["session"] else {
            Issue.record("Expected session.start to succeed for enabled SSH macOS runner")
            return
        }
        #expect(!macSessionId.isEmpty)

        let winReply = try router.handle("session.start", .object([
            "targetId": .string("win-remote"),
            "platform": .string("windows"),
        ]))
        guard case .object(let winObj) = winReply,
              case .string(let winSessionId) = winObj["session"] else {
            Issue.record("Expected session.start to succeed for enabled SSH Windows runner")
            return
        }
        #expect(!winSessionId.isEmpty)
    }
}
