@testable import FaberProtocol
import Foundation
import Testing

@Suite("Faber P0 Trust — Resilient Manifest, Error Catalog & Remediation")
struct FaberP0TrustTests {
    private static let mochieLikeYAML = """
    version: 1
    project:
      id: "mochie"
      name: "Mochie"
    platforms:
      macos: {minOS: "26.0", targetOS: "26.0"}
      ios: {minOS: "26.0", targetOS: "26.0"}
      android: {minSdk: 28, targetSdk: 37, compileSdk: 37, material: "1.5.0"}
      windows: {minOS: "10.0.19041", targetOS: "10.0.22621", winAppSDK: "1.7.250606001"}
      linux: {gtk: "4.16"}
      harmony: {compatible: "5.0.0(12)", target: "5.0.0(12)", compile: "5.0.0(12)"}
      web: {baseline: "2026", wcag: "2.2"}
    targets:
      macos: {platform: macos, sourcePaths: ["apple"], posture: desktop}
      ios: {platform: ios, sourcePaths: ["apple"], posture: phone}
      android: {platform: android, sourcePaths: ["android"], posture: phone}
      windows: {platform: windows, sourcePaths: ["windows"], posture: desktop}
      harmony: {platform: harmony, sourcePaths: ["harmony"], posture: phone}
      web: {platform: web, app: "http://127.0.0.1:4173", sourcePaths: ["web"], posture: desktop, viewport: [1440, 900]}
      linux: {platform: linux, toolkit: gtk4, posture: desktop, sourcePaths: ["linux"]}
    fixtures:
      Light:
        android: {}
        harmony: {}
        ios: {}
        linux: {}
        macos: {}
        web: {}
        windows: {}
    routes:
      chat:
        title: "Chat"
        linux: {open: "http://127.0.0.1:5173/route/chat"}
        android: {open: "mochie://route/chat"}
        harmony: {open: "mochie://route/chat"}
        ios: {open: "mochie://route/chat"}
        macos: {open: "mochie://route/chat"}
        web: {open: "/route/chat"}
        windows: {open: "mochie://route/chat"}
    matrix:
      default: {target: web, route: chat, theme: light}
      linux-chat-light: {target: linux, route: chat, theme: light}
    """

    @Test("loadResilient opens 6/7 targets for mochie-like YAML while strict load rejects it")
    func resilientLoadQuarantinesLinuxOnly() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p0-resilient-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let yamlURL = dir.appendingPathComponent("faber.yaml")
        try Self.mochieLikeYAML.write(to: yamlURL, atomically: true, encoding: .utf8)

        // Strict load MUST fail closed (gate invariant).
        #expect(throws: Error.self) {
            _ = try FaberManifest.load(from: yamlURL)
        }

        // Resilient load opens 6/7 valid targets and quarantines linux cleanly.
        let result = try FaberManifest.loadResilient(from: yamlURL)
        #expect(result.isPartial == true)
        #expect(result.manifest.targets.count == 6)
        #expect(result.manifest.targets["linux"] == nil)
        #expect(result.manifest.targets["macos"] != nil)
        #expect(result.manifest.targets["ios"] != nil)
        #expect(result.manifest.targets["android"] != nil)
        #expect(result.manifest.targets["windows"] != nil)
        #expect(result.manifest.targets["harmony"] != nil)
        #expect(result.manifest.targets["web"] != nil)
        #expect(result.manifest.matrix["linux-chat-light"] == nil)
        #expect(result.manifest.matrix["default"] != nil)
        #expect(result.manifest.routes["chat"]?.targets["linux"] == nil)

        let linuxDiag = try #require(result.quarantinedPlatforms[.linux])
        #expect(linuxDiag.code == "CONFIG_LINUX_MISSING_LIBADWAITA")
        #expect(linuxDiag.suggestedPatchPath == "platforms.linux.libadwaita")
        #expect(linuxDiag.suggestedPatchValue == "1.5")
    }

    @Test("FaberErrorCatalog maps raw probe IDs and RPC errors to plain English without leaks")
    func errorCatalogSanitizesProbeIDsAndRPCErrors() {
        let rawProbes = [
            "limaJSONInventory",
            "avdMatch",
            "devEco61",
            "bootCompleted",
            "grimPNG",
            "atSPI2",
            "notoSansCJKSC",
            "verifiedStop",
        ]
        for probe in rawProbes {
            let desc = FaberErrorCatalog.describe("Incomplete evidence: \(probe)", platform: .linux)
            #expect(!desc.title.contains(probe))
            #expect(!desc.summary.contains(probe))
            #expect(desc.technicalDetails?.contains(probe) == true)
        }

        let connRefused = FaberErrorCatalog.describe("net::ERR_CONNECTION_REFUSED at http://127.0.0.1:5173", platform: .web)
        #expect(connRefused.code == "ERR_CONNECTION_REFUSED")
        #expect(connRefused.title.contains("Web server"))
        #expect(!connRefused.summary.contains("ERR_CONNECTION_REFUSED"))

        let bundleMissing = FaberErrorCatalog.describe("LSCopyApplicationURLsForBundleIdentifier failed", platform: .macos)
        #expect(bundleMissing.code == "APP_BUNDLE_NOT_FOUND")
        #expect(!bundleMissing.summary.contains("LSCopyApplicationURLsForBundleIdentifier"))

        let rpc = FaberErrorCatalog.describe("Session failed", platform: .windows, code: -32003)
        #expect(rpc.code == "-32003")
        #expect(rpc.technicalDetails?.contains("-32003") == true)
        #expect(!rpc.summary.contains("-32003"))
    }

    @Test("FaberRemediation unifies canonical provision commands")
    func remediationCanonicalCommand() {
        for platform in FaberPlatform.allCases {
            let cmd = FaberRemediation.command(for: platform, cliName: "faber")
            #expect(cmd == "faber target provision \(platform.rawValue)")
        }
        #expect(FaberRemediation.command(for: .linux, name: "faber-linux-gnome", cliName: "faber")
            == "faber target provision linux --name faber-linux-gnome")
    }
}
