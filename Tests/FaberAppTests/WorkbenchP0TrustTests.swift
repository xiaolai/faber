@testable import FaberPluginUICraft
import FaberCore
import FaberProtocol
import Foundation
import Testing

@Suite("Workbench P0 Trust Tests (D1, D2, D6)")
@MainActor
struct WorkbenchP0TrustTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "review.faber.p0.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("WorkbenchViewModel never falls back to com.example.starter / Starter.exe / :4173")
    func noStarterFallbackWhenNoProjectOpen() {
        let defaults = makeDefaults()
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p0-empty-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let stateURL = tmpDir.appendingPathComponent("workbench-state.json")
        let vm = WorkbenchViewModel(userDefaults: defaults, workbenchStateURL: stateURL)

        #expect(vm.manifest == nil)
        #expect(vm.targets.isEmpty)
        #expect(vm.projectDisplayName == "No Project Open")
        #expect(vm.primaryBundleIdentifier == nil)
        #expect(vm.suggestedBrowserURL == nil)
    }

    @Test("WorkbenchStateStore rejects temp manifests cleanly on startup and detects temp paths")
    func tempManifestGuard() throws {
        #expect(WorkbenchStateStore.isTempManifestPath("/tmp/demo/faber.yaml"))
        #expect(WorkbenchStateStore.isTempManifestPath("/var/folders/ab/cd1234/T/faber-test/contracts/faber.routes.json"))
        #expect(!WorkbenchStateStore.isTempManifestPath("/Users/example/projects/mochie/clients/faber.yaml"))

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p0-state-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let stateURL = tmpDir.appendingPathComponent("workbench-state.json")
        _ = try WorkbenchStateStore.publish(
            manifestPath: "/tmp/nonexistent-\(UUID().uuidString)/faber.yaml",
            source: "test",
            owner: .daemon,
            to: stateURL
        )
        #expect(WorkbenchStateStore.readValidForStartup(from: stateURL, discardStale: false, allowTemp: false) == nil)
    }

    @Test("WorkbenchViewModel opens mochie-like partial faber.yaml with 6/7 targets and linux quarantined")
    func workbenchOpensPartialProject() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p0-wb-mochie-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let yaml = """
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
          macos: {platform: macos, posture: desktop}
          ios: {platform: ios, posture: phone}
          android: {platform: android, posture: phone}
          windows: {platform: windows, posture: desktop}
          harmony: {platform: harmony, posture: phone}
          web: {platform: web, app: "http://127.0.0.1:4173", posture: desktop, viewport: [1440, 900]}
          linux: {platform: linux, toolkit: gtk4, posture: desktop}
        """
        let yamlURL = dir.appendingPathComponent("faber.yaml")
        try yaml.write(to: yamlURL, atomically: true, encoding: .utf8)

        let defaults = makeDefaults()
        let vm = WorkbenchViewModel(userDefaults: defaults, workbenchStateURL: dir.appendingPathComponent("state.json"))
        vm.loadProject(at: dir)

        #expect(vm.manifest != nil)
        #expect(vm.targets.count == 6)
        #expect(vm.quarantinedPlatforms[.linux]?.code == "CONFIG_LINUX_MISSING_LIBADWAITA")
        #expect(vm.liveRuntimeGuidanceBanner?.contains("Linux") == true)
        #expect(vm.projectLoadError == nil)
    }
}
