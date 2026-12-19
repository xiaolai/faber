import FaberRust
#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation

/// An opt-in fixture for the direct build installed inside the managed macOS guest.
struct ExportSheetPilot {
    static var app: String { "/Applications/\(FaberRuntimeProfile.current.appBundleName)" }
    static var bundle: String { FaberRuntimeProfile.current.bundleIdentifier }
    static let scene = DesktopObservationDriver.canonicalExportSheetSceneID
    static let items = ["apple", "android", "windows", "linux", "harmony", "web"]
    let name: String
    let appearance: String
    let selection: Set<String>

    init?(platform: LivePlatform, bundle: String?, arguments: [String]?) throws {
        guard let args = arguments, args.contains(where: { $0.hasPrefix("--design-") }) else { return nil }
        guard faber_observe_pilot_target_v1(platform == .macos, bundle == Self.bundle, args.count.isMultiple(of: 2)) else {
            throw JSONRPCError.invalid("Design scenes require a macOS Faber target and option/value pairs.")
        }
        var fields: [String: String] = [:]
        for index in stride(from: 0, to: args.count, by: 2) {
            let key = args[index]
            guard !key.utf8.contains(0), faber_observe_classify_v1(key, 2) == 1,
                  fields.updateValue(args[index + 1], forKey: key) == nil else {
                throw JSONRPCError.invalid("Unknown or duplicate design option.")
            }
        }
        name = fields["--design-fixture-app-name"] ?? DesktopObservationDriver.canonicalExportFixtureAppName
        appearance = fields["--design-fixture-appearance"] ?? "default-light"
        let expected = fields["--design-fixture-selection"]
        let ids = expected.map { $0 == "none" ? [] : $0.components(separatedBy: ",") } ?? Self.items
        selection = Set(ids)
        guard faber_observe_pilot_config_v1(fields["--design-scene"] == Self.scene,
              !name.utf8.contains(0) && faber_observe_classify_v1(name, 3) == 1 && name.rangeOfCharacter(from: .controlCharacters) == nil,
              DesktopObservationDriver.acceptedFixtureAppearances.contains(appearance),
              selection.count == ids.count && selection.isSubset(of: Set(Self.items))) else {
            throw JSONRPCError.invalid("Unsupported export sheet fixture.")
        }
    }

    func metadata(for identity: GuestProcessIdentity) throws -> [String: String] {
        guard faber_observe_pilot_identity_v1(identity.protocolVersion >= 3, identity.bundleIdentifier == Self.bundle,
                  identity.pid > 0 && identity.matchingPIDs == [identity.pid],
                  !identity.launchGeneration.isEmpty && !identity.launchGeneration.hasSuffix("-0")),
              faber_observe_pilot_binary_v1(identity.executablePath.hasPrefix(Self.app + "/Contents/MacOS/"),
                !identity.binarySHA256.utf8.contains(0) && faber_observe_text_v1(identity.binarySHA256, 4) == 1) else {
            throw JSONRPCError.offline("MISSING_EVIDENCE: install guest helper v3 and verify the Faber launch.")
        }
        let label = appearance == "default-light" ? "Light" : appearance.capitalized
        let expectation = NativeSceneExpectation(
            expectedRoute: Self.scene, expectedFixture: "Exports \(name) (\(label) appearance)",
            expectedBundleID: Self.bundle, expectedBinaryPath: identity.executablePath,
            expectedBinarySHA256: identity.binarySHA256, expectedItemIDs: Self.items,
            expectedSelectedIDs: selection, minimumHelperProtocolVersion: 3)
        return ["designScene": Self.scene, "cleanQuitOnClose": "1", "enforceSceneEvidence": "1",
                "expectedPID": String(identity.pid), "expectedLaunchGeneration": identity.launchGeneration,
                "sceneExpectation": String(decoding: try JSONEncoder().encode(expectation), as: UTF8.self)]
    }

    func launch(_ live: LiveSession, native: NativeObservations) throws -> [String: String] {
        guard faber_observe_pilot_launch_v1(live.host == "local", live.metadata["mode"] == "vz-vm",
              live.metadata["bundleId"] == Self.bundle) else {
            throw JSONRPCError.invalid("The export fixture requires a managed local macOS guest.")
        }
        let identity = try native.cleanLaunch(live, appPath: Self.app, sceneID: Self.scene,
                                              fixtureAppName: name, fixtureAppearance: appearance,
                                              launchArguments: ["--design-fixture-selection",
                                                                selection.isEmpty ? "none" : selection.sorted().joined(separator: ",")])
        do { return try metadata(for: identity) }
        catch {
            if faber_observe_pilot_quit_v1(identity.pid > 0, identity.bundleIdentifier == Self.bundle, identity.matchingPIDs == [identity.pid]) {
                _ = try? native.cleanQuit(live, expectedPID: identity.pid)
            }
            throw error
        }
    }
}
#endif
