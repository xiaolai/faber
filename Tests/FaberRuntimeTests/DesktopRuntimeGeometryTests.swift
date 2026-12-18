import Foundation
import Testing
@testable import FaberProtocol
@testable import FaberRuntime

@Suite("Desktop Runtime 16:9 Geometry Unification Tests (Phase B, #2101)")
struct DesktopRuntimeGeometryTests {

    @Test("DevicePosture.desktop defaults to 1920x1080 (16:9) while mobile postures remain untouched")
    func devicePostureDefaults() {
        let desktop = DevicePosture.desktop.defaultViewport
        #expect(desktop.width == 1920)
        #expect(desktop.height == 1080)
        #expect(desktop.width * 9 == desktop.height * 16)

        // Mobile & tablet postures stay untouched
        #expect(DevicePosture.phone.defaultViewport == (390, 844))
        #expect(DevicePosture.folded.defaultViewport == (390, 844))
        #expect(DevicePosture.halfOpen.defaultViewport == (673, 841))
        #expect(DevicePosture.unfolded.defaultViewport == (841, 841))
        #expect(DevicePosture.tablet.defaultViewport == (1024, 1366))
    }

    @Test("macOS VM (VZ + Tart) defaults to 1920x1080 16:9 HiDPI")
    func macOSDesktopDefaults() throws {
        let vzSpec = MacOSVMConfigurationSpec(
            diskImagePath: "/tmp/faber-macos.img",
            auxiliaryStoragePath: "/tmp/faber-macos.aux"
        )
        #expect(vzSpec.displayWidth == 1920)
        #expect(vzSpec.displayHeight == 1080)
        #expect(vzSpec.pixelsPerInch == 144)
        #expect(vzSpec.displayWidth * 9 == vzSpec.displayHeight * 16)
        try vzSpec.validate()

        #expect(LocalVMManager.defaultMacOSDisplay == "1920x1080")

        var capturedTartSetArgs: [String] = []
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-vm-geom-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let mock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/homebrew/bin/tart\n")
            }
            if spec.executable == "tart", spec.arguments.first == "--version" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "2.20.0\n")
            }
            if spec.executable == "tart", spec.arguments.first == "list" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "[]\n")
            }
            if spec.executable == "tart", spec.arguments.first == "set" {
                capturedTartSetArgs = spec.arguments
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
        }
        let manager = LocalVMManager(executor: mock, vmRootDirectory: tmpRoot)
        _ = try manager.setup(platform: .macos, name: "faber-macos-16x9", cpus: 4, memoryGiB: 8)
        #expect(capturedTartSetArgs.contains("--display"))
        #expect(capturedTartSetArgs.contains("1920x1080"))

        // TargetProvisioner dry-run plan also sets --display 1920x1080
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let provisioner = TargetProvisioner(
            executor: mock,
            vmRoot: tmpRoot,
            sourceRoot: repoRoot
        )
        let plan = provisioner.provision(platform: "macos", name: "faber-macos-plan", channel: "stable", execute: false)
        let tartSetStep = plan.steps.first { $0.id == "tart-set" }
        #expect(tartSetStep?.command?.contains("--display 1920x1080") == true)
    }

    @Test("Windows 11 adapter defaults to 1920x1080 16:9 across constants, FreeRDP, and posture")
    func windowsDesktopDefaults() throws {
        #expect(WindowsLiveAdapter.defaultViewportWidth == 1920)
        #expect(WindowsLiveAdapter.defaultViewportHeight == 1080)
        #expect(WindowsLiveAdapter.defaultViewportWidth * 9 == WindowsLiveAdapter.defaultViewportHeight * 16)

        let adapter = WindowsLiveAdapter(executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) })
        let rdpCmd = try adapter.buildFreeRDPCommand(targetHost: "win11-node")
        #expect(rdpCmd.arguments.contains("/size:1920x1080"))
    }

    @Test("Linux VM (VZ + AT-SPI fallback) defaults to 1920x1080 16:9")
    func linuxDesktopDefaults() throws {
        let linuxSpec = LinuxVMConfigurationSpec(kernelPath: "/opt/faber/vmlinux")
        #expect(linuxSpec.displayWidth == 1920)
        #expect(linuxSpec.displayHeight == 1080)
        #expect(linuxSpec.displayWidth * 9 == linuxSpec.displayHeight * 16)
        try linuxSpec.validate()

        let adapter = LinuxLiveAdapter(executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) })
        let session = try adapter.start(options: LiveStartOptions(device: "faber-linux"))
        #expect(session.metadata["viewportWidth"] == "1920")
        #expect(session.metadata["viewportHeight"] == "1080")

        let axCmd = try adapter.buildAXTreeCommand(instance: "faber-linux", host: nil)
        let joined = axCmd.arguments.joined(separator: " ")
        #expect(joined.contains("1920"))
        #expect(joined.contains("1080"))
        #expect(!joined.contains("1440"))
    }

    @Test("Web runtime (PlaywrightBridge, WebLiveAdapter, WebControlPlane) unifies to 1920x1080 16:9 HiDPI")
    func webDesktopDefaults() async throws {
        #if !FABER_APP_STORE
        #expect(PlaywrightBridge.defaultDesktopViewport == (1920, 1080))
        #expect(PlaywrightBridge.defaultDeviceScaleFactor == 2)
        #endif

        let adapter = WebLiveAdapter(executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) })
        let session = try adapter.start(options: LiveStartOptions(baseURL: "http://127.0.0.1:3000"))
        #expect(session.metadata["viewportWidth"] == "1920")
        #expect(session.metadata["viewportHeight"] == "1080")

        let cmd = try adapter.buildPlaywrightActionCommand(
            url: "http://127.0.0.1:3000",
            theme: .light,
            viewportWidth: 1920,
            viewportHeight: 1080,
            actionPayload: ["kind": "navigate"],
            outputPath: nil,
            host: nil
        )
        let payloadData = Data(cmd.arguments[2].utf8)
        let decoded = try JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        #expect((decoded?["deviceScaleFactor"] as? Int) == 2)

        // WebControlPlane.runMatrix defaults to 1920x1080 when target.viewport is omitted
        let manifestYAML = """
        version: 1
        project: {id: geom, name: Geom}
        targets:
          web:
            platform: web
            app: "http://127.0.0.1:3000"
        routes:
          home:
            title: Home
            web: {open: /home}
        matrix:
          desktop_home:
            target: web
            route: home
            theme: light
        """
        let manifest = try FaberManifest.parse(yaml: manifestYAML)
        let tmpArtifacts = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-web-geom-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpArtifacts) }

        let plane = WebControlPlane(transport: InMemoryWebTransport(), artifacts: tmpArtifacts)
        let receipts = try await plane.runMatrix(manifest: manifest, onlyScenarios: [], onlyTargets: [])
        #expect(receipts.count == 1)
        let slot = await plane.list().first { $0.targetId == "web" }
        #expect(slot?.width == 1920)
        #expect(slot?.height == 1080)
    }
}
