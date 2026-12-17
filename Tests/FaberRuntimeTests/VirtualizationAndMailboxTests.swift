import FaberRuntime
import Foundation
import Testing
@testable import FaberCLI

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
        #expect(themeCmd.arguments.prefix(4) == ["shell", "ubuntu-wayland", "--", "sh"])
        #expect(themeCmd.arguments.last?.contains("XDG_RUNTIME_DIR") == true)
        #expect(themeCmd.arguments.last?.contains("DBUS_SESSION_BUS_ADDRESS") == true)
        #expect(themeCmd.arguments.last?.contains("WAYLAND_DISPLAY") == true)
        #expect(themeCmd.arguments.last?.contains("gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark'") == true)

        let openCmd = try adapter.buildOpenURLCommand(instance: "ubuntu-wayland", url: "gravitas://home", host: nil)
        #expect(openCmd.arguments.prefix(4) == ["shell", "ubuntu-wayland", "--", "sh"])
        #expect(openCmd.arguments.last?.contains("WAYLAND_DISPLAY") == true)
        #expect(openCmd.arguments.last?.contains("xdg-open 'gravitas://home'") == true)

        let tapCmd = try adapter.buildInputCommand(instance: "ubuntu-wayland", action: .tap(x: 100, y: 200, target: nil), host: nil)
        #expect(tapCmd.arguments.last?.contains("ydotool mousemove --absolute -x 100 -y 200 && ydotool click 0xC0") == true)

        let swipeCmd = try adapter.buildInputCommand(
            instance: "ubuntu-wayland",
            action: .swipe(x1: 10, y1: 20, x2: 300, y2: 400, durationMs: 250),
            host: nil
        )
        #expect(swipeCmd.arguments.last?.contains("ydotool mousemove --absolute -x 10 -y 20 && ydotool click 0x40 && ydotool mousemove --absolute -x 300 -y 400 && ydotool click 0x80") == true)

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

    @Test("MacOSLiveAdapter resolves --bundle-id CGWindowID and captures via screencapture -x -o -l <WIN_ID>")
    func macOSBundleIdWindowTargetedCapture() throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x42, 0x43])

        let adapter = MacOSLiveAdapter(executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) })

        // 1. Resolve command safely passes bundle ID via environment (never interpolated into source)
        let localResolve = try adapter.buildResolveWindowIDCommand(bundleId: "com.lixiaolai.mochie", host: nil)
        #expect(localResolve.executable == "/usr/bin/swift")
        #expect(localResolve.environment["FABER_TARGET_BUNDLE_ID"] == "com.lixiaolai.mochie")

        let remoteResolve = try adapter.buildResolveWindowIDCommand(bundleId: "com.lixiaolai.mochie", host: "remote-build-mac")
        #expect(remoteResolve.executable == "/usr/bin/ssh")
        #expect(remoteResolve.arguments.last?.contains("FABER_TARGET_BUNDLE_ID='com.lixiaolai.mochie'") == true)

        // Malicious bundle ID rejected
        #expect(throws: LiveRuntimeError.self) {
            _ = try adapter.buildResolveWindowIDCommand(bundleId: "com.bad;rm -rf /", host: nil)
        }

        // 2. Window-targeted screencapture command uses -x -o -l <WIN_ID>
        let winCap = try adapter.buildCaptureCommand(outputPath: "/tmp/out.png", host: nil, windowID: 4821)
        #expect(winCap.executable == "/usr/sbin/screencapture")
        #expect(winCap.arguments == ["-x", "-o", "-l", "4821", "-t", "png", "/tmp/out.png"])

        let remoteWinCap = try adapter.buildCaptureCommand(outputPath: "/tmp/out.png", host: "remote-build-mac", windowID: 4821)
        #expect(remoteWinCap.executable == "/usr/bin/ssh")
        #expect(remoteWinCap.arguments.last?.contains("'-x' '-o' '-l' '4821' '-t' 'png'") == true)

        // 3. End-to-end remote capture with bundleId resolves window ID and runs -x -o -l 4821
        let remoteMock = MockCommandExecutor { spec in
            if spec.executable == "/usr/bin/ssh", let cmd = spec.arguments.last {
                if cmd.contains("sw_vers") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "26.0\n")
                }
                if cmd.contains("FABER_TARGET_BUNDLE_ID") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "4821\n")
                }
                if cmd.contains("/bin/cat") {
                    return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
                }
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let remoteAdapter = MacOSLiveAdapter(executor: remoteMock)
        let session = try remoteAdapter.start(
            options: LiveStartOptions(host: "remote-build-mac", bundleId: "com.lixiaolai.mochie")
        )
        #expect(session.metadata["bundleId"] == "com.lixiaolai.mochie")

        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-macos-win-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpOut) }
        let cap = try remoteAdapter.capture(outputPath: tmpOut.path, session: session)
        #expect(cap.ok)
        #expect(cap.bytes == fakePNG.count)
        #expect(cap.note?.contains("bundleId=com.lixiaolai.mochie") == true)
        #expect(cap.note?.contains("windowID=4821") == true)
        #expect(remoteMock.executedSpecs.contains(where: { $0.arguments.last?.contains("'-l' '4821'") == true }))
    }

    @Test("LiveSessionManager.captureMatrix supports --bundle-id, --settle-ms, and emits state-matrix.json")
    func captureMatrixEmitsStateMatrixManifest() throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x77, 0x88])
        let mock = MockCommandExecutor { spec in
            if spec.executable == "/usr/bin/ssh", let cmd = spec.arguments.last {
                if cmd.contains("FABER_TARGET_BUNDLE_ID") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "9001\n")
                }
                if cmd.contains("/bin/cat") {
                    return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
                }
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-matrix-manifest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let outDir = tmp.appendingPathComponent("out", isDirectory: true)
        let manager = LiveSessionManager(executor: mock, sessionsFileURL: tmp.appendingPathComponent("sessions.json"))

        let manifest = RouteManifest(
            version: "1.0",
            app: "Mochie",
            deepLinkScheme: "mochie",
            routes: [
                RouteDefinition(
                    id: "home",
                    title: "Home",
                    group: "Primary",
                    deepLink: "mochie://home",
                    fixtures: [],
                    platforms: [.macos, .web]
                ),
            ],
            flows: []
        )
        let report = try manager.captureMatrix(
            manifest: manifest,
            routeSelector: "home",
            platforms: [.macos],
            themes: [.light, .dark],
            fixture: "Populated",
            outputDirectory: outDir,
            host: "remote-build-mac",
            bundleId: "com.lixiaolai.mochie",
            settleMs: 10
        )

        #expect(report.ok)
        #expect(report.captures.count == 2)
        guard let manifestPath = report.manifestPath else {
            Issue.record("Expected state-matrix.json manifestPath on LiveCaptureMatrixReport")
            return
        }
        #expect(FileManager.default.fileExists(atPath: manifestPath))

        let data = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
        let decoded = try JSONDecoder().decode(StateMatrixManifest.self, from: data)
        #expect(decoded.app == "Mochie")
        #expect(decoded.bundleId == "com.lixiaolai.mochie")
        #expect(decoded.settleMs == 10)
        #expect(decoded.ok == true)
        #expect(decoded.cellCount == 2)
        #expect(decoded.cells.allSatisfy { $0.bundleId == "com.lixiaolai.mochie" && $0.sha256.count == 64 && $0.bytes == fakePNG.count })
    }

    @Test("CLIParser parses --bundle-id and --settle-ms for live start, capture, snapshot, and flow")
    func cliParserBundleIdAndSettleMs() throws {
        let capCmd = try CLIParser.parse([
            "live", "capture", "home",
            "--repo", "/tmp/mochie",
            "--platforms", "macos",
            "--themes", "light,dark",
            "--out", "/tmp/out",
            "--bundle-id", "com.lixiaolai.mochie",
            "--settle-ms", "750",
            "--json",
        ])
        if case .live(.capture(_, _, _, _, _, _, _, _, _, _, let bundleId, let settleMs, let allowHostWindow, let verifyVisual, let json)) = capCmd {
            #expect(bundleId == "com.lixiaolai.mochie")
            #expect(settleMs == 750)
            #expect(allowHostWindow == false)
            #expect(verifyVisual == false)
            #expect(json == true)
        } else {
            Issue.record("Expected .live(.capture) command")
        }

        let snapCmd = try CLIParser.parse([
            "live", "snapshot",
            "--platform", "macos",
            "--out", "/tmp/snap.png",
            "--bundle-id", "com.lixiaolai.mochie",
            "--url", "https://app.mochie.cn",
            "--allow-host-window",
            "--verify",
        ])
        if case .live(.snapshot(_, _, _, _, _, _, _, _, let bundleId, let snapURL, _, let allowHostWindow, let verifyVisual, _)) = snapCmd {
            #expect(bundleId == "com.lixiaolai.mochie")
            #expect(snapURL == "https://app.mochie.cn")
            #expect(allowHostWindow == true)
            #expect(verifyVisual == true)
        } else {
            Issue.record("Expected .live(.snapshot) command")
        }

        let flowCmd = try CLIParser.parse([
            "live", "flow", "home-to-settings",
            "--repo", "/tmp/mochie",
            "--platform", "macos",
            "--out", "/tmp/flow",
            "--bundle-id", "com.lixiaolai.mochie",
            "--settle-ms", "250",
            "--verify",
        ])
        if case .live(.flow(_, _, _, _, _, _, _, _, _, let bundleId, let settleMs, let allowHostWindow, let verifyVisual, _)) = flowCmd {
            #expect(bundleId == "com.lixiaolai.mochie")
            #expect(settleMs == 250)
            #expect(allowHostWindow == false)
            #expect(verifyVisual == true)
        } else {
            Issue.record("Expected .live(.flow) command")
        }

        let axCmd = try CLIParser.parse([
            "live", "ax-tree",
            "--platform", "windows",
            "--host", "faber@127.0.0.1",
            "--port", "2222",
            "--proxy-jump", "m4-runner",
            "--process", "Mochie",
            "--max-depth", "6",
            "--json",
        ])
        if case .live(.axTree(let platform, let process, _, let maxDepth, _, let host, let port, let proxyJump, _, let json)) = axCmd {
            #expect(platform == .windows)
            #expect(process == "Mochie")
            #expect(maxDepth == 6)
            #expect(host == "faber@127.0.0.1")
            #expect(port == 2222)
            #expect(proxyJump == "m4-runner")
            #expect(json == true)
        } else {
            Issue.record("Expected .live(.axTree) command")
        }

        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse([
                "live", "capture", "home",
                "--repo", "/tmp/mochie",
                "--platforms", "macos",
                "--out", "/tmp/out",
                "--settle-ms", "-5",
            ])
        }
    }

    @Test("MacOSLiveAdapter activates tray-first bundleId and optional route URL when no on-screen window exists, then retries capture once")
    func macOSActivateOnNoWindowRetry() throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x24, 0x25])
        final class RetryState: @unchecked Sendable {
            var resolveAttempts = 0
            var activated = false
        }

        // 1. First resolve finds no window -> open -b im.mochie.app + open mochie://route/auth -> retry finds 7712
        // Must use native CoreGraphics/AppKit localWindowIDResolver (never spawning /usr/bin/swift -e on host == nil).
        let state = RetryState()
        let mock = MockCommandExecutor { spec in
            if spec.executable == "/usr/bin/swift" {
                Issue.record("Local macOS window resolution must not spawn /usr/bin/swift subprocesses")
            }
            if spec.executable == "/usr/bin/open", spec.arguments.contains("-b"), spec.arguments.contains("im.mochie.app") {
                state.activated = true
                return RuntimeCommandOutput(exitCode: 0)
            }
            if spec.executable == "/usr/sbin/screencapture",
               let outPath = spec.arguments.last,
               spec.arguments.contains("7712") {
                try? fakePNG.write(to: URL(fileURLWithPath: outPath))
                return RuntimeCommandOutput(exitCode: 0)
            }
            return RuntimeCommandOutput(exitCode: 0)
        }

        let adapter = MacOSLiveAdapter(
            executor: mock,
            activationSettleMilliseconds: 0,
            localWindowIDResolver: { _ in
                state.resolveAttempts += 1
                return state.activated ? 7712 : nil
            }
        )
        let activateCmd = try adapter.buildActivateBundleCommand(bundleId: "im.mochie.app", host: nil)
        #expect(activateCmd.executable == "/usr/bin/open")
        #expect(activateCmd.arguments == ["--env", "FABER_CAPTURE=1", "-b", "im.mochie.app"])

        let session = LiveSession(
            sessionId: "macos-tray-1",
            platform: .macos,
            device: "im.mochie.app",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-16T00:00:00Z",
            metadata: [
                "bundleId": "im.mochie.app",
                "currentURL": "mochie://route/auth?fixture=Populated&theme=light",
                "allowHostWindow": "1",
            ]
        )

        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-macos-retry-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpOut) }

        let cap = try adapter.capture(outputPath: tmpOut.path, session: session)
        #expect(cap.ok)
        #expect(cap.bytes == fakePNG.count)
        #expect(state.resolveAttempts == 2)
        #expect(!mock.executedSpecs.contains(where: { $0.executable == "/usr/bin/swift" }))
        #expect(mock.executedSpecs.contains(where: {
            $0.executable == "/usr/bin/open" && $0.arguments == ["--env", "FABER_CAPTURE=1", "-b", "im.mochie.app"]
        }))
        #expect(mock.executedSpecs.contains(where: {
            $0.executable == "/usr/bin/open" && $0.arguments == ["mochie://route/auth?fixture=Populated&theme=light"]
        }))
        #expect(mock.executedSpecs.contains(where: {
            $0.executable == "/usr/sbin/screencapture" && $0.arguments.contains("7712")
        }))

        // 2. When retry still finds no window, throw cleanly after single retry (2 resolve attempts total)
        final class AlwaysEmptyState: @unchecked Sendable {
            var resolveAttempts = 0
        }
        let emptyState = AlwaysEmptyState()
        let failingMock = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) }
        let failingAdapter = MacOSLiveAdapter(
            executor: failingMock,
            activationSettleMilliseconds: 0,
            localWindowIDResolver: { _ in
                emptyState.resolveAttempts += 1
                return nil
            }
        )
        #expect(throws: LiveRuntimeError.self) {
            _ = try failingAdapter.capture(outputPath: tmpOut.path, session: session)
        }
        #expect(emptyState.resolveAttempts == 2)
    }

    @Test("LinuxLiveAdapter checks limactl list, starts stopped VM, skips already-running start, and surfaces actionable grim/Wayland errors")
    func linuxStartsStoppedInstanceAndFormatsMissingWaylandErrors() throws {
        // 1. Stopped VM triggers `limactl start --tty=false faber-linux`; Running VM skips start
        final class LimaState: @unchecked Sendable {
            var status = "Stopped"
            var startCount = 0
        }
        let state = LimaState()
        let lifecycleMock = MockCommandExecutor { spec in
            if spec.executable == "limactl" && spec.arguments.prefix(2) == ["list", "--format"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "faber-linux\t\(state.status)\n")
            }
            if spec.executable == "limactl" && spec.arguments == ["start", "--tty=false", "faber-linux"] {
                state.startCount += 1
                state.status = "Running"
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
        }

        let adapter = LinuxLiveAdapter(executor: lifecycleMock)
        _ = try adapter.start(options: LiveStartOptions(device: "faber-linux"))
        #expect(state.startCount == 1)

        _ = try adapter.start(options: LiveStartOptions(device: "faber-linux"))
        #expect(state.startCount == 1)

        // 2. Missing grim (exit 127) surfaces LiveRuntimeError.missingTool with actionable install hint
        let missingGrimMock = MockCommandExecutor { spec in
            if spec.executable == "limactl" && spec.arguments.contains("shell") {
                return RuntimeCommandOutput(exitCode: 127, stdoutString: "", stderrString: "sh: 1: exec: grim: not found\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "faber-linux\tRunning\n")
        }
        let missingGrimAdapter = LinuxLiveAdapter(executor: missingGrimMock)
        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-linux-err-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpOut) }
        do {
            _ = try missingGrimAdapter.capture(outputPath: tmpOut.path, session: nil)
            Issue.record("Expected missingTool error when grim is absent")
        } catch let error as LiveRuntimeError {
            if case .missingTool(let plat, let tool, let detail) = error {
                #expect(plat == .linux)
                #expect(tool == "grim")
                #expect(detail.contains("weston"))
            } else {
                Issue.record("Unexpected error case: \(error)")
            }
        }

        // 3. Missing compositor socket surfaces actionable LiveRuntimeError.invalidInput
        let noCompositorMock = MockCommandExecutor { spec in
            if spec.executable == "limactl" && spec.arguments.contains("shell") {
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "failed to connect to a compositor\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "faber-linux\tRunning\n")
        }
        let noCompositorAdapter = LinuxLiveAdapter(executor: noCompositorMock)
        do {
            _ = try noCompositorAdapter.capture(outputPath: tmpOut.path, session: nil)
            Issue.record("Expected invalidInput error when Wayland compositor is not running")
        } catch let error as LiveRuntimeError {
            #expect(error.localizedDescription.contains("Wayland compositor"))
        }
    }

    @Test("LinuxLiveAdapter self-heals ydotoold socket/uinput on tap & swipe, keeps wtype for text/key, and surfaces actionable ydotoold errors")
    func linuxAdapterYdotoolBootstrapAndErrors() throws {
        let okMock = MockCommandExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let adapter = LinuxLiveAdapter(executor: okMock)

        let tapCmd = try adapter.buildInputCommand(
            instance: "faber-linux",
            action: .tap(x: 320, y: 433, target: nil),
            host: nil
        )
        let tapScript = tapCmd.arguments.last ?? ""
        #expect(tapScript.contains("YDOTOOL_SOCKET"))
        #expect(tapScript.contains("/dev/uinput"))
        #expect(tapScript.contains("systemctl --user reset-failed ydotool.service"))
        #expect(tapScript.contains("ydotoold --socket-path="))
        #expect(tapScript.contains("ydotool mousemove --absolute -x 320 -y 433 && ydotool click 0xC0"))

        let swipeCmd = try adapter.buildInputCommand(
            instance: "faber-linux",
            action: .swipe(x1: 12, y1: 34, x2: 560, y2: 780, durationMs: 250),
            host: nil
        )
        let swipeScript = swipeCmd.arguments.last ?? ""
        #expect(swipeScript.contains("YDOTOOL_SOCKET"))
        #expect(swipeScript.contains("ydotool mousemove --absolute -x 12 -y 34 && ydotool click 0x40 && ydotool mousemove --absolute -x 560 -y 780 && ydotool click 0x80"))

        let typeCmd = try adapter.buildInputCommand(
            instance: "faber-linux",
            action: .type(text: "hello", target: nil),
            host: nil
        )
        let typeScript = typeCmd.arguments.last ?? ""
        #expect(typeScript.contains("wtype -- 'hello'"))
        #expect(!typeScript.contains("YDOTOOL_SOCKET"))

        let keyCmd = try adapter.buildInputCommand(
            instance: "faber-linux",
            action: .key(name: "Return"),
            host: nil
        )
        let keyScript = keyCmd.arguments.last ?? ""
        #expect(keyScript.contains("wtype -k 'Return'"))
        #expect(!keyScript.contains("YDOTOOL_SOCKET"))

        // Actionable error when ydotoold socket is unavailable (exit code 2)
        let missingDaemonMock = MockCommandExecutor { _ in
            RuntimeCommandOutput(
                exitCode: 2,
                stdoutString: "",
                stderrString: "failed to connect socket `/run/user/501/.ydotool_socket': No such file or directory\nPlease check if ydotoold is running.\n"
            )
        }
        let failingAdapter = LinuxLiveAdapter(executor: missingDaemonMock)
        do {
            _ = try failingAdapter.input(action: .tap(x: 320, y: 433, target: nil), session: nil)
            Issue.record("Expected invalidInput error when ydotoold socket is missing")
        } catch let error as LiveRuntimeError {
            #expect(error.localizedDescription.contains("ydotool daemon is unavailable"))
            #expect(error.localizedDescription.contains("chmod 0666 /dev/uinput"))
        }

        // Repository Lima template must write 99-faber-uinput.rules so it sorts after Ubuntu's 80-uinput.rules
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // FaberRuntimeTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let yamlURL = repoRoot.appendingPathComponent("stacks/linux/faber-linux.yaml")
        let yamlText = try String(contentsOf: yamlURL, encoding: .utf8)
        #expect(yamlText.contains("/etc/udev/rules.d/99-faber-uinput.rules"))
        #expect(yamlText.contains("udevadm trigger /dev/uinput"))
    }

    @Test("Decision #254: MacOSLiveAdapter refuses host-desktop hijack by default across start, navigate, input, and capture unless --allow-host-window is passed")
    func macOSRefusesHostHijackByDefault() throws {
        final class SpyState: @unchecked Sendable {
            var expectOptInHostCalls = false
        }
        let spyState = SpyState()

        let hostSpyMock = MockCommandExecutor { spec in
            let bin = URL(fileURLWithPath: spec.executable).lastPathComponent
            if bin == "which" {
                let tool = spec.arguments.first ?? ""
                if tool == "tart" || tool == "gvproxy" {
                    return RuntimeCommandOutput(exitCode: 127, stdoutString: "", stderrString: "\(tool): not found")
                }
                if tool == "screencapture" {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/sbin/screencapture\n")
                }
                return RuntimeCommandOutput(exitCode: 127, stdoutString: "", stderrString: "\(tool): not found")
            }
            if bin == "sysctl" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            if bin == "tart" {
                return RuntimeCommandOutput(exitCode: 127, stdoutString: "", stderrString: "tart: not found")
            }
            if !spyState.expectOptInHostCalls,
               bin == "open"
                || bin == "osascript"
                || bin == "defaults"
                || bin == "cliclick"
                || bin == "screencapture"
                || bin == "swift" {
                Issue.record("Forbidden host desktop side effect executed without --allow-host-window: \(spec.displayString)")
            }
            return RuntimeCommandOutput(exitCode: 0)
        }

        let adapter = MacOSLiveAdapter(executor: hostSpyMock, activationSettleMilliseconds: 0)
        let cap = adapter.probe(host: nil)
        #expect(cap.available == false)
        #if FABER_APP_STORE
        #expect(cap.notes?.contains("Virtualization.framework") == true)
        #else
        #expect(cap.notes?.contains("faber vm setup macos") == true)
        #endif

        // 1. start without tart or allowHostWindow refuses cleanly
        do {
            _ = try adapter.start(options: LiveStartOptions(bundleId: "im.mochie.app"))
            Issue.record("Expected start to refuse host desktop without --allow-host-window")
        } catch let err as LiveRuntimeError {
            #expect(err.localizedDescription.contains("faber vm setup macos"))
            #expect(err.localizedDescription.contains("--allow-host-window"))
        }

        // 2. navigate / input / capture on non-opt-in local session also refuse cleanly with zero host calls
        let ephemeralLocalSession = LiveSession(
            sessionId: "macos-ephemeral",
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "local",
            status: "ephemeral",
            startedAt: "2026-12-16T00:00:00Z",
            metadata: ["bundleId": "im.mochie.app"]
        )
        let route = RouteManifest.starter(app: "Mochie").routes[0]

        #expect(throws: LiveRuntimeError.self) {
            _ = try adapter.navigate(route: route, deepLink: "mochie://route/auth", fixture: nil, theme: .dark, session: ephemeralLocalSession)
        }
        #expect(throws: LiveRuntimeError.self) {
            _ = try adapter.input(action: .tap(x: 10, y: 10, target: nil), session: ephemeralLocalSession)
        }
        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-no-hijack-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpOut) }
        #expect(throws: LiveRuntimeError.self) {
            _ = try adapter.capture(outputPath: tmpOut.path, session: ephemeralLocalSession)
        }

        // 3. Explicit allowHostWindow opt-in permits local-window session
        spyState.expectOptInHostCalls = true
        let optInSession = try adapter.start(options: LiveStartOptions(bundleId: "im.mochie.app", allowHostWindow: true))
        #expect(optInSession.metadata["mode"] == "local-window")
        #expect(optInSession.metadata["allowHostWindow"] == "1")
    }

    @Test("LocalVMManager status, list, setup, start, and stop orchestrate macOS, Linux, and Windows isolated VMs")
    func localVMManagerLifecycleAndIsolation() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-vm-root-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        final class VMState: @unchecked Sendable {
            var tartCloned = false
            var tartRunning = false
            var qemuRunning = false
        }
        let state = VMState()

        let mock = MockCommandExecutor { spec in
            let bin = URL(fileURLWithPath: spec.executable).lastPathComponent
            if bin == "which" {
                let tool = spec.arguments.first ?? ""
                if ["tart", "limactl", "qemu-system-aarch64", "qemu-img"].contains(tool) {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/homebrew/bin/\(tool)\n")
                }
                return RuntimeCommandOutput(exitCode: 127)
            }
            if bin == "sysctl" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            if bin == "tart" {
                if spec.arguments == ["--version"] { return RuntimeCommandOutput(exitCode: 0, stdoutString: "2.22.0\n") }
                if spec.arguments == ["list", "--format", "name"] {
                    return RuntimeCommandOutput(
                        exitCode: 0,
                        stdoutString: state.tartCloned ? "faber-macos\n" : ""
                    )
                }
                if spec.arguments == ["list"] {
                    return RuntimeCommandOutput(
                        exitCode: 0,
                        stdoutString: state.tartCloned ? "local\tfaber-macos\t50\t20\t\(state.tartRunning ? "running" : "stopped")\n" : ""
                    )
                }
                if spec.arguments.first == "clone" {
                    state.tartCloned = true
                    return RuntimeCommandOutput(exitCode: 0)
                }
                if spec.arguments.first == "run" {
                    state.tartRunning = true
                    return RuntimeCommandOutput(exitCode: 0)
                }
                if spec.arguments.first == "stop" {
                    state.tartRunning = false
                    return RuntimeCommandOutput(exitCode: 0)
                }
            }
            if bin == "limactl" {
                if spec.arguments == ["--version"] { return RuntimeCommandOutput(exitCode: 0, stdoutString: "2.3.0\n") }
                if spec.arguments.first == "list" {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "faber-linux\tRunning\taarch64\t4\t4GiB\t100GiB\n")
                }
            }
            if bin == "qemu-system-aarch64" {
                if spec.arguments == ["--version"] { return RuntimeCommandOutput(exitCode: 0, stdoutString: "QEMU emulator 9.2.0\n") }
                state.qemuRunning = true
                if let pidIdx = spec.arguments.firstIndex(of: "-pidfile"), pidIdx + 1 < spec.arguments.count {
                    try? "999999".write(to: URL(fileURLWithPath: spec.arguments[pidIdx + 1]), atomically: true, encoding: .utf8)
                }
                return RuntimeCommandOutput(exitCode: 0)
            }
            if bin == "qemu-img" {
                if spec.arguments == ["--version"] { return RuntimeCommandOutput(exitCode: 0, stdoutString: "qemu-img 9.2.0\n") }
                if spec.arguments.first == "create", spec.arguments.count >= 4 {
                    let diskPath = spec.arguments[3]
                    try? Data(repeating: 0, count: 1024).write(to: URL(fileURLWithPath: diskPath))
                    return RuntimeCommandOutput(exitCode: 0)
                }
            }
            return RuntimeCommandOutput(exitCode: 0)
        }

        let vmManager = LocalVMManager(executor: mock, vmRootDirectory: tmpRoot)

        // 1. Initial status lists macos, linux, windows with isolated VM metadata.
        let initialStatus = vmManager.status()
        #expect(initialStatus.vms.map(\.platform) == [.macos, .linux, .windows])
        #expect(initialStatus.vms.allSatisfy { $0.hostIsolation == "isolated-vm" })
        #expect(initialStatus.vms.first(where: { $0.platform == .linux })?.state == "running")
        #expect(initialStatus.vms.first(where: { $0.platform == .macos })?.provisioned == false)

        // 2. Setup macOS & Windows VMs cleanly in isolated vmRoot.
        let macSetup = try vmManager.setup(platform: .macos)
        #expect(macSetup.ok)
        #expect(macSetup.backend == "tart")
        #expect(macSetup.commands.contains(where: { $0.contains("tart clone") }))

        let winSetup = try vmManager.setup(platform: .windows)
        #expect(winSetup.ok)
        #expect(winSetup.backend == "qemu-hvf")
        #expect(FileManager.default.fileExists(atPath: tmpRoot.appendingPathComponent("windows/faber-windows.json").path))
        #expect(FileManager.default.fileExists(atPath: tmpRoot.appendingPathComponent("windows/faber-windows.qcow2").path))

        // 3. Start & stop isolated macOS & Windows VMs cleanly.
        let macStart = try vmManager.start(platform: .macos)
        #expect(macStart.ok && macStart.state == "running")
        let macStop = try vmManager.stop(platform: .macos)
        #expect(macStop.ok && macStop.state == "stopped")

        let winStart = try vmManager.start(platform: .windows)
        #expect(winStart.ok && winStart.state == "running")
        #expect(state.qemuRunning == true)

        let listReport = vmManager.list()
        #expect(listReport.vms.contains(where: { $0.platform == .macos && $0.vmName == "faber-macos" }))
        #expect(listReport.vms.contains(where: { $0.platform == .linux && $0.vmName == "faber-linux" }))
    }

    @Test("CLIParser parses Wave 2 live input/pins/runners/status and build/spike/gate/audit options cleanly")
    func cliParserWave2CommandsAndFlags() throws {
        // 1. live status --platform --no-probe --fast --json
        let statusCmd = try CLIParser.parse([
            "live", "status", "--platform", "web,ios", "--no-probe", "--fast", "--json",
        ])
        if case .live(.status(_, let platforms, let probe, let fast, let json)) = statusCmd {
            #expect(platforms == [.web, .ios])
            #expect(probe == false)
            #expect(fast == true)
            #expect(json == true)
        } else {
            Issue.record("Expected .live(.status)")
        }

        // 2. live key, swipe, wait, install
        let keyCmd = try CLIParser.parse(["live", "key", "home", "--platform", "ios", "--allow-host-window", "--json"])
        if case .live(.key(let p, let name, _, _, _, _, let allowHost, let json)) = keyCmd {
            #expect(p == .ios && name == "home" && allowHost == true && json == true)
        } else {
            Issue.record("Expected .live(.key)")
        }

        let swipeCmd = try CLIParser.parse([
            "live", "swipe", "--platform", "android", "--x1", "100", "--y1", "600", "--x2", "100", "--y2", "150", "--duration-ms", "300", "--json",
        ])
        if case .live(.swipe(let p, let x1, let y1, let x2, let y2, let ms, _, _, _, _, _, let json)) = swipeCmd {
            #expect(p == .android && x1 == 100 && y1 == 600 && x2 == 100 && y2 == 150 && ms == 300 && json == true)
        } else {
            Issue.record("Expected .live(.swipe)")
        }

        let waitCmd = try CLIParser.parse(["live", "wait", "--platform", "web", "--ms", "450", "--json"])
        if case .live(.wait(let p, let ms, _, _, _, _, let json)) = waitCmd {
            #expect(p == .web && ms == 450 && json == true)
        } else {
            Issue.record("Expected .live(.wait)")
        }

        let installCmd = try CLIParser.parse(["live", "install", "/tmp/App.apk", "--platform", "android", "--device", "emu-1", "--json"])
        if case .live(.install(let p, let path, let dev, _, _, _, let json)) = installCmd {
            #expect(p == .android && path == "/tmp/App.apk" && dev == "emu-1" && json == true)
        } else {
            Issue.record("Expected .live(.install)")
        }

        // 3. live pins & runners subcommands
        let pinAddCmd = try CLIParser.parse([
            "live", "pins", "add", "--platform", "macos", "--x", "0.25", "--y", "0.75", "--note", "Clipped", "--route", "settings", "--theme", "dark", "--posture", "desktop", "--json",
        ])
        if case .live(.pins(.add(let p, let x, let y, let note, let routeId, _, let theme, let posture, let json))) = pinAddCmd {
            #expect(p == .macos && x == 0.25 && y == 0.75 && note == "Clipped" && routeId == "settings" && theme == .dark && posture == .desktop && json == true)
        } else {
            Issue.record("Expected .live(.pins(.add))")
        }

        let runnersSetCmd = try CLIParser.parse([
            "live", "runners", "set", "windows", "--transport", "ssh", "--host", "win-box", "--device", "win11", "--enabled", "true", "--notes", "Lab", "--json",
        ])
        if case .live(.runners(.setProfile(let p, let transport, let host, _, let device, let enabled, let notes, let json))) = runnersSetCmd {
            #expect(p == .windows && transport == .ssh && host == "win-box" && device == "win11" && enabled == true && notes == "Lab" && json == true)
        } else {
            Issue.record("Expected .live(.runners(.setProfile))")
        }

        // 4. build --appearance, spike init/build, gate, audit
        let buildCmd = try CLIParser.parse(["build", "faber.json", "--targets", "apple", "--out", "/tmp/out", "--appearance", "light,dark", "--json"])
        if case .build(_, _, _, _, let appearances, let json) = buildCmd {
            #expect(appearances == [.defaultLight, .dark] && json == true)
        } else {
            Issue.record("Expected .build")
        }

        let spikeBuildCmd = try CLIParser.parse(["spike", "build", "faber.ui.json", "--targets", "macos,web", "--strict", "--json"])
        if case .spike(.buildSpike(_, _, _, _, let strictTargets, let json)) = spikeBuildCmd {
            #expect(strictTargets == true && json == true)
        } else {
            Issue.record("Expected .spike(.buildSpike)")
        }

        let gateCmd = try CLIParser.parse(["gate", "./out", "--changed-only", "--git-ref", "origin/main", "--baseline", "b.json", "--json"])
        if case .gate(_, _, _, _, let changedOnly, let gitRef, let baselinePath, let json) = gateCmd {
            #expect(changedOnly == true && gitRef == "origin/main" && baselinePath == "b.json" && json == true)
        } else {
            Issue.record("Expected .gate")
        }

        let auditCmd = try CLIParser.parse([
            "audit", "./spike", "--targets", "linux,windows", "--allow-local-headless", "--cells", "home,chat", "--lima-instance", "faber-linux", "--windows-transport", "ssh", "--json",
        ])
        if case .audit(_, _, _, _, _, _, let allowLocalHeadless, let cells, let limaInstance, _, _, _, _, _, let windowsTransport, let json) = auditCmd {
            #expect(allowLocalHeadless == true && cells == ["home", "chat"] && limaInstance == "faber-linux" && windowsTransport == "ssh" && json == true)
        } else {
            Issue.record("Expected .audit")
        }
    }

    @Test("Wave 3: Linux AT-SPI2 axTree, macOS guest mailbox/remote axTree & isolation, VM templates, and live ax-tree CLI parser")
    func wave3VirtualizationAXTreeAndTemplates() throws {
        // 1. LinuxLiveAdapter AT-SPI2 axTree + parser
        let linuxAXJSON = """
        {"automationId":"main_win","name":"Demo Linux","controlType":"frame","bounds":{"x":0,"y":0,"width":1280,"height":800},"isEnabled":true,"hasKeyboardFocus":true,"children":[{"automationId":"linux_cta","name":"Submit","controlType":"push button","bounds":{"x":50,"y":100,"width":120,"height":40},"isEnabled":true,"hasKeyboardFocus":false,"children":[]}]}
        """
        let linuxMock = MockCommandExecutor { spec in
            if spec.executable == "limactl" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: linuxAXJSON)
            }
            return RuntimeCommandOutput(exitCode: 0)
        }
        let linuxAdapter = LinuxLiveAdapter(executor: linuxMock)
        let linuxCmd = try linuxAdapter.buildAXTreeCommand(instance: "faber-linux", process: "demo", title: "Main", maxDepth: 4, host: nil)
        #expect(linuxCmd.executable == "limactl")
        #expect(linuxCmd.arguments.prefix(4) == ["shell", "faber-linux", "--", "sh"])
        let linuxSession = LiveSession(
            sessionId: "linux-w3",
            platform: .linux,
            device: "faber-linux",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-16T00:00:00Z",
            metadata: ["limaInstance": "faber-linux"]
        )
        let linuxAX = try linuxAdapter.axTree(process: "demo", title: "Main", maxDepth: 4, session: linuxSession)
        #expect(linuxAX.ok && linuxAX.platform == .linux)
        #expect(linuxAX.tree.findTarget("linux_cta")?.bounds.centerPoint.x == 110)

        // 2. LocalVMManager bundled faber-linux.yaml + Windows Autounattend.xml provisioning
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-w3-vm-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)

        let vmMock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/homebrew/bin/\(spec.arguments.first ?? "tool")\n")
            }
            if spec.executable == "limactl" && spec.arguments.prefix(2) == ["list", "--format"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            if spec.executable == "qemu-img" && spec.arguments.first == "create",
               let qcowPath = spec.arguments.dropLast().last {
                FileManager.default.createFile(atPath: qcowPath, contents: Data("QCOW".utf8))
            }
            return RuntimeCommandOutput(exitCode: 0)
        }
        let vmManager = LocalVMManager(executor: vmMock, vmRootDirectory: tmpRoot)
        let bundledLinuxYAML = LocalVMManager.resolveBundledLinuxTemplatePath()
        #expect(bundledLinuxYAML?.hasSuffix("stacks/linux/faber-linux.yaml") == true)
        let linuxSetup = try vmManager.setup(platform: .linux)
        #expect(linuxSetup.commands.contains { $0.contains("stacks/linux/faber-linux.yaml") })
        _ = try vmManager.setup(platform: .windows)
        #expect(FileManager.default.fileExists(atPath: tmpRoot.appendingPathComponent("windows/Autounattend.xml").path))

        // 3. MacOSLiveAdapter axTree: refuses host desktop without allowHostWindow (Decision #254),
        //    builds SSH faber-macos-guest/osascript command for remote host, and round-trips over VirtioFSMailbox
        let macAdapter = MacOSLiveAdapter(executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) })
        let unsafeHostSession = LiveSession(
            sessionId: "mac-local-denied",
            platform: .macos,
            device: "im.mochie.app",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-16T00:00:00Z",
            metadata: ["mode": "local-window", "bundleId": "im.mochie.app"]
        )
        #expect(throws: LiveRuntimeError.self) {
            _ = try macAdapter.axTree(bundleId: "im.mochie.app", maxDepth: 4, session: unsafeHostSession)
        }

        let remoteMacCmd = try macAdapter.buildAXTreeCommand(bundleId: "im.mochie.app", title: "Home", maxDepth: 4, host: "faber-remote-mac.example")
        #expect(remoteMacCmd.executable == "/usr/bin/ssh")
        #expect(remoteMacCmd.arguments.contains("faber-remote-mac.example"))

        let mailboxRoot = tmpRoot.appendingPathComponent("mailbox", isDirectory: true)
        let mailbox = try VirtioFSMailbox(rootDirectory: mailboxRoot)
        try mailbox.initializeDirectories()
        let guestJSON = #"{"automationId":"mac_app","name":"Mochie","controlType":"AXApplication","bounds":{"x":0,"y":0,"width":1000,"height":700},"isEnabled":true,"hasKeyboardFocus":true,"children":[{"automationId":"new_chat_btn","name":"New Chat","controlType":"AXButton","bounds":{"x":20,"y":60,"width":160,"height":36},"isEnabled":true,"hasKeyboardFocus":false,"children":[]}]}"#
        let mbSession = LiveSession(
            sessionId: "mac-mb-1",
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-16T00:00:00Z",
            metadata: ["mailboxPath": mailboxRoot.path, "bundleId": "im.mochie.app"]
        )
        let responder = DispatchQueue(label: "test.mailbox.responder")
        responder.asyncAfter(deadline: .now() + 0.08) {
            if let reqs = try? mailbox.listPendingRequests() {
                for req in reqs where req.action == "ax-tree" {
                    let resp = MailboxResponse(
                        requestId: req.id,
                        ok: true,
                        detail: "Captured guest AX tree",
                        metadata: ["stdout": guestJSON]
                    )
                    _ = try? mailbox.writeResponse(resp)
                }
            }
        }
        let macAX = try macAdapter.axTree(bundleId: "im.mochie.app", maxDepth: 4, session: mbSession)
        #expect(macAX.ok && macAX.host == "vm://faber-macos")
        #expect(macAX.tree.findTarget("new_chat_btn")?.name == "New Chat")

        // 4. CLIParser parses `live ax-tree` Wave 3 flags across all options
        let axCmd = try CLIParser.parse([
            "live", "ax-tree", "--platform", "ios", "--process", "im.mochie.app", "--title", "Settings",
            "--max-depth", "5", "--device", "sim-1", "--host", "faber-remote-mac.example", "--port", "2222",
            "--proxy-jump", "faber-jump-proxy.example", "--allow-host-window", "--json",
        ])
        if case .live(.axTree(let p, let proc, let title, let depth, let dev, let host, let port, let jump, let allowHost, let json)) = axCmd {
            #expect(p == .ios && proc == "im.mochie.app" && title == "Settings" && depth == 5 && dev == "sim-1" && host == "faber-remote-mac.example" && port == 2222 && jump == "faber-jump-proxy.example" && allowHost == true && json == true)
        } else {
            Issue.record("Expected .live(.axTree)")
        }
    }

    @Test("MacOSLiveAdapter theme command avoids System Events osascript (-1743) and navigate tolerates defaults exit 1")
    func macOSThemeCommandUsesDefaultsAndNeverFailsNavigate() throws {
        var executedSpecs: [RuntimeCommandSpec] = []
        let mock = MockCommandExecutor { spec in
            executedSpecs.append(spec)
            if spec.displayString.contains("defaults") {
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "Domain/default pair does not exist")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "", stderrString: "")
        }
        let adapter = MacOSLiveAdapter(executor: mock, activationSettleMilliseconds: 0)

        let darkCmd = try adapter.buildThemeCommand(theme: .dark, bundleId: "im.mochie.app", host: "remote-mac")
        #expect(darkCmd.executable == "/usr/bin/ssh")
        #expect(!darkCmd.displayString.contains("osascript"))
        #expect(!darkCmd.displayString.contains("System Events"))
        #expect(darkCmd.displayString.contains("/usr/bin/defaults"))
        #expect(darkCmd.displayString.contains("im.mochie.app"))
        #expect(darkCmd.displayString.contains("AppleInterfaceStyle"))

        let lightCmd = try adapter.buildThemeCommand(theme: .light, bundleId: "im.mochie.app", host: "remote-mac")
        #expect(!lightCmd.displayString.contains("osascript"))
        #expect(lightCmd.displayString.contains("delete"))

        let session = LiveSession(
            sessionId: "macos-remote-test",
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "remote-mac",
            status: "running",
            startedAt: "2026-12-16T00:00:00Z",
            metadata: ["mode": "remote-host", "bundleId": "im.mochie.app"]
        )
        let route = RouteDefinition(
            id: "auth",
            title: "Auth",
            group: "Onboarding",
            deepLink: "mochie://route/auth",
            fixtures: [RouteFixture(name: "Populated")],
            platforms: [.macos]
        )
        let receipt = try adapter.navigate(
            route: route,
            deepLink: "mochie://route/auth?fixture=Populated&theme=light",
            fixture: "Populated",
            theme: .light,
            session: session
        )
        #expect(receipt.ok)
        #expect(executedSpecs.count == 2)
        #expect(executedSpecs[0].displayString.contains("/usr/bin/defaults"))
        #expect(executedSpecs[1].displayString.contains("/usr/bin/open"))
    }
}
