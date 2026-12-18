import Foundation
import FaberProtocol
import FaberRuntime
import Testing
@testable import FaberDaemonCore

@Test func exportSceneBindsGuestGenerationAndRejectsOldHelper() throws {
    let args = ["--design-scene", "icon-studio.export-sheet"]
    let bundle = "com.lixiaolai.faber.macOS"
    func parse(_ args: [String]) throws -> ExportSheetPilot? {
        try ExportSheetPilot(platform: .macos, bundle: bundle, arguments: args)
    }
    #expect(try parse(["--unrelated"]) == nil)
    for invalid in [args + args, args + ["--extra", "1"], args + ["--design-fixture-app-name", "--bad"],
                    args + ["--design-fixture-selection", "linux,linux"], ["--design-scene", "unknown"]] {
        #expect(throws: (any Error).self) { try parse(invalid) }
    }
    #expect(throws: (any Error).self) {
        try ExportSheetPilot(platform: .macos, bundle: "other", arguments: args)
    }
    func identity(_ version: Int) -> GuestProcessIdentity {
        GuestProcessIdentity(protocolVersion: version, bundleIdentifier: bundle,
            pid: 72, launchGeneration: "72-1023", executablePath: "/Applications/Faber.app/Contents/MacOS/FaberApp",
            binarySHA256: String(repeating: "b", count: 64), isFrontmost: true, matchingPIDs: [72])
    }
    let fixture = try #require(try parse(args))
    #expect(throws: (any Error).self) { try fixture.metadata(for: identity(2)) }
    let meta = try fixture.metadata(for: identity(3))
    #expect(meta["expectedPID"] == "72")
    #expect(meta["expectedLaunchGeneration"] == "72-1023")
    #expect(DesktopObservationDriver.isSceneEvidenceEnforced(metadata: meta))
    guard case let .valid(expectation) = DesktopObservationDriver.resolveSceneExpectation(metadata: meta) else {
        Issue.record("Missing fixture expectation")
        return
    }
    #expect(expectation.expectedFixture == "Exports Faber Export Fixture (Light appearance)")
    #expect(expectation.expectedSelectedIDs.count == 6)
    #expect(try parse(args + ["--design-fixture-selection", "apple,linux"])?.selection == ["apple", "linux"])
    #expect(try parse(args + ["--design-fixture-selection", "none"])?.selection.isEmpty == true)
}

@Test func nativeExampleResolvesToAnEnforcedScene() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let manifest = try FaberManifest.load(from: root.appendingPathComponent("examples/export-sheet.yaml"))
    let target = try #require(manifest.targets["export"])
    let fixture = try ExportSheetPilot(platform: .macos, bundle: target.app, arguments: target.launchArgs)
    #expect(fixture?.selection == ["apple", "web"])
}
