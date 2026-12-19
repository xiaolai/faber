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

    @Test func linuxDesktopProfilesShareThePlatformAndSelectTheirOwnEras() throws {
        let manifest = try FaberManifest.parse(yaml: """
        version: 1
        project: {id: demo, name: Demo}
        platforms:
          linux: {gtk: "4.16", libadwaita: "1.7", qt: "6.6", kirigami: "6.0"}
        targets:
          linux: {platform: linux}
          linux-gnome: {platform: linux, desktop: gnome, toolkit: gtk4}
          linux-kde: {platform: linux, desktop: kde, toolkit: kirigami}
        """)
        let eras = try manifest.requirePlatformEras()
        #expect(manifest.targets["linux"]?.desktop == nil)
        #expect(manifest.targets["linux"]?.toolkit == nil)
        #expect(manifest.targets["linux-gnome"]?.desktop?.defaultDevice == "faber-linux-gnome")
        #expect(manifest.targets["linux-kde"]?.desktop?.defaultDevice == "faber-linux-kde")
        #expect(LinuxDesktop.allCases.map(\.title) == ["GNOME", "KDE Plasma"])
        #expect(try eras.targetVersion(for: .linux, desktop: .gnome) == "4.16")
        #expect(try eras.targetVersion(for: .linux, desktop: .kde) == "6.6")
        #expect(try eras.applies(to: .linux, desktop: .kde, since: "6.0"))
        #expect(try !eras.applies(to: .linux, desktop: .gnome, since: "6.0"))
        let data = try JSONEncoder().encode(manifest)
        #expect(try JSONDecoder().decode(FaberManifest.self, from: data) == manifest)
        try validateSchema(data, named: "faber-manifest.v1")
    }

    @Test func kdeOnlySupportsQtEraAndRequiresItForEvaluation() throws {
        let project = """
        version: 1
        project: {id: demo, name: Demo}
        targets: {plasma: {platform: linux, desktop: kde}}
        """
        let kde = try FaberManifest.parse(yaml: project + "\nplatforms: {linux: {qt: '6.6', kirigami: '6.0'}}")
        #expect(try kde.requirePlatformEras().targetVersion(for: .linux) == "6.6")
        let mismatch = try FaberManifest.parse(yaml: project + "\nplatforms: {linux: {gtk: '4.16', libadwaita: '1.7'}}")
        #expect(throws: MissingPlatformEra.self) { try mismatch.requirePlatformEras() }
    }

    @Test(arguments: [
        #"{"platform":"macos","desktop":"gnome"}"#,
        #"{"platform":"web","toolkit":"gtk4"}"#,
        #"{"platform":"linux","toolkit":"gtk4"}"#,
        #"{"platform":"linux","desktop":"gnome","toolkit":"kirigami"}"#,
        #"{"platform":"linux","desktop":"kde","toolkit":"gtk4"}"#,
        #"{"platform":"linux","desktop":"other"}"#,
    ])
    func invalidDesktopProfilesFailInBothParserAndSchema(_ target: String) throws {
        let data = Data("""
        {"version":1,"project":{"id":"demo","name":"Demo"},"targets":{"demo":\(target)}}
        """.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(FaberManifest.self, from: data) }
        try validateSchema(data, named: "faber-manifest.v1", valid: false)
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
        "linux: {}",
        "linux: {qt: '6.6'}",
        "linux: {gtk: '4.16', libadwaita: '1.7', kirigami: '6.0'}",
        "linux: {qt: 'latest', kirigami: '6.0'}",
        "web: {baseline: '20', wcag: '2.2'}",
        "unknown: {}",
    ])
    func rejectsInvalidEras(_ input: String) throws {
        let yaml = project + "\nplatforms:\n  " + input
        #expect(throws: (any Error).self) { try FaberManifest.parse(yaml: yaml) }
    }
}
