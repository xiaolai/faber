import FaberProtocol
import Foundation
import Testing

@Suite("Project guideline eras")
struct PlatformEraTests {
    private let project = """
    version: 1
    project: {id: demo, name: Demo}
    targets: {desktop: {platform: macos}, handheld: {platform: ios}}
    """
    private let eras = """
    platforms:
      apple: {minOS: "26.0", targetOS: "27.0"}
      windows: {minOS: "10.0.19041", targetOS: "10.0.26100", winAppSDK: "1.8"}
      android: {minSdk: 34, targetSdk: 36, compileSdk: 36, material: "1.5"}
      harmony: {compatible: "6.0.0(20)", target: "26.0.0", compile: "26.0.0"}
      linux: {gtk: "4.16", libadwaita: "1.8"}
      web: {baseline: "2026", wcag: "2.2"}
    """

    @Test func allSevenPlatformsRoundTrip() throws {
        let value = try FaberManifest.parse(yaml: project + "\n" + eras)
        let targets = try value.requirePlatformEras()
        #expect(try targets.targetVersion(for: .macos) == "27.0")
        #expect(try targets.targetVersion(for: .ios) == "27.0")
        #expect(try targets.targetVersion(for: .android) == "36")
        #expect(try targets.targetVersion(for: .windows) == "10.0.26100")
        #expect(try targets.targetVersion(for: .harmony) == "26.0.0")
        #expect(try targets.targetVersion(for: .linux) == "4.16")
        #expect(try targets.targetVersion(for: .web) == "2026")
        #expect(try targets.applies(to: .macos, since: "27", until: "27.0.0"))
        #expect(try targets.applies(to: .windows, since: "10.0.9999"))
        #expect(try !targets.applies(to: .macos, since: "26.9", until: "26.10"))
        #expect(try !targets.applies(to: .android, since: "37"))
        #expect(throws: ManifestError.self) { try targets.applies(to: .android, since: "37", until: "36") }
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(FaberManifest.self, from: data) == value)
        try validateSchema(data, named: "faber-manifest.v1")
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try validateSchema(Data(contentsOf: root.appending(path: "guidelines/pins.lock.json")), named: "guidelines-lock.v2")
    }

    @Test func missingErasFailEvaluationOnly() throws {
        let old = try FaberManifest.parse(yaml: project)
        #expect(throws: MissingPlatformEra.self) { try old.requirePlatformEras() }
        let partial = try FaberManifest.parse(yaml: project + "\nplatforms: {macos: {minOS: '26', targetOS: '27'}}")
        #expect(throws: MissingPlatformEra.self) { try partial.requirePlatformEras() }
    }

    @Test(arguments: [
        "apple: {minOS: '27.10', targetOS: '27.9'}",
        "apple: {minOS: '26', targetOS: 'latest'}",
        "apple: {minOS: '26', targetOS: '27', typo: true}",
        "windows: {minOS: '10.0.9', targetOS: '10.0.8', winAppSDK: '1.8'}",
        "android: {minSdk: 36, targetSdk: 35, compileSdk: 36, material: '1.5'}",
        "android: {minSdk: 34, targetSdk: 36, compileSdk: 35, material: '1.5'}",
        "harmony: {compatible: '6.0.0(21)', target: '6.0.0(20)', compile: '26'}",
        "harmony: {compatible: '6.0.0(20)', target: '26.0.1', compile: '26.0.0'}",
        "linux: {gtk: '4.16', libadwaita: 'latest'}",
        "web: {baseline: '20', wcag: '2.2'}",
        "unknown: {}",
    ])
    func rejectsInvalidEras(_ input: String) throws {
        let yaml = project + "\nplatforms:\n  " + input
        #expect(throws: (any Error).self) { try FaberManifest.parse(yaml: yaml) }
    }
}
