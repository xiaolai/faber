import FaberProtocol
import Foundation
import Synchronization
import Testing
@testable import FaberRuntime

@Suite("AI-Agent 10x Speedup P0+P1 Runtime Tests")
struct SpeedupP0P1Tests {
    private final class CountingExecutor: RuntimeCommandExecutor, @unchecked Sendable {
        private let lock = NSLock()
        private var _specs: [RuntimeCommandSpec] = []
        private let handler: @Sendable (RuntimeCommandSpec, Int) -> RuntimeCommandOutput

        init(_ handler: @escaping @Sendable (RuntimeCommandSpec, Int) -> RuntimeCommandOutput) {
            self.handler = handler
        }

        var specs: [RuntimeCommandSpec] {
            lock.withLock { _specs }
        }

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            let idx = lock.withLock { () -> Int in
                let i = _specs.count
                _specs.append(spec)
                return i
            }
            return handler(spec, idx)
        }
    }

    @Test("SSHCommandBuilder injects ControlMaster multiplexing and creates 0o700 ssh dir")
    func sshControlMasterOptionsAndDirectory() throws {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-ssh-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        SSHCommandBuilder.ensureControlDirectory(homeDirectory: tempHome)
        let sshDir = tempHome.appendingPathComponent(".faber/ssh")
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: sshDir.path, isDirectory: &isDir) && isDir.boolValue)
        let attrs = try FileManager.default.attributesOfItem(atPath: sshDir.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o700)

        let target = try SSHConnectionSpec.parse("runner.local")
        let cmd = SSHCommandBuilder.wrapRawCommand("echo hi", target: target)
        #expect(cmd.executable == "/usr/bin/ssh")
        #expect(cmd.arguments.contains("ControlMaster=auto"))
        #expect(cmd.arguments.contains("ControlPersist=10m"))
        #expect(cmd.arguments.contains("ControlPath=\(FaberEnvironment.current.sshControlPathTemplate)"))
    }

    @Test("MacOSLiveAdapter remote capture collapses screencapture+cat+rm into 1 SSH invocation with EXIT trap")
    func macOSRemoteOneShotCapture() throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])
        let exec = CountingExecutor { _, _ in
            RuntimeCommandOutput(exitCode: 0, stdout: fakePNG)
        }
        let adapter = MacOSLiveAdapter(executor: exec, activationSettleMilliseconds: 0)
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-oneshot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: outURL) }

        let session = LiveSession(
            sessionId: "macos-test",
            platform: .macos,
            device: "mini-01",
            posture: .desktop,
            host: "mini-01",
            status: "running",
            startedAt: "2026-12-21T00:00:00Z",
            metadata: ["mode": "remote-host"]
        )
        let receipt = try adapter.capture(outputPath: outURL.path, session: session)
        #expect(receipt.ok)
        #expect(exec.specs.count == 1)
        let remoteScript = try #require(exec.specs.first?.arguments.last)
        #expect(remoteScript.contains("trap 'rm -f \"$tmp\"' EXIT"))
        #expect(remoteScript.contains("/usr/sbin/screencapture"))
        #expect(remoteScript.contains("/bin/cat \"$tmp\""))
        #expect(try Data(contentsOf: outURL) == fakePNG)
    }

    @Test("DesktopObservationDriver caches Windows dpiScale per session and invalidates on close")
    func desktopWindowsDPICache() throws {
        let healthJSON = #"{"ok":true,"agentVersion":"1","osVersion":"Win11","arch":"arm64","dpiScale":2.0,"theme":"light","dotnetVersion":"8"}"#
        let axJSON = #"{"automationId":"root","name":"Win","controlType":"Window","bounds":{"x":0,"y":0,"width":400,"height":300},"isEnabled":true,"hasKeyboardFocus":false,"children":[]}"#
        let healthCalls = Mutex(0)
        let exec = CountingExecutor { spec, _ in
            let full = spec.displayString
            if let last = spec.arguments.last, last.contains("-EncodedCommand ") {
                let b64 = String(last.split(separator: " ").last ?? "")
                let decoded = WindowsLiveAdapter.decodePowerShellCommand(b64) ?? ""
                if decoded.contains("'health'") {
                    healthCalls.withLock { $0 += 1 }
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: healthJSON)
                }
                if decoded.contains("'ax-tree'") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: axJSON)
                }
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: full)
        }
        let driver = DesktopObservationDriver(executor: exec)
        let session = LiveSession(
            sessionId: "win-cache-1",
            platform: .windows,
            device: "win-node",
            posture: .desktop,
            host: "win-node",
            status: "running",
            startedAt: "2026-12-21T00:00:00Z",
            metadata: ["transport": "ssh-win-agent"]
        )
        _ = try driver.tree(session)
        _ = try driver.tree(session)
        #expect(healthCalls.withLock { $0 } == 1)

        driver.close(session)
        _ = try driver.tree(session)
        #expect(healthCalls.withLock { $0 } == 2)
    }

    @Test("MobileObservationDriver caches Android AVD verification and wm density per session")
    func mobileAndroidMetadataCache() throws {
        let avdCalls = Mutex(0)
        let bootCalls = Mutex(0)
        let densityCalls = Mutex(0)
        let axXML = """
        <hierarchy rotation="0">
          <node index="0" text="Hello" resource-id="com.example:id/title" class="android.widget.TextView" bounds="[0,0][100,50]" enabled="true" clickable="true"/>
        </hierarchy>
        """
        let exec = CountingExecutor { spec, _ in
            let args = spec.arguments.joined(separator: " ")
            if args.contains("emu avd name") {
                avdCalls.withLock { $0 += 1 }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Pixel_Test\nOK\n")
            }
            if args.contains("getprop sys.boot_completed") {
                bootCalls.withLock { $0 += 1 }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            if args.contains("shell wm density") {
                densityCalls.withLock { $0 += 1 }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Physical density: 420\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: axXML)
        }
        let driver = MobileObservationDriver(executor: exec)
        let session = LiveSession(
            sessionId: "android-cache-1",
            platform: .android,
            device: "emulator-5554",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "2026-12-21T00:00:00Z",
            metadata: ["avdName": "Pixel_Test", "serial": "emulator-5554", "adb": "/usr/bin/true"]
        )
        _ = try driver.tree(session)
        _ = try driver.tree(session)
        #expect(avdCalls.withLock { $0 } == 1)
        #expect(bootCalls.withLock { $0 } == 1)
        #expect(densityCalls.withLock { $0 } == 1)

        driver.close(session)
        _ = try driver.tree(session)
        #expect(avdCalls.withLock { $0 } == 2)
        #expect(bootCalls.withLock { $0 } == 2)
        #expect(densityCalls.withLock { $0 } == 2)
    }

    @Test("TargetProvisioner skips npx install when Chromium and WebKit exist in ms-playwright cache")
    func provisionWebUsesCachedPlaywright() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-pw-cache-test-\(UUID().uuidString)", isDirectory: true)
        let cache = root.appendingPathComponent("ms-playwright", isDirectory: true)
        let stacks = root.appendingPathComponent("stacks/web", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createDirectory(at: cache.appendingPathComponent("chromium-1234"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cache.appendingPathComponent("webkit-5678"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stacks, withIntermediateDirectories: true)
        try Data(#"{"runtimePins":{"playwright":"1.50.0"}}"#.utf8)
            .write(to: stacks.appendingPathComponent("pins.lock.json"))

        let exec = CountingExecutor { _, _ in RuntimeCommandOutput(exitCode: 99) }
        let provisioner = TargetProvisioner(
            executor: exec,
            vmRoot: root.appendingPathComponent("vms"),
            sourceRoot: root,
            availableBytes: { 100 * 1_024 * 1_024 * 1_024 },
            playwrightCacheDirectories: [cache]
        )
        let receipt = provisioner.provision(platform: "web", execute: true)
        #expect(receipt.status == "provisioned")
        #expect(receipt.source == "cache")
        #expect(receipt.steps.first?.id == "playwright-cache-hit")
        #expect(exec.specs.isEmpty)
    }
}
