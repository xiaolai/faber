import FaberProtocol
@testable import FaberRuntime
import Foundation
import Testing

private final class StubSimctlExecutor: RuntimeCommandExecutor, @unchecked Sendable {
    let availableJSON: Data
    let bootedJSON: Data
    var commands: [String] = []

    init(availableJSON: Data, bootedJSON: Data) {
        self.availableJSON = availableJSON
        self.bootedJSON = bootedJSON
    }

    func execute(_ command: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        commands.append(command.displayString)
        if command.arguments.contains("booted") {
            return RuntimeCommandOutput(exitCode: 0, stdout: bootedJSON, stderr: Data())
        }
        if command.arguments.contains("available") {
            return RuntimeCommandOutput(exitCode: 0, stdout: availableJSON, stderr: Data())
        }
        return RuntimeCommandOutput(exitCode: 0, stdout: Data(), stderr: Data())
    }
}

struct ThirteenSurfaceMatrixTests {
    private static let sampleSimctlJSON = Data("""
    {
      "devices": {
        "com.apple.CoreSimulator.SimRuntime.iOS-18-4": [
          {"udid": "11111111-1111-1111-1111-111111111111", "name": "iPhone 16 Pro", "state": "Booted", "isAvailable": true, "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro"},
          {"udid": "22222222-2222-2222-2222-222222222222", "name": "iPhone 16", "state": "Shutdown", "isAvailable": true, "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16"},
          {"udid": "33333333-3333-3333-3333-333333333333", "name": "iPad Pro 13-inch (M4)", "state": "Booted", "isAvailable": true, "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M4"}
        ],
        "com.apple.CoreSimulator.SimRuntime.watchOS-11-4": [
          {"udid": "44444444-4444-4444-4444-444444444444", "name": "Apple Watch Ultra 2 (49mm)", "state": "Booted", "isAvailable": true, "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Ultra-2-49mm"}
        ],
        "com.apple.CoreSimulator.SimRuntime.tvOS-18-4": [
          {"udid": "55555555-5555-5555-5555-555555555555", "name": "Apple TV 4K (3rd generation)", "state": "Booted", "isAvailable": true, "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-4K"}
        ]
      }
    }
    """.utf8)

    @Test("13-Surface Matrix exposes all 13 canonical profiles including Apple Watch, Apple TV, iPad, and iPhone Duo")
    func thirteenSurfaceCatalog() {
        #expect(FaberSurfaceID.canonicalCount == 13)
        #expect(FaberSurfaceDescriptor.allProfiles.count == 13)

        let watch = FaberSurfaceID.appleWatch.profile
        #expect(watch.simulatorFamily == .watchos)
        #expect(watch.defaultViewport == [205, 251])
        #expect(watch.supportsCrown)
        #expect(watch.supportsInput(op: 6)) // crown

        let tv = FaberSurfaceID.appleTV.profile
        #expect(tv.simulatorFamily == .tvos)
        #expect(tv.defaultViewport == [1920, 1080])
        #expect(tv.supportsRemoteFocus)
        #expect(tv.supportsInput(op: 7)) // remote focus

        let ipad = FaberSurfaceID.ipad.profile
        #expect(ipad.simulatorFamily == .ipad)
        #expect(ipad.defaultViewport == [1024, 1366])

        let duo = FaberSurfaceID.iphoneDuo.profile
        #expect(duo.simulatorFamily == .iphoneDuo)
        #expect(duo.isPaired)
        #expect(duo.defaultViewport == [786, 852])
    }

    @Test("Apple Watch (watchOS) and Apple TV (tvOS) simulators are discovered, selected, and started")
    func watchAndTVDiscoveryAndStart() throws {
        let booted = IOSLiveAdapter.parseBootedSimulators(from: Self.sampleSimctlJSON)
        #expect(booted.contains { $0.family == .watchos && $0.udid == "44444444-4444-4444-4444-444444444444" })
        #expect(booted.contains { $0.family == .tvos && $0.udid == "55555555-5555-5555-5555-555555555555" })
        #expect(booted.contains { $0.family == .ipad && $0.udid == "33333333-3333-3333-3333-333333333333" })

        #expect(IOSLiveAdapter.selectNewestAvailableSimulatorUDID(from: Self.sampleSimctlJSON, family: .watchos) == "44444444-4444-4444-4444-444444444444")
        #expect(IOSLiveAdapter.selectNewestAvailableSimulatorUDID(from: Self.sampleSimctlJSON, family: .tvos) == "55555555-5555-5555-5555-555555555555")
        #expect(IOSLiveAdapter.selectNewestAvailableSimulatorUDID(from: Self.sampleSimctlJSON, family: .ipad) == "33333333-3333-3333-3333-333333333333")

        let executor = StubSimctlExecutor(availableJSON: Self.sampleSimctlJSON, bootedJSON: Self.sampleSimctlJSON)
        let adapter = IOSLiveAdapter(executor: executor)

        let watchSession = try adapter.startSurface(.appleWatch, options: LiveStartOptions())
        #expect(watchSession.device == "44444444-4444-4444-4444-444444444444")
        #expect(watchSession.metadata["surfaceProfile"] == "apple-watch")

        let tvSession = try adapter.startSurface(.appleTV, options: LiveStartOptions())
        #expect(tvSession.device == "55555555-5555-5555-5555-555555555555")
        #expect(tvSession.metadata["surfaceProfile"] == "apple-tv")

        let ipadSession = try adapter.startSurface(.ipad, options: LiveStartOptions())
        #expect(ipadSession.device == "33333333-3333-3333-3333-333333333333")
        #expect(ipadSession.posture == .tablet)
        #expect(ipadSession.metadata["surfaceProfile"] == "ipad")
    }

    @Test("Apple Watch crown/sideButton and Apple TV remote-focus input commands map cleanly")
    func watchAndTVInputCommands() throws {
        let adapter = IOSLiveAdapter()
        let crownUp = try adapter.buildIDBInputCommand(device: "44444444-4444-4444-4444-444444444444", action: .key(name: "crownUp"), host: nil)
        #expect(crownUp.arguments.contains("swipe"))
        let sideBtn = try adapter.buildIDBInputCommand(device: "44444444-4444-4444-4444-444444444444", action: .key(name: "sideButton"), host: nil)
        #expect(sideBtn.arguments.contains("SIDE_BUTTON"))
        let tvSelect = try adapter.buildIDBInputCommand(device: "55555555-5555-5555-5555-555555555555", action: .key(name: "remote-select"), host: nil)
        #expect(tvSelect.arguments.contains("return"))
        let tvUp = try adapter.buildIDBInputCommand(device: "55555555-5555-5555-5555-555555555555", action: .key(name: "remote-up"), host: nil)
        #expect(tvUp.arguments.contains("up"))
    }

    @Test("iPhone Duo selects two distinct simulators and binds a paired 2-viewport session")
    func iphoneDuoPairedOrchestration() throws {
        let pair = try #require(IOSLiveAdapter.selectIPhoneDuoUDIDs(from: Self.sampleSimctlJSON))
        #expect(pair.primary == "11111111-1111-1111-1111-111111111111")
        #expect(pair.secondary == "22222222-2222-2222-2222-222222222222")
        #expect(pair.primary != pair.secondary)

        let executor = StubSimctlExecutor(availableJSON: Self.sampleSimctlJSON, bootedJSON: Self.sampleSimctlJSON)
        let adapter = IOSLiveAdapter(executor: executor)
        let (session, binding) = try adapter.startIPhoneDuo(options: LiveStartOptions())
        #expect(binding.isReady)
        #expect(binding.viewport == [786, 852])
        #expect(session.device == pair.primary)
        #expect(session.metadata["secondarySimulator"] == pair.secondary)
        #expect(session.metadata["surfaceProfile"] == "iphone-duo")

        let duplicate = IPhoneDuoBinding(primaryUDID: pair.primary, secondaryUDID: pair.primary)
        #expect(!duplicate.isValid)
    }

    @Test("IOSLiveAdapter selects preferred --display token from dual-display iPhone Duo exit-22 stderr")
    func dualDisplayErrorParsing() {
        let duoStderr = """
        Detected file type from extension: PNG
        An error was encountered processing the command (domain=NSPOSIXErrorDomain, code=22):
        Cannot choose between 2 displays. Specify one with --display:
            --display=3  LCD-1 (primary-1) 2007x2853
            --display=1  LCD (primary) 1398x2034
        Invalid argument
        """
        #expect(IOSLiveAdapter.selectPreferredDisplay(fromScreenshotError: duoStderr) == "1")
        #expect(IOSLiveAdapter.selectPreferredDisplay(fromScreenshotError: duoStderr, posture: .phone) == "1")
        #expect(IOSLiveAdapter.selectPreferredDisplay(fromScreenshotError: duoStderr, posture: .unfolded) == "3")

        let legacyStderr = """
        Cannot choose between 2 displays. Specify one with --display:
            --display=external  External Display 1920x1080
            --display=internal  Internal Display 1179x2556
        """
        #expect(IOSLiveAdapter.selectPreferredDisplay(fromScreenshotError: legacyStderr) == "internal")
        #expect(IOSLiveAdapter.selectPreferredDisplay(fromScreenshotError: legacyStderr, posture: .unfolded) == "external")

        #expect(IOSLiveAdapter.selectPreferredDisplay(fromScreenshotError: "Device is not booted") == nil)
    }

    @Test("IOSLiveAdapter capture retries dual-display iPhone Duo screenshot with --display=1 on exit 22")
    func iphoneDuoDualDisplayCaptureRetry() throws {
        let duoUDID = "829B53DF-0D3C-4010-B0B3-6F9D2063EBC5"
        let bootedJSON = Data("""
        {
          "devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
              {"udid": "\(duoUDID)", "name": "iPhone Duo", "state": "Booted", "isAvailable": true, "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"}
            ]
          }
        }
        """.utf8)
        let duoStderr = Data("""
        Detected file type from extension: PNG
        An error was encountered processing the command (domain=NSPOSIXErrorDomain, code=22):
        Cannot choose between 2 displays. Specify one with --display:
            --display=3  LCD-1 (primary-1) 2007x2853
            --display=1  LCD (primary) 1398x2034
        Invalid argument
        """.utf8)
        let fakePNG = Data([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13])

        final class DualDisplayStubExecutor: RuntimeCommandExecutor, @unchecked Sendable {
            let bootedJSON: Data
            let duoStderr: Data
            let fakePNG: Data
            var commands: [[String]] = []

            init(bootedJSON: Data, duoStderr: Data, fakePNG: Data) {
                self.bootedJSON = bootedJSON
                self.duoStderr = duoStderr
                self.fakePNG = fakePNG
            }

            func execute(_ command: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                commands.append(command.arguments)
                if command.arguments.contains("booted") {
                    return RuntimeCommandOutput(exitCode: 0, stdout: bootedJSON, stderr: Data())
                }
                if command.arguments.contains("screenshot") {
                    if command.arguments.contains("--display=1") {
                        if let last = command.arguments.last, last != "-" {
                            try fakePNG.write(to: URL(fileURLWithPath: last))
                        }
                        return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
                    }
                    return RuntimeCommandOutput(exitCode: 22, stdout: Data(), stderr: duoStderr)
                }
                return RuntimeCommandOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-duo-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let outPath = tmpDir.appendingPathComponent("iphone-duo.png").path
        let executor = DualDisplayStubExecutor(bootedJSON: bootedJSON, duoStderr: duoStderr, fakePNG: fakePNG)
        let adapter = IOSLiveAdapter(executor: executor)
        let session = LiveSession(
            sessionId: "ios-duo-test",
            platform: .ios,
            device: duoUDID,
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: ["simulator": duoUDID]
        )

        let receipt = try adapter.capture(outputPath: outPath, session: session)
        #expect(receipt.ok)
        #expect(receipt.bytes == fakePNG.count)
        #expect(receipt.note?.contains("display=1") == true)
        #expect(executor.commands.contains(["simctl", "io", duoUDID, "screenshot", outPath]))
        #expect(executor.commands.contains(["simctl", "io", duoUDID, "screenshot", "--display=1", outPath]))
        #expect(try Data(contentsOf: URL(fileURLWithPath: outPath)) == fakePNG)
    }
}
