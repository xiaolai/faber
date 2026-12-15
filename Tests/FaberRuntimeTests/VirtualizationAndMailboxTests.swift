import FaberRuntime
import Foundation
import Testing

@Suite("FaberRuntime Phase 2: VirtioFSMailbox, gvproxy, Linux & macOS Live Adapters")
struct VirtualizationAndMailboxTests {
    // MARK: - VirtioFSMailbox Security & Round-Trip

    @Test("VirtioFSMailbox performs atomic request/response round-trip inside canonical root")
    func mailboxRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-mailbox-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let mailbox = try VirtioFSMailbox(rootDirectory: tmp)
        try mailbox.initializeDirectories()

        let req = MailboxRequest(
            id: "req-001",
            action: "navigate",
            routeId: "settings",
            deepLink: "gravitas://settings?theme=dark",
            fixture: "Populated",
            theme: .dark,
            payload: ["source": "unit-test"]
        )
        let reqURL = try mailbox.enqueueRequest(req)
        #expect(FileManager.default.fileExists(atPath: reqURL.path))

        let pending = try mailbox.listPendingRequests()
        #expect(pending.count == 1)
        #expect(pending[0].id == "req-001")
        #expect(pending[0].routeId == "settings")

        let resp = MailboxResponse(
            requestId: "req-001",
            ok: true,
            detail: "Navigated cleanly",
            artifactRelativePath: "artifacts/shot.png",
            metadata: ["ms": "42"]
        )
        _ = try mailbox.writeResponse(resp)
        let loaded = try mailbox.readResponse(requestId: "req-001")
        #expect(loaded == resp)
        #expect(try mailbox.readResponse(requestId: "nonexistent") == nil)
    }

    @Test("VirtioFSMailbox rejects path traversal, absolute paths, control chars, and symlinks")
    func mailboxSecurityRejection() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-mailbox-sec-\(UUID().uuidString)", isDirectory: true)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-outside-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: outside)
        }

        try Data("secret-outside".utf8).write(to: outside)
        let mailbox = try VirtioFSMailbox(rootDirectory: tmp)
        try mailbox.initializeDirectories()

        // 1. Traversal & malformed paths
        let maliciousPaths = [
            "",
            "/etc/passwd",
            "~/secret.json",
            "../outside.txt",
            "requests/../../etc/passwd",
            "requests/./foo.json",
            "requests//foo.json",
            "requests\\foo.json",
            "requests/bad\0name.json",
        ]
        for bad in maliciousPaths {
            #expect(throws: LiveRuntimeError.self) {
                _ = try mailbox.resolveSafeURL(relativePath: bad)
            }
        }

        // 2. Symlink leaf file inside responses/ -> O_NOFOLLOW + lstat rejection on read AND write
        let symlinkLeaf = mailbox.responsesDirectory.appendingPathComponent("evil.json")
        try FileManager.default.createSymbolicLink(at: symlinkLeaf, withDestinationURL: outside)
        #expect(throws: LiveRuntimeError.self) {
            _ = try mailbox.readFileSafely(relativePath: "responses/evil.json")
        }
        #expect(throws: LiveRuntimeError.self) {
            _ = try mailbox.writeFileAtomically(relativePath: "responses/evil.json", data: Data("overwrite".utf8))
        }

        // 3. Symlinked intermediate directory inside root
        let outsideDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-outside-dir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outsideDir) }

        let symlinkSubdir = mailbox.rootDirectory.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: symlinkSubdir, withDestinationURL: outsideDir)
        #expect(throws: LiveRuntimeError.self) {
            _ = try mailbox.resolveSafeURL(relativePath: "escape/pwned.json")
        }

        // 4. Malicious request ID rejected
        let badReq = MailboxRequest(id: "../escape", action: "navigate")
        #expect(throws: LiveRuntimeError.self) {
            _ = try mailbox.enqueueRequest(badReq)
        }
    }

    // MARK: - gvproxy Network Configuration

    @Test("GVProxyNetworkConfig validates and constructs deterministic local & SSH argv")
    func gvproxyConfigValidationAndArgv() throws {
        let cfg = GVProxyNetworkConfig(
            socketPath: "/tmp/faber-gvproxy.sock",
            forwards: [
                GVProxyPortForward(hostPort: 5173, guestPort: 5173),
                GVProxyPortForward(hostAddress: "127.0.0.1", hostPort: 8080, guestPort: 80, protocolKind: "tcp"),
            ],
            mtu: 1500,
            sshPort: 2222
        )
        let local = try cfg.buildCommandSpec()
        #expect(local.executable == "gvproxy")
        #expect(local.arguments.contains("-listen-vfkit"))
        #expect(local.arguments.contains("unixgram:///tmp/faber-gvproxy.sock"))
        #expect(local.arguments.contains("127.0.0.1:5173:198.18.127.2:5173"))

        let remote = try cfg.buildCommandSpec(host: "remote-build-mac")
        #expect(remote.executable == "/usr/bin/ssh")
        #expect(remote.arguments.contains("remote-build-mac"))

        // Invalid port rejected
        let badPort = GVProxyNetworkConfig(
            socketPath: "/tmp/gv.sock",
            forwards: [GVProxyPortForward(hostPort: 70_000, guestPort: 80)]
        )
        #expect(throws: LiveRuntimeError.self) {
            _ = try badPort.validate()
        }
    }

    // MARK: - LinuxLiveAdapter (Lima + VZLinuxBootLoader + Remote SSH)

    @Test("LinuxVMConfigurationSpec validates CPU, memory, kernelPath, and display bounds")
    func linuxVMConfigValidation() throws {
        let valid = LinuxVMConfigurationSpec(
            instanceName: "faber-linux-dev",
            cpuCount: 4,
            memoryGiB: 4,
            kernelPath: "/opt/faber/vmlinux"
        )
        try valid.validate()

        let badCPU = LinuxVMConfigurationSpec(cpuCount: 0, kernelPath: "/opt/faber/vmlinux")
        #expect(throws: LiveRuntimeError.self) { try badCPU.validate() }

        let emptyKernel = LinuxVMConfigurationSpec(kernelPath: "   ")
        #expect(throws: LiveRuntimeError.self) { try emptyKernel.validate() }
    }

    @Test("LinuxLiveAdapter builds Lima & SSH commands and executes full lifecycle")
    func linuxAdapterCommandBuildersAndLifecycle() throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let mock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/homebrew/bin/\(spec.arguments.first ?? "limactl")\n")
            }
            if spec.executable == "sysctl" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            if spec.executable == "limactl" && spec.arguments.contains("grim") {
                return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }

        let adapter = LinuxLiveAdapter(executor: mock)
        #expect(adapter.isImplemented == true)

        let cap = adapter.probe(host: nil)
        #expect(cap.implemented == true)
        #expect(cap.available == true)

        // Command builders
        let startCmd = try adapter.buildStartCommand(instance: "ubuntu-wayland", host: "build-mini")
        #expect(startCmd.executable == "/usr/bin/ssh")
        #expect(startCmd.arguments.last?.contains("'limactl' 'start' '--tty=false' 'ubuntu-wayland'") == true)

        let themeCmd = try adapter.buildThemeCommand(instance: "ubuntu-wayland", theme: .dark, host: nil)
        #expect(themeCmd.executable == "limactl")
        #expect(themeCmd.arguments.last == "prefer-dark")

        let openCmd = try adapter.buildOpenURLCommand(instance: "ubuntu-wayland", url: "gravitas://home", host: nil)
        #expect(openCmd.arguments == ["shell", "ubuntu-wayland", "--", "xdg-open", "gravitas://home"])

        let tapCmd = try adapter.buildInputCommand(instance: "ubuntu-wayland", action: .tap(x: 100, y: 200, target: nil), host: nil)
        #expect(tapCmd.arguments.contains("ydotool"))

        let capCmd = try adapter.buildCaptureCommand(instance: "ubuntu-wayland", host: "build-mini")
        #expect(capCmd.executable == "/usr/bin/ssh")
        #expect(capCmd.arguments.last?.contains("'grim' '-'") == true)

        // Full lifecycle
        let session = try adapter.start(options: LiveStartOptions(device: "ubuntu-wayland", posture: .desktop))
        #expect(session.platform == .linux)
        #expect(session.device == "ubuntu-wayland")

        let route = RouteManifest.starter(app: "Gravitas").routes[0]
        let navReceipt = try adapter.navigate(route: route, deepLink: "gravitas://home", fixture: "Populated", theme: .dark, session: session)
        #expect(navReceipt.ok)

        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-linux-cap-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpOut) }
        let capReceipt = try adapter.capture(outputPath: tmpOut.path, session: session)
        #expect(capReceipt.ok)
        #expect(capReceipt.bytes == fakePNG.count)

        let stopReceipt = try adapter.stop(sessionId: session.sessionId, host: nil)
        #expect(stopReceipt.ok)
    }

    @Test("LinuxLiveAdapter supports headless Wayland/grim capture via Lima with LiveSessionManager.snapshot")
    func linuxHeadlessWaylandSnapshotViaLima() throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])
        let mock = MockCommandExecutor { spec in
            if spec.executable == "limactl",
               spec.arguments.contains("mochie-linux"),
               spec.arguments.last?.contains("grim -") == true {
                return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
            }
            return RuntimeCommandOutput(exitCode: 1, stdout: Data(), stderr: Data("unexpected".utf8))
        }

        let adapter = LinuxLiveAdapter(executor: mock)
        let headlessCmd = try adapter.buildHeadlessCaptureCommand(
            instance: "mochie-linux",
            waylandDisplay: "wayland-0",
            host: nil
        )
        #expect(headlessCmd.executable == "limactl")
        #expect(headlessCmd.arguments.prefix(4) == ["shell", "mochie-linux", "--", "sh"])
        #expect(headlessCmd.arguments.last?.contains("WAYLAND_DISPLAY=\"wayland-0\"") == true)
        #expect(headlessCmd.arguments.last?.contains("exec grim -") == true)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lima-snap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let outPNG = tmpDir.appendingPathComponent("mochie-linux.png")

        let manager = LiveSessionManager(
            executor: mock,
            sessionsFileURL: tmpDir.appendingPathComponent("sessions.json")
        )
        let receipt = try manager.snapshot(
            platform: .linux,
            outputPath: outPNG.path,
            theme: .dark,
            waylandDisplay: "wayland-0",
            host: nil,
            device: "mochie-linux"
        )
        #expect(receipt.ok)
        #expect(receipt.platform == .linux)
        #expect(receipt.bytes == fakePNG.count)
        #expect(FileManager.default.fileExists(atPath: outPNG.path))
    }

    // MARK: - MacOSLiveAdapter (VZMacOS, 2-VM EULA Guard, APFS CoW, Mailbox, Remote Mini)

    @Test("MacOSEULAGuard enforces 2-VM concurrent macOS limit")
    func macOSEULAGuardLimit() throws {
        try MacOSEULAGuard.validateCanStart(activeMacOSVMCount: 0)
        try MacOSEULAGuard.validateCanStart(activeMacOSVMCount: 1)

        #expect(throws: LiveRuntimeError.self) {
            try MacOSEULAGuard.validateCanStart(activeMacOSVMCount: 2)
        }
        #expect(throws: LiveRuntimeError.self) {
            try MacOSEULAGuard.validateCanStart(activeMacOSVMCount: 3)
        }
        #expect(throws: LiveRuntimeError.self) {
            try MacOSEULAGuard.validateCanStart(activeMacOSVMCount: -1)
        }
    }

    @Test("APFSCoWCloner clones files via clonefile(2) and rejects symlinks")
    func apfsCoWCloner() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cow-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let src = tmp.appendingPathComponent("base.img")
        let dst = tmp.appendingPathComponent("cloned.img")
        let payload = Data("faber-apfs-cow-payload".utf8)
        try payload.write(to: src)

        try APFSCoWCloner.clone(source: src, destination: dst)
        #expect(try Data(contentsOf: dst) == payload)

        // Existing destination rejected
        #expect(throws: LiveRuntimeError.self) {
            try APFSCoWCloner.clone(source: src, destination: dst)
        }

        // Symlink source rejected
        let link = tmp.appendingPathComponent("link.img")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: src)
        #expect(throws: LiveRuntimeError.self) {
            try APFSCoWCloner.clone(source: link, destination: tmp.appendingPathComponent("dst2.img"))
        }
    }

    @Test("MacOSLiveAdapter enforces 2-VM EULA guard locally, supports remote SSH offload and VirtioFS mailbox")
    func macOSAdapterLifecycleAndBuilders() throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // 1. EULA guard blocks 3rd local VM when 2 tart VMs are running
        let twoRunningMock = MockCommandExecutor { spec in
            if spec.executable == "tart" && spec.arguments == ["list"] {
                return RuntimeCommandOutput(
                    exitCode: 0,
                    stdoutString: "local vm-a running\nlocal vm-b running\n"
                )
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let guardedAdapter = MacOSLiveAdapter(executor: twoRunningMock)
        #expect(throws: LiveRuntimeError.self) {
            _ = try guardedAdapter.start(options: LiveStartOptions(device: "vm-c"))
        }

        // 2. Remote macOS build mini offload (--host remote-build-mac)
        let remoteMock = MockCommandExecutor { spec in
            if spec.executable == "/usr/bin/ssh", let cmd = spec.arguments.last {
                if cmd.contains("sw_vers") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "26.0\n")
                }
                if cmd.contains("/bin/cat") {
                    return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
                }
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let remoteAdapter = MacOSLiveAdapter(executor: remoteMock)
        #expect(remoteAdapter.isImplemented == true)

        let remoteSession = try remoteAdapter.start(options: LiveStartOptions(host: "remote-build-mac"))
        #expect(remoteSession.host == "remote-build-mac")
        #expect(remoteSession.metadata["mode"] == "remote-host")
        #expect(remoteSession.metadata["macosVersion"] == "26.0")

        let route = RouteManifest.starter(app: "Gravitas").routes[0]
        let navReceipt = try remoteAdapter.navigate(
            route: route,
            deepLink: "gravitas://home?theme=dark",
            fixture: "Populated",
            theme: .dark,
            session: remoteSession
        )
        #expect(navReceipt.ok)
        #expect(navReceipt.commands.count == 2)

        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-macos-cap-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpOut) }
        let capReceipt = try remoteAdapter.capture(outputPath: tmpOut.path, session: remoteSession)
        #expect(capReceipt.ok)
        #expect(capReceipt.bytes == fakePNG.count)

        // 3. VirtioFSMailbox navigation dispatch
        let mailboxDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-macos-mb-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mailboxDir) }

        let mbSession = LiveSession(
            sessionId: "macos-mb-1",
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-15T00:00:00Z",
            metadata: ["mailboxPath": mailboxDir.path]
        )
        let mbNav = try remoteAdapter.navigate(
            route: route,
            deepLink: "gravitas://home",
            fixture: "Empty",
            theme: .light,
            session: mbSession
        )
        #expect(mbNav.ok)
        #expect(mbNav.artifactPath != nil)
        let mailbox = try VirtioFSMailbox(rootDirectory: mailboxDir)
        let pending = try mailbox.listPendingRequests()
        #expect(pending.count == 1)
        #expect(pending[0].routeId == route.id)
    }
}
