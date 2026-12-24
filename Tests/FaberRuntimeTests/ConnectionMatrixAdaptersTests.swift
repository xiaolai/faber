import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("7x5 Connection Matrix Adapter Gap Fixes (#3074)")
struct ConnectionMatrixAdaptersTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cm-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("IOSLiveAdapter parses devicectl JSON and builds physical launch command without simctl")
    func iosDevicectlParsingAndLaunch() throws {
        let payload = """
        {
          "result": {
            "devices": [
              {
                "identifier": "11111111-2222-3333-4444-555555555555",
                "hardwareProperties": {
                  "udid": "00008140-0011223344556677",
                  "reality": "physical",
                  "platform": "iOS",
                  "marketingName": "iPhone 17 Pro"
                },
                "deviceProperties": {
                  "name": "Test iPhone",
                  "osVersionNumber": "26.1"
                },
                "connectionProperties": {
                  "tunnelState": "connected"
                }
              },
              {
                "identifier": "sim-id",
                "hardwareProperties": {
                  "udid": "7D82F581-F6F1-4BFE-95BF-B62CFD9A9AC6",
                  "reality": "simulated",
                  "platform": "iOS",
                  "marketingName": "iPhone 16"
                },
                "deviceProperties": { "name": "faber-ios" },
                "connectionProperties": { "transportType": "sameMachine", "tunnelState": "connected" }
              },
              {
                "identifier": "mac-id",
                "hardwareProperties": { "reality": "physical", "platform": "macOS" },
                "deviceProperties": { "name": "Some Mac" },
                "connectionProperties": { "tunnelState": "connected" }
              }
            ]
          }
        }
        """
        let parsed = IOSLiveAdapter.parseDevicectlDevices(from: Data(payload.utf8))
        #expect(parsed.count == 1)
        #expect(parsed[0].name == "Test iPhone")
        #expect(parsed[0].hardwareUDID == "00008140-0011223344556677")
        #expect(parsed[0].model == "iPhone 17 Pro")
        #expect(parsed[0].osVersion == "26.1")

        let launch = try IOSLiveAdapter().buildPhysicalLaunchCommand(
            udid: "00008140-0011223344556677",
            bundleId: "com.example.app",
            host: nil
        )
        #expect(launch.executable == "xcrun")
        #expect(launch.arguments.starts(with: ["devicectl", "device", "process", "launch", "--device"]))
        #expect(!launch.displayString.contains("simctl"))
    }

    @Test("AndroidLiveAdapter filters emulators and builds validated Wi-Fi adb connect")
    func androidPhysicalParsingAndWiFi() throws {
        let output = """
        List of devices attached
        emulator-5554          device product:sdk_gphone64 model:Pixel_Emulator transport_id:1
        R5CT12345AB            device usb:1-1 product:dm1q model:Pixel_10a transport_id:2
        192.0.2.15:5555        device product:dm2q model:Galaxy_Fold transport_id:3
        OFFLINE123             offline transport_id:4
        """
        let devices = AndroidLiveAdapter.parsePhysicalADBDevices(from: output)
        #expect(devices.count == 2)
        #expect(devices.contains { $0.serial == "R5CT12345AB" && $0.transport == .usb && $0.model == "Pixel 10a" })
        #expect(devices.contains { $0.serial == "192.0.2.15:5555" && $0.transport == .wifiADB && $0.model == "Galaxy Fold" })

        let spec = try AndroidLiveAdapter().buildConnectWiFiCommand(endpoint: "phone.local:5555", host: nil)
        #expect(spec.arguments == ["connect", "phone.local:5555"])
        #expect(throws: LiveRuntimeError.self) {
            try AndroidLiveAdapter.validateWiFiEndpoint("phone.local;id:5555")
        }
        #expect(throws: LiveRuntimeError.self) {
            try AndroidLiveAdapter.validateWiFiEndpoint("phone.local:99999")
        }
    }

    @Test("HarmonyOSLiveAdapter filters local DevEco emulators and builds hdc tconn")
    func harmonyPhysicalParsingAndWiFi() throws {
        let output = """
        127.0.0.1:10055
        FMR0224101000123
        phone-harmony.local:8710
        [Empty]
        """
        let devices = HarmonyOSLiveAdapter.parsePhysicalHDCTargets(from: output)
        #expect(devices.count == 2)
        #expect(devices.contains { $0.serial == "FMR0224101000123" && $0.transport == .usb })
        #expect(devices.contains { $0.serial == "phone-harmony.local:8710" && $0.transport == .wifiHDC })

        let spec = try HarmonyOSLiveAdapter().buildConnectWiFiCommand(endpoint: "phone-harmony.local:8710", host: nil)
        #expect(spec.arguments == ["tconn", "phone-harmony.local:8710"])
    }

    @Test("LinuxLiveAdapter bare-metal SSH builders never invoke limactl")
    func linuxBareMetalSSHNoLimactl() throws {
        let adapter = LinuxLiveAdapter()
        let cap = try adapter.buildBareMetalCaptureCommand(host: "linux-box.example.test", logicalSize: true)
        let inp = try adapter.buildBareMetalInputCommand(action: .tap(x: 10, y: 20, target: nil), host: "linux-box.example.test")
        let open = try adapter.buildBareMetalOpenURLCommand(url: "https://example.test", host: "linux-box.example.test")
        let theme = try adapter.buildBareMetalThemeCommand(theme: .dark, host: "linux-box.example.test")
        let ax = try adapter.buildBareMetalAXTreeCommand(host: "linux-box.example.test")
        let logs = try adapter.buildBareMetalLogsCommand(host: "linux-box.example.test")
        for spec in [cap, inp, open, theme, ax, logs] {
            #expect(spec.executable == "/usr/bin/ssh" || spec.executable == "ssh")
            #expect(!spec.displayString.contains("limactl"))
        }
        #expect(LinuxLiveAdapter.isBareMetalSSH(metadata: ["linuxRemoteKind": "bare_metal_ssh"]))
        #expect(!LinuxLiveAdapter.isBareMetalSSH(metadata: ["linuxRemoteKind": "remote_lima"]))
    }

    @Test("WebLiveAdapter distinguishes remote_url (local browser) from remote_browser (SSH)")
    func webRemoteKindRouting() {
        let adapter = WebLiveAdapter()
        let remoteURLSession = LiveSession(
            sessionId: "web-1",
            platform: .web,
            device: "chromium",
            posture: .desktop,
            host: "lan-web.example.test",
            status: "ready",
            startedAt: "",
            metadata: ["webRemoteKind": "remote_url"]
        )
        let remoteBrowserSession = LiveSession(
            sessionId: "web-2",
            platform: .web,
            device: "chromium",
            posture: .desktop,
            host: "lan-web.example.test",
            status: "ready",
            startedAt: "",
            metadata: ["webRemoteKind": "remote_browser"]
        )
        #expect(adapter.effectiveSSHHost(for: remoteURLSession) == nil)
        #expect(adapter.effectiveSSHHost(for: remoteBrowserSession) == "lan-web.example.test")
    }

    @Test("MachinesRegistry persists physical_device, bare_metal_ssh, remote_url, and legacy configs")
    func machinesRegistry7x5Persistence() throws {
        let dir = try makeTempDir("registry")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("machines.json")

        // Backwards compatibility with legacy schema lacking new optional fields
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "platforms": {
            "linux": { "activeMode": "lan_ssh", "selectedMachineId": "old-linux", "provision": {} }
          },
          "machines": [
            {
              "id": "old-linux",
              "name": "Old Linux",
              "kind": "lan_ssh",
              "platforms": ["linux"],
              "host": "old-linux.example.test",
              "warmHelperInstalled": false,
              "enabled": true
            }
          ]
        }
        """
        try Data(legacyJSON.utf8).write(to: url)
        let loaded = try MachinesRegistry.load(from: url)
        #expect(loaded.document.resolvedLinuxRemoteKind() == .remoteLima)

        // Switch Linux to bare_metal_ssh and Web to remote_url
        try MachinesRegistry.usePlatformMode(
            platform: .linux,
            mode: .lanSSH,
            machineId: "old-linux",
            linuxRemoteKind: .bareMetalSSH,
            at: url
        )
        try MachinesRegistry.usePlatformMode(
            platform: .web,
            mode: .lanSSH,
            host: "web-lan.example.test",
            webRemoteKind: .remoteURL,
            at: url
        )
        // Register physical Android phone
        try MachinesRegistry.usePlatformMode(
            platform: .android,
            mode: .physicalDevice,
            device: "R5CT12345AB",
            deviceTransport: .usb,
            at: url
        )
        // Reject emulator serial in physical_device mode
        #expect(throws: LiveRuntimeError.self) {
            try MachinesRegistry.usePlatformMode(
                platform: .android,
                mode: .physicalDevice,
                device: "emulator-5554",
                deviceTransport: .usb,
                at: url
            )
        }
        // Reject physical_device on web
        #expect(throws: LiveRuntimeError.self) {
            try MachinesRegistry.usePlatformMode(
                platform: .web,
                mode: .physicalDevice,
                device: "abc",
                at: url
            )
        }
        let reloaded = try MachinesRegistry.load(from: url)
        #expect(reloaded.document.resolvedLinuxRemoteKind() == .bareMetalSSH)
        #expect(reloaded.document.resolvedWebRemoteKind() == .remoteURL)
        #expect(reloaded.document.resolvedDeviceSerial(for: .android) == "R5CT12345AB")
        #expect(reloaded.document.resolvedDeviceTransport(for: .android) == .usb)
    }
}
