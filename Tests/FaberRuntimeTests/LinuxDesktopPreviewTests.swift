import Foundation
import Synchronization
import Testing
import FaberProtocol
@testable import FaberRuntime

@Suite("Managed GNOME and KDE client previews")
struct LinuxDesktopPreviewTests {
    private func temporaryProject() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for path in ["core/go.mod", "core/client/demo.go", "linux/gnome/go.mod", "linux/gnome/Makefile",
                     "linux/kde/go.mod", "linux/kde/Makefile", "linux/kde/bridge/CMakeLists.txt",
                     "linux/kde/bridge/qml/Main.qml", "linux/kde/build/generated.go", "linux/kde/private.json",
                     "linux/kde/.hidden/data.go", "linux/kde/bridge/build/generated.cpp", "core/mock_test.go"] {
            let file = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        return directory.resolvingSymlinksInPath()
    }

    private func proof(_ desktop: LinuxDesktop, project: URL) -> RuntimeCommandOutput {
        RuntimeCommandOutput(exitCode: 0, stdoutString: """
        {"desktop":"\(desktop.rawValue)","toolkit":"\(desktop.toolkit)","projectKey":"\(LinuxDesktopEvidence.key(for: project))",
         "appID":"im.mochie.app.\(desktop.rawValue)","observedDesktop":"sway","nativeDesktop":false,
         "pid":42,"scene":"populated","theme":"system","width":1120,"height":740}
        """)
    }

    @Test("Provisioning renders a mount-free guest per profile and dry runs have no side effects",
          arguments: LinuxDesktop.allCases)
    func provision(_ desktop: LinuxDesktop) throws {
        let vmRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: vmRoot) }
        let executor = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let provisioner = TargetProvisioner(executor: executor, vmRoot: vmRoot, sourceRoot: root, availableBytes: { .max })
        let plan = provisioner.provision(platform: "linux", name: desktop.defaultDevice)
        #expect(plan.status == "planned")
        #expect(plan.steps.contains { $0.detail.contains(desktop.toolkit) })
        #expect(executor.executedSpecs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: vmRoot.path))
        let receipt = provisioner.provision(platform: "linux", name: desktop.defaultDevice, execute: true)
        #expect(receipt.status == "provisioned")
        let path = vmRoot.appendingPathComponent("linux/\(desktop.defaultDevice).yaml")
        let yaml = try String(contentsOf: path, encoding: .utf8)
        #expect(yaml.contains("desktop='\(desktop.rawValue)'"))
        #expect(!yaml.contains("@FABER_DESKTOP@"))
        #expect(yaml.contains("vmType: qemu"))
        #expect(yaml.contains("WLR_BACKENDS=drm,libinput"))
        #expect(yaml.contains("mounts: []"))
        #expect(yaml.contains("forwardAgent: false"))
        #expect(yaml.contains("libkirigami-dev"))
        #expect(yaml.contains("libadwaita-1-0"))
        #expect(yaml.contains("gnome-shell --devkit --wayland-display=wayland-faber"))
        #expect(yaml.contains("kwin_wayland --wayland-display wayland-1 --socket wayland-faber --no-lockscreen"))
        #expect(yaml.contains("/usr/bin/plasmashell"))
        #expect(yaml.contains("faber-shell.service"))
        #expect(yaml.contains("pipewire.socket wireplumber.service"))
        #expect(yaml.contains("OverviewActive b false"))
        #expect(yaml.contains("/etc/faber-native-shell"))
        #expect(!yaml.contains("ydotoold"))
        #expect(yaml.contains("/etc/faber-desktop"))
        #expect(executor.executedSpecs.count == 3)
        #expect(executor.executedSpecs.first?.arguments.last == LinuxPreviewGuest.identity)
        let command = try #require(executor.executedSpecs.last)
        #expect(command.arguments.contains("--name=\(desktop.defaultDevice)"))
        #expect(command.arguments.contains("--vm-type=qemu"))
        #expect(command.arguments.last == path.path)
        let memory = LinuxDesktopTemplate.memoryGiB()
        #expect(command.arguments.contains("--memory=\(memory)"))
        #expect(yaml.contains("memory: \"\(memory)GiB\""))
        #expect(yaml.contains("fallocate -l 3GiB"))
        let marker = try #require(yaml.range(of: "if [ -f /etc/faber-desktop ]"))
        let update = try #require(yaml.range(of: "apt-get update"))
        #expect(marker.lowerBound < update.lowerBound)
    }

    @Test("Bug #5: provisionLinux reuses existing Stopped Lima VM (JSON array) without --timeout=20m and coordinates admission")
    func provisionLinuxReusesStoppedVM() throws {
        final class RecordingCoordinator: VMReservationCoordinator {
            let events = Mutex<[String]>([])
            func reserveVMStart(platform: FaberPlatform, guestId: String, hostGuestRAMBytes: UInt64?, at volumeURL: URL) throws -> String {
                events.withLock { $0.append("reserve:\(platform.rawValue):\(guestId)") }
                return "lease-1"
            }
            func confirmVMStarted(leaseId: String, guestId: String, configuredRAMBytes: UInt64, processId: Int32?, processIdentity: String?) throws {
                events.withLock { $0.append("confirm:\(leaseId):\(guestId)") }
            }
            func failVMStart(leaseId: String, confirmedNotRunning: Bool) throws {
                events.withLock { $0.append("fail:\(leaseId):\(confirmedNotRunning)") }
            }
            func confirmVMStopped(platform: FaberPlatform, guestId: String, verified: Bool) throws {
                events.withLock { $0.append("stop:\(platform.rawValue):\(guestId)") }
            }
        }
        let vmRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: vmRoot) }
        let stoppedJSON = #"[{"name":"faber-linux","status":"Stopped","vmType":"vz","memory":4294967296}]"#
        let runningJSON = #"[{"name":"faber-linux","status":"Running","vmType":"vz","memory":4294967296}]"#
        let started = Mutex(false)
        let executor = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments == ["list", "--json", "faber-linux"] {
                let payload = started.withLock { $0 } ? runningJSON : stoppedJSON
                return RuntimeCommandOutput(exitCode: 0, stdoutString: payload)
            }
            if spec.executable == "limactl", spec.arguments == ["list", "--json"] {
                let payload = started.withLock { $0 } ? runningJSON : stoppedJSON
                return RuntimeCommandOutput(exitCode: 0, stdoutString: payload)
            }
            if spec.executable == "limactl", spec.arguments.first == "list" {
                let state = started.withLock { $0 } ? "Running" : "Stopped"
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "NAME\tSTATUS\tSSH\nfaber-linux\t\(state)\t127.0.0.1:0\n")
            }
            if spec.executable == "limactl", spec.arguments.first == "start" {
                started.withLock { $0 = true }
                return RuntimeCommandOutput(exitCode: 0)
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let coordinator = RecordingCoordinator()
        let governor = ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in 100 << 30 })
        // Explicitly clear sourceRoot after init (init defaults nil to discoverSourceRoot()).
        var provisioner = TargetProvisioner(
            executor: executor,
            vmRoot: vmRoot,
            sourceRoot: nil,
            availableBytes: { .max },
            governor: governor,
            reservationCoordinator: coordinator
        )
        provisioner.sourceRoot = nil
        #expect(provisioner.sourceRoot == nil)
        let receipt = provisioner.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(receipt.status == "provisioned")
        #expect(receipt.exitCode == 0)
        #expect(!executor.executedSpecs.contains { $0.arguments.first == "create" })
        #expect(executor.executedSpecs.contains { $0.arguments.first == "start" })
        let startStep = try #require(receipt.steps.first { $0.id == "limactl-start" })
        #expect(startStep.command?.contains("--timeout=20m") == false)
        let recorded = coordinator.events.withLock { $0 }
        #expect(recorded == [
            "reserve:linux:vm:linux:faber-linux",
            "confirm:lease-1:vm:linux:faber-linux",
        ])
        #expect(FileManager.default.fileExists(atPath: vmRoot.appendingPathComponent("linux/state/installation.json").path))
        #expect(!FileManager.default.fileExists(atPath: vmRoot.appendingPathComponent("linux/installation.json").path))

        // Post-start check must fail if guest remains Stopped after limactl start exits 0.
        let stuckExec = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments == ["list", "--json", "faber-linux"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: stoppedJSON)
            }
            if spec.executable == "limactl", spec.arguments == ["list", "--json"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: stoppedJSON)
            }
            if spec.executable == "limactl", spec.arguments.first == "start" {
                return RuntimeCommandOutput(exitCode: 0)
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        var stuckProvisioner = TargetProvisioner(
            executor: stuckExec,
            vmRoot: vmRoot,
            availableBytes: { .max },
            governor: governor,
            reservationCoordinator: coordinator
        )
        stuckProvisioner.sourceRoot = nil
        let stuckReceipt = stuckProvisioner.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(stuckReceipt.status == "failed")
        #expect(stuckReceipt.steps.contains { $0.id == "limactl-verify-running" && $0.state == "failed" })
        #expect(coordinator.events.withLock { $0 }.contains("stop:linux:vm:linux:faber-linux"))

        // Shared ResourceGovernor must refuse start when a competing reservation consumes headroom,
        // then admit once that competing reservation is released.
        let sharedGovernor = ResourceGovernor(physicalRAM: 32 << 30, capacity: { _ in 100 << 30 })
        let linuxNeed = ResourceGovernor.Reservation(platform: .linux, guestRAMBytes: 4 << 30).ramBytes
        let competingRAM = sharedGovernor.ceilingBytes - linuxNeed + (1 << 30) - ResourceGovernor.Reservation(platform: .macos, guestRAMBytes: 0).ramBytes
        try sharedGovernor.admit(.init(platform: .macos, guestRAMBytes: competingRAM), id: "competing-mac", at: vmRoot)
        let overcommitExec = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments == ["list", "--json", "faber-linux"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: started.withLock { $0 } ? runningJSON : stoppedJSON)
            }
            if spec.executable == "limactl", spec.arguments == ["list", "--json"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: started.withLock { $0 } ? runningJSON : stoppedJSON)
            }
            if spec.executable == "limactl", spec.arguments.first == "start" {
                started.withLock { $0 = true }
                return RuntimeCommandOutput(exitCode: 0)
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        started.withLock { $0 = false }
        var overcommitProvisioner = TargetProvisioner(
            executor: overcommitExec,
            vmRoot: vmRoot,
            availableBytes: { .max },
            governor: sharedGovernor
        )
        overcommitProvisioner.sourceRoot = nil
        let refused = overcommitProvisioner.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(refused.status == "failed")
        #expect(!overcommitExec.executedSpecs.contains { $0.arguments.first == "start" })
        let refusedStep = try #require(refused.steps.first { $0.id == "limactl-start" })
        #expect(refusedStep.command?.contains("--timeout=20m") == false)
        sharedGovernor.release("competing-mac")
        let admittedAfterRelease = overcommitProvisioner.provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(admittedAfterRelease.status == "provisioned")
        #expect(overcommitExec.executedSpecs.contains { $0.arguments.first == "start" })

        // accountForRunningGuests must discover real Tart rows, charge untracked guests, avoid double-charging
        // tracked running guests, and reconcile suspended reservations back to running when observed alive.
        let validTartRow = "Source  Name  Disk  Size  State\nlocal   faber-macos  100  50  running\n"
        let tartGetJSON = #"{"Memory":8192,"State":"running"}"#
        let dedupeExec = MockCommandExecutor { spec in
            if spec.executable == "tart", spec.arguments == ["list"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: validTartRow)
            }
            if spec.executable == "tart", spec.arguments == ["get", "faber-macos", "--format", "json"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: tartGetJSON)
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        // Control: an untracked running guest MUST be charged.
        let controlGovernor = ResourceGovernor(physicalRAM: 32 << 30, capacity: { _ in 100 << 30 })
        let controlManager = LocalVMManager(executor: dedupeExec, vmRootDirectory: vmRoot, governor: controlGovernor)
        try controlManager.accountForRunningGuests(excluding: .linux, name: "faber-linux")
        let expectedReserved = ResourceGovernor.baselineBytes + ResourceGovernor.Reservation(platform: .macos, guestRAMBytes: 8 << 30).ramBytes
        #expect(controlGovernor.usage.reservedBytes == expectedReserved)

        // Tracked running guest under canonical local key MUST NOT be double-charged.
        let dedupeGovernor = ResourceGovernor(physicalRAM: 32 << 30, capacity: { _ in 100 << 30 })
        dedupeGovernor.recoverHostGuest("vm:macos:faber-macos", reservation: .init(platform: .macos, guestRAMBytes: 8 << 30), state: .running)
        let beforeDedup = dedupeGovernor.usage.reservedBytes
        let dedupeManager = LocalVMManager(executor: dedupeExec, vmRootDirectory: vmRoot, governor: dedupeGovernor)
        try dedupeManager.accountForRunningGuests(excluding: .linux, name: "faber-linux")
        #expect(dedupeGovernor.usage.reservedBytes == beforeDedup)
        #expect(dedupeGovernor.usage.activeHeavyVMs == 1)

        // Tracked suspended guest observed running MUST be reconciled to running and charged.
        let suspendedGovernor = ResourceGovernor(physicalRAM: 32 << 30, capacity: { _ in 100 << 30 })
        suspendedGovernor.recoverHostGuest("vm:macos:faber-macos", reservation: .init(platform: .macos, guestRAMBytes: 8 << 30), state: .suspended)
        #expect(suspendedGovernor.usage.reservedBytes == ResourceGovernor.baselineBytes)
        let suspendedManager = LocalVMManager(executor: dedupeExec, vmRootDirectory: vmRoot, governor: suspendedGovernor)
        try suspendedManager.accountForRunningGuests(excluding: .linux, name: "faber-linux")
        #expect(suspendedGovernor.usage.reservedBytes == expectedReserved)
        #expect(suspendedGovernor.usage.activeHeavyVMs == 1)

        // releaseConfirmedStopped must propagate coordinator failures instead of suppressing them.
        struct FailingCoordinator: VMReservationCoordinator {
            struct CleanupFailure: Error {}
            func reserveVMStart(platform: FaberPlatform, guestId: String, hostGuestRAMBytes: UInt64?, at volumeURL: URL) throws -> String { "l" }
            func confirmVMStarted(leaseId: String, guestId: String, configuredRAMBytes: UInt64, processId: Int32?, processIdentity: String?) throws {}
            func failVMStart(leaseId: String, confirmedNotRunning: Bool) throws {}
            func confirmVMStopped(platform: FaberPlatform, guestId: String, verified: Bool) throws { throw CleanupFailure() }
        }
        let failManager = LocalVMManager(executor: dedupeExec, vmRootDirectory: vmRoot, governor: dedupeGovernor, reservationCoordinator: FailingCoordinator())
        #expect(throws: FailingCoordinator.CleanupFailure.self) {
            try failManager.releaseConfirmedStopped(platform: .linux, name: "faber-linux")
        }
    }

    @Test("Bug #5: provisionLinux fails closed on inventory errors, paused guests, and missing vmType")
    func provisionLinuxFailsClosedOnBadInventory() throws {
        let vmRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: vmRoot) }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

        let malformedExec = MockCommandExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdoutString: "{not-json")
        }
        let malformedReceipt = TargetProvisioner(executor: malformedExec, vmRoot: vmRoot, sourceRoot: source, availableBytes: { .max })
            .provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(malformedReceipt.status == "failed")
        #expect(!malformedExec.executedSpecs.contains { $0.arguments.first == "create" })

        let pausedExec = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments == ["list", "--json", "faber-linux"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: #"{"name":"faber-linux","status":"Paused","vmType":"qemu","memory":4294967296}"#)
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let pausedReceipt = TargetProvisioner(executor: pausedExec, vmRoot: vmRoot, sourceRoot: source, availableBytes: { .max })
            .provision(platform: "linux", name: "faber-linux", execute: true)
        #expect(pausedReceipt.status == "failed")
        #expect(pausedReceipt.remediation?.localizedCaseInsensitiveContains("paused") == true)
        #expect(!pausedExec.executedSpecs.contains { $0.arguments.first == "start" })
        #expect(!pausedExec.executedSpecs.contains { $0.arguments.first == "create" })

        let missingTypeExec = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments == ["list", "--json", "faber-linux-gnome"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: #"{"name":"faber-linux-gnome","status":"Stopped","memory":4294967296}"#)
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let missingTypeReceipt = TargetProvisioner(executor: missingTypeExec, vmRoot: vmRoot, sourceRoot: source, availableBytes: { .max })
            .provision(platform: "linux", name: "faber-linux-gnome", execute: true)
        #expect(missingTypeReceipt.status == "failed")
        #expect(!missingTypeExec.executedSpecs.contains { $0.arguments.first == "start" })
        #expect(!missingTypeExec.executedSpecs.contains { $0.arguments.first == "create" })

        let shellDownExec = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments == ["list", "--json", "faber-linux-gnome"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: #"{"name":"faber-linux-gnome","status":"Running","vmType":"qemu","memory":4294967296}"#)
            }
            if spec.arguments.last == LinuxPreviewGuest.identity {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "gnome\n")
            }
            if spec.arguments.contains(LinuxPreviewGuest.readiness) {
                return RuntimeCommandOutput(exitCode: 1)
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let shellDownReceipt = TargetProvisioner(executor: shellDownExec, vmRoot: vmRoot, sourceRoot: source, availableBytes: { .max })
            .provision(platform: "linux", name: "faber-linux-gnome", execute: true)
        #expect(shellDownReceipt.status == "failed")
        #expect(shellDownReceipt.remediation?.contains("readiness") == true)
    }

    @Test("Bug #5: provisionLinux surfaces bounded redacted stderr for start and create failures")
    func provisionLinuxSurfacesRedactedStderr() throws {
        let vmRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: vmRoot) }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let longNoise = String(repeating: "x", count: 600)
        let syntheticSecret = "tok_test_99887766554433221100"
        let startExec = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments == ["list", "--json", "faber-linux-gnome"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: #"{"name":"faber-linux-gnome","status":"Stopped","vmType":"qemu","memory":4294967296}"#)
            }
            if spec.executable == "limactl", spec.arguments.first == "start" {
                return RuntimeCommandOutput(
                    exitCode: 1,
                    stdoutString: "",
                    stderrString: "level=fatal msg=\"QEMU boot failed\" Authorization: Bearer \(syntheticSecret) \(longNoise)"
                )
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let provisioner = TargetProvisioner(executor: startExec, vmRoot: vmRoot, sourceRoot: source, availableBytes: { .max })
        let receipt = provisioner.provision(platform: "linux", name: "faber-linux-gnome", execute: true)
        #expect(receipt.status == "failed")
        #expect(receipt.exitCode == 1)
        #expect(!startExec.executedSpecs.contains { $0.arguments.first == "create" })
        let startSpec = try #require(startExec.executedSpecs.first { $0.arguments.first == "start" })
        #expect(startSpec.arguments.contains("--timeout=20m"))
        #expect((startSpec.timeout ?? 0) >= 1260)
        #expect(receipt.remediation?.contains("QEMU boot failed") == true)
        #expect(receipt.remediation?.contains(syntheticSecret) == false)
        #expect((receipt.remediation?.count ?? 0) < 600)

        let createExec = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments == ["list", "--json", "faber-linux-gnome"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            if spec.executable == "limactl", spec.arguments.first == "create" {
                return RuntimeCommandOutput(
                    exitCode: 1,
                    stdoutString: "",
                    stderrString: "create error Authorization: Bearer \(syntheticSecret) \(longNoise)"
                )
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let createReceipt = TargetProvisioner(executor: createExec, vmRoot: vmRoot, sourceRoot: source, availableBytes: { .max })
            .provision(platform: "linux", name: "faber-linux-gnome", execute: true)
        #expect(createReceipt.status == "failed")
        #expect(createReceipt.remediation?.contains("create error") == true)
        #expect(createReceipt.remediation?.contains(syntheticSecret) == false)
        #expect((createReceipt.remediation?.count ?? 0) < 600)
    }

    @Test("Bug #9: limactl start subprocess timeout matches --timeout=20m and survives SSH wrap")
    func limaStartTimeoutMatchesFlag() throws {
        let adapter = LinuxLiveAdapter(executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) })
        let localSpec = try adapter.buildStartCommand(instance: LinuxDesktop.gnome.defaultDevice, host: nil)
        #expect(localSpec.arguments.contains("--timeout=20m"))
        let timeout = try #require(localSpec.timeout)
        #expect(timeout >= 20 * 60 + 60)
        let wrapped = try adapter.buildStartCommand(instance: LinuxDesktop.gnome.defaultDevice, host: "linux-runner")
        #expect(wrapped.executable == "/usr/bin/ssh")
        #expect(wrapped.timeout == timeout)
    }

    @Test("Re-provisioning requires proof of the matching running desktop", arguments: LinuxDesktop.allCases)
    func repeatedProvision(_ desktop: LinuxDesktop) throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for shell in ["sway", "plasma", "gnome-shell"] {
            let executor = MockCommandExecutor { spec in
                if spec.arguments.last == LinuxPreviewGuest.identity {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: desktop.rawValue)
                }
                if spec.arguments.contains(LinuxPreviewGuest.readiness) {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: shell)
                }
                if spec.executable == "limactl", spec.arguments == ["list", "--json", desktop.defaultDevice] {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
                }
                return RuntimeCommandOutput(exitCode: 1)
            }
            let provisioner = TargetProvisioner(executor: executor, vmRoot: root, sourceRoot: source, availableBytes: { .max })
            let receipt = provisioner.provision(platform: "linux", name: desktop.defaultDevice, execute: true)
            let matching = shell == (desktop == .gnome ? "gnome-shell" : "plasma")
            // A shell by itself cannot attest to the managed QEMU process.
            #expect(!receipt.ok)
            if matching { #expect(receipt.remediation?.contains("QEMU") == true) }
            #expect(executor.executedSpecs.contains { $0.arguments.first == "create" } == !matching)
        }
    }

    @Test("Managed desktop readiness requires both active services, monitor and inner sockets")
    func nativeSeatReadiness() {
        let ready = LinuxPreviewGuest.readiness
        for service in ["faber-sway.service", "faber-shell.service"] {
            #expect(ready.contains(#""is-active", "--quiet", "\#(service)""#))
        }
        #expect(ready.contains(#"displays != ["wayland-1"]"#))
        #expect(ready.contains(#"not (runtime / "wayland-faber").is_socket()"#))
        #expect(ready.contains("not socket.is_socket()"))
    }

    @Test func probesFailClosedWhenShellOrClientExits() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let code = #"""
        import ast, pathlib, subprocess, sys
        for source in sys.argv[1:]:
            tree = ast.parse(source)
            body = [f for f in tree.body if isinstance(f, ast.FunctionDef) and f.name in {"require_shell", "evidence"}]
            start = source.rindex("if not native:")
            calls = []
            def gone():
                calls.append("verified")
                raise ProcessLookupError()
            env = dict(native=True, verify_shell=gone, subprocess=subprocess)
            exec(compile(ast.Module(body=body, type_ignores=[]), "<guest>", "exec"), env)
            try: exec(source[start:], env)
            except SystemExit as e: assert "Native desktop unavailable" in str(e)
            else: raise AssertionError("accepted dead shell")
            assert calls == ["verified"]
            if "result = evidence(console=True)" in source:
                def vanished(console=False):
                    assert console
                    raise FileNotFoundError()
                env.update(verify_shell=lambda: None, client_evidence=vanished)
                try: exec(source[start:], env)
                except SystemExit as e: assert "registered client" in str(e)
                else: raise AssertionError("accepted exited client")
        """#
        process.arguments = ["python3", "-c", code, LinuxPreviewGuest.readiness, LinuxPreviewGuest.console]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test("Managed AT-SPI snapshots bind to the current client and retry disappearing objects", arguments: LinuxDesktop.allCases)
    func managedTree(_ desktop: LinuxDesktop) throws {
        let command = try LinuxLiveAdapter().buildAXTreeCommand(instance: desktop.defaultDevice)
        let script = try #require(command.arguments.last)
        #expect(script.contains("faber-mochie-\(desktop.rawValue).service -p MainPID"))
        #expect(script.contains("app.get_process_id() != pid"))
        #expect(script.contains("if not pid and proc_filter"))
        #expect(script.contains("if title_filter and title_filter not in"))
        #expect(script.contains("if apps or not pid:"))
        #expect(script.contains("except GLib.Error as exc"))
        #expect(script.contains("attempt == 2"))
    }

    @Test("Linux pin coordinates use the measured capture rather than the launch request", arguments: LinuxDesktop.allCases)
    func pinCapture(_ desktop: LinuxDesktop) throws {
        let json = proof(desktop, project: FileManager.default.temporaryDirectory).stdoutString
        let measured = json.replacingOccurrences(of: #""nativeDesktop":false"#,
            with: #""nativeDesktop":true,"monitorPixels":[1440,900]"#)
        let live = try JSONDecoder().decode(LinuxDesktopEvidence.self, from: Data(measured.utf8))
        #expect(live.matchesCapture([1440, 900], client: [1120, 740]))
        #expect(!live.matchesCapture([1440, 900], client: [1440, 900]))
        #expect(!live.matchesCapture([live.width, live.height], client: [1120, 740]))
        #expect(!live.matchesCapture([900, 1440], client: [1120, 740]))
        let missing = try JSONDecoder().decode(LinuxDesktopEvidence.self, from: Data(json.utf8))
        #expect(!missing.matchesCapture([missing.width, missing.height], client: [1120, 740]))
    }

    @Test("Managed AT-SPI guest script retries complete snapshots and fails closed")
    func managedSnapshotRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("gi"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "def require_version(*args): pass".write(to: root.appendingPathComponent("gi/__init__.py"), atomically: true, encoding: .utf8)
        try """
        import os
        class GLib:
            class Error(Exception):
                domain = "atspi_error"
                code = 1
        class App:
            def get_process_id(self): return 42
            def get_name(self): return "Demo"
            def get_child_count(self): return 0
            def get_role_name(self): return "application"
        class Atspi:
            attempts = 0
            @classmethod
            def get_desktop(cls, index):
                cls.attempts += 1
                with open("attempts", "a") as log: log.write("x")
                if cls.attempts == 1 and os.environ["MODE"] == "expired": raise GLib.Error()
                return cls()
            def get_child_count(self):
                return int(self.attempts > 1 and os.environ["MODE"] != "empty")
            def get_child_at_index(self, index): return App()
        """.write(to: root.appendingPathComponent("gi/repository.py"), atomically: true, encoding: .utf8)
        for mode in ["expired", "delayed", "empty", "wrong-title"] {
            let spec = try LinuxLiveAdapter().buildAXTreeCommand(instance: LinuxDesktop.gnome.defaultDevice,
                process: "different", title: mode == "wrong-title" ? "Missing" : "Demo")
            let command = try #require(spec.arguments.last)
            let attempts = root.appendingPathComponent("attempts")
            try Data().write(to: attempts)
            let task = Process()
            task.currentDirectoryURL = root
            task.executableURL = URL(fileURLWithPath: "/bin/sh")
            task.arguments = ["-c", "systemctl() { echo 42; }; " + command]
            task.environment = ["PATH": "/usr/bin:/bin", "PYTHONPATH": root.path, "MODE": mode]
            let output = Pipe()
            task.standardOutput = output
            task.standardError = output
            try task.run()
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            let success = mode == "expired" || mode == "delayed"
            #expect(try Data(contentsOf: attempts).count == (success ? 2 : 3))
            #expect((task.terminationStatus == 0) == success)
            if success {
                let node = try LinuxLiveAdapter.parseAXTreeJSON(bytes)
                #expect(node.name == "Demo")
            } else {
                #expect(String(decoding: bytes, as: UTF8.self).contains("No AT-SPI tree"))
            }
        }
    }

    @Test("Development aliases stay isolated and stable refuses development guests", arguments: LinuxDesktop.allCases)
    func runtimeNames(_ desktop: LinuxDesktop) throws {
        let base = "faber-linux-" + desktop.rawValue
        let devName = "dev-" + base
        let executor = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let provisioner = TargetProvisioner(executor: executor, sourceRoot: root, availableBytes: { .max })
        let adapter = LinuxLiveAdapter(executor: executor)
        try FaberRuntimeProfile.$currentOverride.withValue(.dev) {
            for name in [base, devName] {
                let plan = provisioner.provision(platform: "linux", name: name)
                #expect(plan.status == "planned")
                #expect(plan.name == devName)
                let stop = try adapter.buildStopCommand(instance: name, host: nil)
                #expect(stop.arguments.last == devName)
                let tap = try adapter.buildInputCommand(instance: " " + name + " ", action: .tap(x: 2, y: 2, target: nil), host: nil)
                #expect(tap.arguments.prefix(2) == ["shell", devName])
            }
            let custom = provisioner.provision(platform: "linux", name: "linux-lab")
            #expect(custom.name == "linux-lab")
        }
        try FaberRuntimeProfile.$currentOverride.withValue(.stable) {
            let invalid = provisioner.provision(platform: "linux", name: devName, execute: true)
            #expect(invalid.exitCode == 2)
            #expect(throws: LiveRuntimeError.self) {
                try LocalVMManager(executor: executor).setup(platform: .linux, name: devName)
            }
            #expect(throws: LiveRuntimeError.self) { try adapter.buildStopCommand(instance: devName, host: nil) }
            let unrelated = try adapter.buildStartCommand(instance: "dev-linux-lab", host: nil)
            #expect(unrelated.arguments.last == "dev-linux-lab")
        }
        #expect(executor.executedSpecs.isEmpty)
    }

    @Test("Setup suggests manifest target IDs in the active profile", arguments: LinuxDesktop.allCases)
    func setupHints(_ desktop: LinuxDesktop) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = MockCommandExecutor { spec in
            RuntimeCommandOutput(exitCode: 0, stdoutString: spec.arguments.contains("--version") ? "limactl version 2.3" : desktop.rawValue)
        }
        let backend = LimaBackend(executor: executor, vmRootDirectory: root)
        for profile in [FaberRuntimeProfile.stable, .dev] {
            try FaberRuntimeProfile.$currentOverride.withValue(profile) {
                let result = try backend.setup(
                    vmName: desktop.defaultDevice, image: nil, cpus: 4, memoryGiB: 1, diskGiB: 30,
                    checkpointable: false, existing: .init(state: "running", memoryBytes: ResourceGovernor.gib, vmType: "qemu"),
                    reservedRAM: ResourceGovernor.gib, writeMetadata: { _, _, _, _, _, _ in }
                )
                #expect(result.nextSteps == [
                    "\(profile.cliName) target up --id linux-\(desktop.rawValue) --manifest faber.yaml --json",
                    "\(profile.cliName) inspect --target linux-\(desktop.rawValue) --json"
                ])
            }
        }
    }

    @Test("Existing legacy VZ Linux desktop guest is rejected by LimaBackend setup and start")
    func existingVZDesktopRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vzJSON = #"{"name":"faber-linux-gnome","status":"Stopped","vmType":"vz","memory":4294967296}"# + "\n"
        let executor = MockCommandExecutor { spec in
            if spec.arguments.contains("--version") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "limactl version 2.3")
            }
            if spec.arguments.contains("--json") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: vzJSON)
            }
            return RuntimeCommandOutput(exitCode: 0)
        }
        let backend = LimaBackend(executor: executor, vmRootDirectory: root)
        #expect(throws: LiveRuntimeError.self) {
            _ = try backend.setup(
                vmName: "faber-linux-gnome", image: nil, cpus: 4, memoryGiB: 4, diskGiB: 30,
                checkpointable: false, existing: .init(state: "stopped", memoryBytes: 4 * ResourceGovernor.gib, vmType: "vz"),
                reservedRAM: 4 * ResourceGovernor.gib, writeMetadata: { _, _, _, _, _, _ in }
            )
        }
        #expect(throws: LiveRuntimeError.self) {
            _ = try backend.start(vmName: "faber-linux-gnome")
        }
    }

    @Test("A pair of Linux clients shares the governor budget, capped at 4 GiB each")
    func desktopMemory() {
        let gib = ResourceGovernor.gib
        let examples: [(UInt64, Int)] = [(8, 1), (16, 1), (18, 2), (20, 3), (22, 4), (32, 4), (128, 4)]
        for (host, expected) in examples {
            let limit = ResourceGovernor.memoryCeilingBytes(for: host * gib)
            let size = LinuxDesktopTemplate.memoryGiB(ceilingBytes: limit)
            #expect(size == expected)
            if host >= 16 {
                let guest = ResourceGovernor.Reservation(platform: .linux, guestRAMBytes: UInt64(size) * gib)
                #expect(ResourceGovernor.baselineBytes + 2 * guest.ramBytes <= limit)
            }
        }
    }

    @Test("Build workers stay bounded even with an explicit unbounded CMake invocation")
    func boundedBuild() throws {
        #expect(LinuxPreviewGuest.launch.contains("\"GOMAXPROCS\": \"2\""))
        #expect(LinuxPreviewGuest.launch.contains("\"GOFLAGS\": \"-p=1\""))
        #expect(LinuxPreviewGuest.launch.contains("cmake --build bridge/build --parallel"))
        let adapter = LinuxLiveAdapter()
        let legacy = try adapter.buildStartCommand(instance: "faber-linux", host: nil)
        #expect(legacy.arguments == ["start", "--tty=false", "faber-linux"])
        for desktop in LinuxDesktop.allCases {
            let start = try adapter.buildStartCommand(instance: desktop.defaultDevice, host: nil)
            #expect(start.arguments.contains("--timeout=20m"))
            let capture = try adapter.buildHeadlessCaptureCommand(instance: desktop.defaultDevice, logicalSize: true)
            #expect(capture.displayString.contains("WAYLAND_DISPLAY=wayland-1"))
            #expect(capture.displayString.contains("faber-shell.service"))
            #expect(capture.displayString.contains("grim -s 1 -"))
        }
    }

    @Test("Nested Wayland desktops receive physical US keyboard events in registry-independent order")
    func nestedKeyboard() throws {
        let test = #"""
        import os, sys, socket, struct
        script = sys.argv[1]
        compile(script, "<keyboard>", "exec")
        exec(script.split("keys = None if")[0])
        assert strokes("text", "xyz") == [(45,False),(21,False),(44,False)]
        assert strokes("text", "AbC!") == [(30,True),(48,False),(46,True),(2,True)]
        assert strokes("text", " \t\n") == [(57,False),(15,False),(28,False)]
        assert strokes("key", "ArrowUp") == [(103,False)]
        assert strokes("key", "Escape") == [(1,False)]
        for name,code in [("escape",1), ("ENTER",28), ("return",28), ("tab",15), ("BackSpace",14), ("left",105)]:
            assert strokes("key", name) == [(code,False)]
        assert strokes("key", "A") == [(30,True)]
        for mode,value in [("key","Unknown"),("text","ok🙂")]:
            try: strokes(mode,value)
            except SystemExit: pass
            else: raise AssertionError("reject before dispatch")
        def event(obj, data):
            return struct.pack("II",obj,(8+len(data))<<16)+data
        def global_event(index,name):
            return event(2, struct.pack("II",index,len(name))+name+b"\0"*((-len(name))%4)+struct.pack("I",1))
        class Seat:
            data = global_event(20,b"zwp_virtual_keyboard_manager_v1\0")+global_event(21,b"wl_seat\0")+b"".join(
                event(i,struct.pack("I",0)) for i in [3,7,8])
            events = []
            def settimeout(self, value): pass
            def connect(self,path): assert path == "/mock/wayland-1"
            def recv(self,n):
                n = min(3,n)
                chunk,self.data = self.data[:n],self.data[n:]
                return chunk
            def sendall(self,data):
                if hasattr(self,"remainder"):
                    assert data == self.remainder
                    del self.remainder
                    return
                obj,word = struct.unpack_from("II",data)
                self.events.append((obj,word&65535,data[8:]))
            def sendmsg(self,data,control):
                assert control[0][:2] == (socket.SOL_SOCKET,socket.SCM_RIGHTS)
                self.remainder = data[0][1:]
                return 1
        seat = Seat()
        socket.socket = lambda _: seat
        os.memfd_create = lambda _: os.open(os.devnull,os.O_RDWR)
        os.environ["XDG_RUNTIME_DIR"] = "/mock"
        sys.argv = ["guest","text","aB"]
        exec(script)
        assert not hasattr(seat, "remainder")
        assert [struct.unpack_from("I",p)[0] for i,op,p in seat.events if i==2] == [21,20]
        assert [struct.unpack_from("II",p,4) for i,op,p in seat.events if i==6 and op==1] == [
            (30,1),(30,0),(42,1),(48,1),(48,0),(42,0)]
        """#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", test, LinuxPreviewGuest.keyboard]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test("Virtual keyboard requires the guest seat and an active Sway-bound holder")
    func keyboardStartup() throws {
        let test = #"""
        import os, socket, subprocess, sys, tempfile
        setup = sys.argv[1]
        stubs = '''
        systemctl() {
            if [ "$2" = show ]; then echo 123; return; fi
            test -e "$XDG_RUNTIME_DIR/active"
        }
        systemd-run() {
            test "$4" = --unit=faber-keyboard || return 1
            test "$5" = --property=BindsTo=faber-sway.service || return 1
            test "$6" = --property=After=faber-sway.service || return 1
            test "${10}" = hold || return 1
            test "$MODE" != broken || return 1
            touch "$XDG_RUNTIME_DIR/launched"
            if [ "$MODE" != died ]; then touch "$XDG_RUNTIME_DIR/active"; fi
            if [ "$MODE" = raced ]; then return 1; fi
        }
        swaymsg() {
            if [ "$MODE" = lost ] && [ -f "$XDG_RUNTIME_DIR/settled" ]; then CAP=1; fi
            printf '[{"name":"seat0","capabilities":%s}]' "$CAP"
        }
        sleep() {
            if [ "$1" = 0.10 ]; then touch "$XDG_RUNTIME_DIR/settled"; fi
        }
        '''
        with tempfile.TemporaryDirectory(dir="/tmp") as d:
            os.environ["XDG_RUNTIME_DIR"] = d
            def run(mode="", cap="3"):
                return subprocess.run(["/bin/bash","-c",stubs+setup+"\nexec true"],
                    env=dict(os.environ, MODE=mode, CAP=cap),capture_output=True).returncode
            assert run() != 0
            with socket.socket(socket.AF_UNIX) as server:
                server.bind(f"{d}/sway-ipc.{os.getuid()}.123.sock")
                assert run("broken") != 0
                assert run("died") != 0
                assert run("lost") != 0
                os.unlink(d+"/active")
                os.unlink(d+"/settled")
                assert run("raced") == 0
                assert os.path.exists(d+"/settled")
                os.unlink(d+"/settled")
                os.unlink(d+"/launched")
                assert run() == 0 and not os.path.exists(d+"/launched")
                assert not os.path.exists(d+"/settled")
                assert run(cap="1") != 0
        """#
        #expect(LinuxPreviewGuest.launch.contains("faber-keyboard.service"))
        #expect(!LinuxPreviewGuest.probe.contains("faber-keyboard.service"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", test, LinuxPreviewGuest.keyboardSetup]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test("Desktop capture and direct input share the guarded virtual monitor", arguments: LinuxDesktop.allCases)
    func virtualSeat(_ desktop: LinuxDesktop) throws {
        let adapter = LinuxLiveAdapter()
        func input(_ action: LiveInputAction) throws -> String {
            try adapter.buildInputCommand(instance: desktop.defaultDevice, action: action, host: nil).arguments.last ?? ""
        }
        let tap = try input(.tap(x: 34, y: 52, target: nil))
        let drag = try input(.swipe(x1: 5, y1: 8, x2: 16, y2: 42, durationMs: nil))
        let capture = try adapter.buildCaptureCommand(instance: desktop.defaultDevice, host: nil).arguments.last ?? ""
        let keyboard = try [input(.key(name: "Return")), input(.type(text: "xyz", target: nil))]
        for script in keyboard {
            #expect(script.contains("zwp_virtual_keyboard_manager_v1"))
            #expect(!script.contains("exec wtype"))
        }
        for script in [tap, drag, capture] + keyboard {
            #expect(script.contains("test -f /etc/faber-native-shell"))
            #expect(script.contains("test -S \"$XDG_RUNTIME_DIR/wayland-faber\""))
            #expect(script.contains("export WAYLAND_DISPLAY=wayland-1"))
            #expect(script.contains("faber-shell.service"))
            #expect(!script.contains("ydotool"))
            #expect(!script.contains("/dev/uinput"))
        }
        for script in [tap, drag] {
            #expect(script.contains("zwlr_virtual_pointer_manager_v1"))
            #expect(script.contains("BindsTo=faber-sway.service"))
            #expect(script.contains("until active_pointer && has_pointer"))
            #expect(script.contains("After=faber-sway.service"))
        }
        #expect(!capture.contains("faber-pointer"))
        #expect(tap.contains("cursor set 34 52"))
        #expect(tap.contains("swaymsg -q seat seat0 cursor"))
        #expect(drag.contains("trap 'cursor release button1' EXIT"))
        #expect(drag.contains("cursor set 16 42"))
        #expect(throws: LiveRuntimeError.self) { try input(.tap(x: -0.2, y: 25, target: nil)) }
        #expect(throws: LiveRuntimeError.self) { try input(.swipe(x1: 1, y1: 1, x2: 5, y2: -0.1, durationMs: 100)) }
        #expect(throws: LiveRuntimeError.self) { try input(.tap(x: .infinity, y: 25, target: nil)) }
    }

    @Test("Only this client's sources and shared core can be staged, without following symlinks")
    func sourceFilter() throws {
        let project = try temporaryProject()
        defer { try? FileManager.default.removeItem(at: project) }
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("linux/kde/shortcut.go"),
                                                   withDestinationURL: project.appendingPathComponent("linux/gnome/go.mod"))
        let files = try LinuxDesktopEvidence.sources(for: project, desktop: .kde)
        #expect(files.map(\.lastPathComponent) == ["demo.go", "go.mod", "Makefile", "CMakeLists.txt", "Main.qml", "go.mod"])
        let nested = project.appendingPathComponent("linux/..")
        #expect(LinuxDesktopEvidence.key(for: nested) == LinuxDesktopEvidence.key(for: project))
        #expect(LinuxDesktopEvidence.key(for: project).count == 64)
        let wrong = project.appendingPathComponent("linux")
        #expect(throws: LiveRuntimeError.self) { try LinuxDesktopEvidence.sources(for: wrong, desktop: .kde) }
    }

    @Test("A managed client cannot stand in for the absent default Linux guest")
    func isolateDefault() {
        let executor = MockCommandExecutor { spec in
            RuntimeCommandOutput(exitCode: 0, stdoutString: spec.arguments.first == "list"
                ? "faber-linux-gnome\tRunning\nfaber-linux-kde\tRunning\n" : "limactl version 2.3")
        }
        let backend = LimaBackend(executor: executor, vmRootDirectory: FileManager.default.temporaryDirectory)
        let result = backend.probeDefaultVM()
        #expect(result.vmName == "faber-linux")
        #expect(!result.provisioned)
    }

    @Test("Wrong instance, guest profile, theme and dimensions all fail before copying any file")
    func identity() throws {
        let project = URL(fileURLWithPath: "/unused")
        let executor = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0, stdoutString: "gnome\n") }
        let adapter = LinuxLiveAdapter(executor: executor)
        let kde = LinuxDesktop.kde.defaultDevice
        #expect(throws: LiveRuntimeError.self) { try adapter.inspectDesktop(desktop: .gnome, instance: kde) }
        #expect(throws: LiveRuntimeError.self) {
            try adapter.launchDesktop(desktop: .kde, instance: kde, projectRoot: project, theme: "invalid")
        }
        #expect(throws: LiveRuntimeError.self) {
            try adapter.launchDesktop(desktop: .kde, instance: kde, projectRoot: project, width: -1)
        }
        #expect(executor.executedSpecs.isEmpty)
        #expect(throws: LiveRuntimeError.self) {
            try adapter.launchDesktop(desktop: .kde, instance: kde, projectRoot: project)
        }
        #expect(executor.executedSpecs.count == 1)
        #expect(executor.executedSpecs.first?.arguments.last == LinuxPreviewGuest.identity)
    }

    @Test("Explicit build uses isolated staging, then a relaunch and a read-only probe skip the copy",
          arguments: LinuxDesktop.allCases)
    func launch(_ desktop: LinuxDesktop) throws {
        let project = try temporaryProject()
        defer { try? FileManager.default.removeItem(at: project) }
        let response = proof(desktop, project: project)
        let executor = MockCommandExecutor { spec in
            #expect(spec.executable == "limactl")
            if spec.arguments.first == "copy" {
                #expect(spec.arguments.last == "\(desktop.defaultDevice):/tmp/")
                let staged = URL(fileURLWithPath: spec.arguments[2])
                #expect(FileManager.default.fileExists(atPath: staged.appendingPathComponent("core/client/demo.go").path))
                #expect(FileManager.default.fileExists(atPath: staged.appendingPathComponent("linux/\(desktop.rawValue)/Makefile").path))
                let other = desktop == .kde ? "gnome" : "kde"
                #expect(!FileManager.default.fileExists(atPath: staged.appendingPathComponent("linux/\(other)").path))
                return RuntimeCommandOutput(exitCode: 0)
            }
            #expect(spec.arguments.contains(desktop.defaultDevice))
            if spec.arguments.last == LinuxPreviewGuest.identity {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: desktop.rawValue)
            }
            if spec.arguments.contains(LinuxPreviewGuest.console) {
                let shell = desktop == .gnome ? "gnome-shell" : "plasma"
                let json = response.stdoutString.replacingOccurrences(of: "sway", with: shell)
                    .replacingOccurrences(of: "false", with: "true")
                return RuntimeCommandOutput(exitCode: 0, stdoutString: json)
            }
            return response
        }
        let adapter = LinuxLiveAdapter(executor: executor)
        let live = try adapter.launchDesktop(desktop: desktop, instance: desktop.defaultDevice, projectRoot: project, buildDev: true)
        #expect(executor.executedSpecs.last?.arguments.dropLast().last == "build-dev")
        #expect(live.pid == 42 && live.observedDesktop == "sway" && !live.nativeDesktop)
        #expect(executor.executedSpecs.count == 3)
        let stage = try #require(executor.executedSpecs.first { $0.arguments.first == "copy" })
        #expect(!FileManager.default.fileExists(atPath: stage.arguments[2]))
        let relaunched = try adapter.launchDesktop(desktop: desktop, instance: desktop.defaultDevice, projectRoot: project, rebuild: false)
        #expect(relaunched == live)
        #expect(executor.executedSpecs.last?.arguments.last == "-")
        let measured = try adapter.inspectDesktop(desktop: desktop, instance: desktop.defaultDevice)
        #expect(measured == live)
        #expect(executor.executedSpecs.count == 7)
        #expect(executor.executedSpecs.last?.arguments.contains(LinuxPreviewGuest.probe) == true)
        let console = try adapter.desktopEvidence(desktop: desktop, instance: desktop.defaultDevice, console: true)
        #expect(console.nativeDesktop && console.pid == measured.pid)
        #expect(executor.executedSpecs.suffix(2).first?.arguments.last == LinuxPreviewGuest.identity)
        #expect(executor.executedSpecs.last?.arguments.contains(LinuxPreviewGuest.console) == true)
        #expect(!LinuxPreviewGuest.probe.contains("systemd-run"))
        #expect(!LinuxPreviewGuest.probe.contains("make"))
    }

    @Test("Reject evidence from a different project, a mismatched toolkit, or a false native claim")
    func mismatchedProof() throws {
        let project = URL(fileURLWithPath: "/unused")
        let payload = proof(.kde, project: project).stdoutString
        for output in [payload, payload.replacingOccurrences(of: "kirigami", with: "gtk4"),
                       payload.replacingOccurrences(of: "false", with: "true")] {
            let executor = MockCommandExecutor { spec in
                RuntimeCommandOutput(exitCode: 0, stdoutString: spec.arguments.last == LinuxPreviewGuest.identity ? "kde" : output)
            }
            let adapter = LinuxLiveAdapter(executor: executor)
            #expect(throws: LiveRuntimeError.self) {
                try adapter.launchDesktop(desktop: .kde, instance: LinuxDesktop.kde.defaultDevice,
                                          projectRoot: output == payload ? project.appendingPathComponent("other") : project,
                                          rebuild: false)
            }
        }
    }

    @Test("The managed console checks session identity without requiring GTK or Kirigami accessibility")
    func consoleDoesNotRequireAX() throws {
        let console = LinuxPreviewGuest.console
        let start = try #require(console.range(of: "def native_window("))
        let end = try #require(console.range(of: "def evidence(console=False):"))
        let code = #"""
        import sys
        sys.modules["gi"] = None
        class Path:
            def __init__(self, path): assert path == "/proc/42/environ"
            def read_bytes(self): return environment
        def overview_active(): return overview
        exec(sys.argv[1])
        for desktop in ("gnome", "kde"):
            overview = False
            environment = b"WAYLAND_DISPLAY=wayland-faber\0XDG_SESSION_TYPE=wayland\0XDG_CURRENT_DESKTOP=" + desktop.upper().encode()
            assert native_window(42, console=True)
            try:
                native_window(42)
                raise AssertionError("Inspection ran without AT-SPI")
            except ModuleNotFoundError: pass
            overview = True
            assert native_window(42, console=True)
            if desktop == "gnome": assert not native_window(42)
            environment = environment.replace(b"wayland-faber", b"wayland-1")
            assert not native_window(42, console=True)
        """#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", code, String(console[start.lowerBound..<end.lowerBound])]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(console.contains("result = evidence(console=True)"))
        #expect(!LinuxPreviewGuest.probe.contains("console=True"))
        #expect(!LinuxPreviewGuest.launch.contains("console=True"))
    }

    @Test("Only a new GNOME seat is centered, and a missing compositor socket fails closed")
    func pointerStartup() throws {
        let launch = LinuxPreviewGuest.launch
        let start = try #require(launch.range(of: "if native and desktop == \"gnome\" and not main_pid"))
        let end = try #require(launch.range(of: "run(\"systemd-run\"", range: start.upperBound..<launch.endIndex))
        let setup = launch[start.lowerBound..<end.lowerBound]
        let code = #"""
        import os, socket, subprocess, tempfile
        from pathlib import Path
        native, desktop = True, "gnome"
        def main_pid(name):
            assert name == "faber-pointer.service"
            return active
        def run(shell, flags, script):
            assert flags == "-ec"
            subprocess.run([shell, "-xec", script], check=True, stderr=subprocess.PIPE)
        def stub(name, body):
            path = Path(name)
            path.write_text("#!/bin/sh\n" + body)
            path.chmod(0o700)
        with tempfile.TemporaryDirectory(dir="/tmp") as temp:
            os.chdir(temp)
            os.environ.pop("SWAYSOCK", None)
            os.environ.update(XDG_RUNTIME_DIR=temp, PATH=temp + ":/usr/bin:/bin")
            expected = f"{temp}/sway-ipc.{os.getuid()}.42.sock"
            stub("systemctl", 'if [ "$2" = show ]; then echo 42; else test -e active; fi')
            stub("systemd-run", r'''printf '%s\0' "$SWAYSOCK" "$@" > launch
            echo start >> actions
            touch active
            exit 1''')
            stub("swaymsg", '''if [ "$1" = -r ]; then
                echo '[{"name":"seat0","capabilities":1}]'
            else
                echo "$@" >> actions
            fi''')
            actions = Path("actions")
            active = 0
            try:
                exec(setup)
                raise AssertionError("accepted missing IPC socket")
            except subprocess.CalledProcessError as error:
                assert error.returncode == 1
                assert error.stderr.decode().splitlines()[-1].endswith("test -S " + expected)
            launch = Path("launch")
            assert not actions.exists() and not launch.exists()
            with socket.socket(socket.AF_UNIX) as server:
                server.bind(expected)
                exec(setup)
                args = launch.read_bytes().decode().split("\0")
                assert args == [expected, "--user", "--quiet", "--collect", "--unit=faber-pointer",
                                "--property=BindsTo=faber-sway.service", "--property=After=faber-sway.service",
                                "/usr/bin/python3", "-c", sys.argv[2], ""]
                launch.unlink()
                assert actions.read_text().splitlines() == ["start", "-q seat seat0 cursor set 720 450"]
                actions.unlink()
                active = 123
                exec(setup)
                assert not actions.exists() and not launch.exists()
            os.chdir("/")
        """#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", "import sys; setup = sys.argv[1]\n" + code, String(setup), LinuxPreviewGuest.virtualPointer]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test("Only a verified GNOME launch may dismiss the startup overview, at most twice")
    func startupOverview() throws {
        let launch = LinuxPreviewGuest.launch
        let start = try #require(launch.range(of: "def dismiss_startup_overview():"))
        let end = try #require(launch.range(of: "    if evidence():", range: start.upperBound..<launch.endIndex))
        let recovery = String(launch[start.lowerBound..<end.lowerBound])
        let code = """
        import subprocess
        class Path:
            def __init__(self, value): pass
            def __truediv__(self, value): return self
            def readlink(self): return "expected"
        class time:
            def sleep(value): pass
        def main_pid(name): return 42
        def verify_shell(): calls.append("verified")
        def run(*args):
            assert args[-3:] == ("OverviewActive", "b", "false")
            calls.append("dismissed")
        unit = "test"
        def exercise(native, desktop, visible, binary):
            global calls
            calls = []
            overview_active = lambda: visible
        """ + "\n" + recovery.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n") + "\n" + """
            return calls
        assert exercise(True, "gnome", True, "expected") == ["verified", "dismissed"] * 2
        assert exercise(True, "gnome", False, "expected") == []
        assert exercise(True, "gnome", None, "expected") == []
        assert exercise(True, "gnome", True, "different") == []
        assert exercise(False, "gnome", True, "expected") == []
        assert exercise(True, "kde", True, "expected") == []
        def missing(self): raise FileNotFoundError()
        Path.readlink = missing
        assert exercise(True, "gnome", True, "expected") == []
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", code]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test("An unavailable GNOME overview cannot certify a visible client")
    func overviewEvidence() throws {
        let probe = LinuxPreviewGuest.probe
        let start = try #require(probe.range(of: "def overview_active():"))
        let end = try #require(probe.range(of: "def evidence(console=False):"))
        let code = """
        import subprocess
        desktop = "gnome"
        class CheckedEnvironment(Exception): pass
        def Path(_): raise CheckedEnvironment()
        def run(*args):
            if isinstance(reply, Exception): raise reply
            return reply
        \(probe[start.lowerBound..<end.lowerBound])
        for reply in ["b true", "b false", "unknown", OSError(), subprocess.SubprocessError()]:
            expected = {"b true": True, "b false": False}.get(reply)
            assert overview_active() is expected
            try:
                assert native_window(42) is False
                assert expected is not False
            except CheckedEnvironment:
                assert expected is False
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", code]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(LinuxPreviewGuest.launch.contains("cursor set 720 450"))
        #expect(!LinuxPreviewGuest.probe.contains("cursor set"))
    }

    @Test("Inspection never changes GNOME overview state or starts the compositor")
    func shellProbe() {
        #expect(LinuxPreviewGuest.probe.contains("get-property"))
        #expect(!LinuxPreviewGuest.probe.contains("set-property"))
        #expect(LinuxPreviewGuest.launch.contains("set-property"))
        #expect(LinuxPreviewGuest.probe.contains("SO_PEERCRED"))
        #expect(LinuxPreviewGuest.probe.contains("org.kde.plasmashell"))
        #expect(LinuxPreviewGuest.probe.contains("org.kde.KWin"))
        #expect(LinuxPreviewGuest.probe.contains("org.gnome.Shell"))
        #expect(LinuxPreviewGuest.probe.contains("get_process_id()"))
        #expect(LinuxPreviewGuest.probe.contains("XDG_CURRENT_DESKTOP="))
        #expect(LinuxPreviewGuest.probe.contains("Atspi.StateType.SHOWING"))
    }

    @Test("Native evidence must identify the matching desktop shell", arguments: LinuxDesktop.allCases)
    func nativeProof(_ desktop: LinuxDesktop) throws {
        let expected = desktop == .gnome ? "gnome-shell" : "plasma"
        let payload = proof(desktop, project: URL(fileURLWithPath: "/project")).stdoutString
        for name in ["gnome-shell", "plasma", "unknown"] {
            for native in [true, false] {
                let output = payload.replacingOccurrences(of: "sway", with: name)
                    .replacingOccurrences(of: "false", with: String(native))
                let executor = MockCommandExecutor { spec in
                    RuntimeCommandOutput(exitCode: 0, stdoutString: spec.arguments.last == LinuxPreviewGuest.identity
                        ? desktop.rawValue : output)
                }
                let adapter = LinuxLiveAdapter(executor: executor)
                if native && name == expected {
                    let result = try adapter.inspectDesktop(desktop: desktop, instance: desktop.defaultDevice)
                    #expect(result.nativeDesktop && result.observedDesktop == expected)
                } else {
                    #expect(throws: LiveRuntimeError.self) {
                        try adapter.inspectDesktop(desktop: desktop, instance: desktop.defaultDevice)
                    }
                }
            }
        }
    }

    @Test("KDE never uses GNOME appearance settings and each session stops only its own guest",
          arguments: LinuxDesktop.allCases)
    func lifecycle(_ desktop: LinuxDesktop) throws {
        let executor = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) }
        let adapter = LinuxLiveAdapter(executor: executor)
        let theme = try adapter.buildThemeCommand(instance: desktop.defaultDevice, theme: .dark, host: nil)
        #expect(theme.displayString.contains("gsettings") == (desktop == .gnome))
        #expect(theme.displayString.contains("BreezeDark") == (desktop == .kde))
        let session = try adapter.start(options: LiveStartOptions(device: desktop.defaultDevice))
        _ = try adapter.stop(sessionId: session.sessionId, host: nil)
        #expect(executor.executedSpecs.last?.arguments.contains(desktop.defaultDevice) == true)
    }

    @Test("Dev profile TargetProvisioner defaultName('linux') isolates to dev-faber-linux and decodeInventoryGuests rejects invalid UTF-8")
    func devProfileLinuxDefaultNameAndStrictUTF8Decode() throws {
        let vmRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: vmRoot) }
        let exec = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 1) }
        let provisioner = TargetProvisioner(executor: exec, vmRoot: vmRoot, availableBytes: { .max })
        let devReceipt = FaberRuntimeProfile.$currentOverride.withValue(.dev) {
            provisioner.provision(platform: "linux", execute: false)
        }
        let stableReceipt = FaberRuntimeProfile.$currentOverride.withValue(.stable) {
            provisioner.provision(platform: "linux", execute: false)
        }
        #expect(devReceipt.name == "dev-faber-linux")
        #expect(stableReceipt.name == "faber-linux")
        let devSettings = FaberRuntimeProfile.$currentOverride.withValue(.dev) {
            MachineProvisionSettings.defaultSettings(for: .linux)
        }
        #expect(devSettings.vmName == "dev-faber-linux")
        let rejectedExplicitStable = FaberRuntimeProfile.$currentOverride.withValue(.dev) {
            provisioner.provision(platform: "linux", name: "faber-linux", execute: false)
        }
        #expect(rejectedExplicitStable.status == "usage")
        #expect(rejectedExplicitStable.exitCode == 2)

        struct Guest: Decodable { let name: String; let status: String }
        #expect(LimaBackend.decodeInventoryGuests(Data([0xFF, 0xFE, 0xFD]), as: Guest.self) == nil)
        let utf16JSON = try #require(#"{"name":"faber-linux","status":"Stopped"}"#.data(using: .utf16LittleEndian))
        #expect(LimaBackend.decodeInventoryGuests(utf16JSON, as: Guest.self) == nil)
    }
}
