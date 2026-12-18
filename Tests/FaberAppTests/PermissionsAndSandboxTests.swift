import FaberConformance
import FaberProtocol
import Foundation
import Testing
@testable import FaberApp

@Suite("Permissions Settings, Security-Scoped Bookmarks & MAS Full Workbench (#2180)")
struct PermissionsAndSandboxTests {
    private static func makeIsolatedDefaults() -> (suite: String, defaults: UserDefaults) {
        let suite = "review.faber.tests.permissions.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (suite, defaults)
    }

    @Test("Project folder bookmark persists across manager instances, tracks readability, and revokes cleanly")
    @MainActor
    func projectFolderBookmarkLifecycle() throws {
        let (suite, defaults) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempRepo = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bookmark-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRepo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRepo) }

        let manager = FaberPermissionsManager(userDefaults: defaults)
        #expect(manager.grantedFolders.isEmpty)

        let granted = try #require(manager.grantFolderAccess(for: tempRepo))
        #expect(granted.isReadable == true)
        #expect(granted.path == tempRepo.standardizedFileURL.path)
        #expect(manager.grantedFolders.count == 1)

        // Simulate app relaunch with a brand new manager reading the same UserDefaults.
        let relaunched = FaberPermissionsManager(userDefaults: defaults)
        #expect(relaunched.grantedFolders.count == 1)
        #expect(relaunched.grantedFolders.first?.path == tempRepo.standardizedFileURL.path)
        #expect(relaunched.grantedFolders.first?.isReadable == true)
        #expect(relaunched.resolveBookmarkedURL(for: tempRepo.path)?.standardizedFileURL == tempRepo.standardizedFileURL)

        // Revoke removes persisted bookmark cleanly.
        relaunched.revokeFolderAccess(id: granted.id)
        #expect(relaunched.grantedFolders.isEmpty)

        let afterRevoke = FaberPermissionsManager(userDefaults: defaults)
        #expect(afterRevoke.grantedFolders.isEmpty)
    }

    @Test("macOS System Permissions report live status in Direct builds and N/A in App Store Sandbox, with valid System Settings URLs")
    @MainActor
    func systemPermissionsStateAndDeepLinks() {
        let (suite, defaults) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(FaberSystemPermissionID.accessibility.systemSettingsURLString.contains("Privacy_Accessibility"))
        #expect(FaberSystemPermissionID.screenRecording.systemSettingsURLString.contains("Privacy_ScreenCapture"))

        let manager = FaberPermissionsManager(
            userDefaults: defaults,
            accessibilityStatusProvider: { true },
            screenRecordingStatusProvider: { false }
        )

        #if !DirectStudio || FABER_APP_STORE
        #expect(manager.status(for: .accessibility) == .notApplicableInSandbox)
        #expect(manager.status(for: .screenRecording) == .notApplicableInSandbox)
        #expect(manager.companionStatus == .sandboxedGuidance)
        #else
        #expect(manager.status(for: .accessibility) == .granted)
        #expect(manager.status(for: .screenRecording) == .notGranted)
        #endif
    }

    @Test("In-process Static Design-System Audit + Asset-Binary Audit runs cleanly without subprocesses and updates Workbench state")
    @MainActor
    func inProcessStaticAndAssetAuditRunsInWorkbench() async throws {
        let (suite, defaults) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempRepo = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-static-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRepo.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempRepo.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRepo) }

        let manifestYAML = """
        version: 1
        project:
          id: audit-demo
          name: Audit Demo
        targets:
          macosMain:
            platform: macos
            app: "review.faber.demo"
            posture: desktop
            viewport: [1280, 800]
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
        routes:
          home:
            title: "Home"
            macosMain: { open: "demo://home" }
            webDesktop: { open: "/" }
        """
        try manifestYAML.write(to: tempRepo.appendingPathComponent("faber.yaml"), atomically: true, encoding: .utf8)

        // Add a Swift file with a hardcoded hex color and fixed font size
        let swiftFile = """
        import SwiftUI
        struct SampleView: View {
            let accent = "#FF00AA"
            var body: some View {
                Text("Hello").font(.system(size: 15))
            }
        }
        """
        try swiftFile.write(to: tempRepo.appendingPathComponent("Sources/SampleView.swift"), atomically: true, encoding: .utf8)

        // Add a 0-byte broken PNG asset to verify Asset-Binary Audit catches it in-process
        try Data().write(to: tempRepo.appendingPathComponent("Assets/empty.png"))

        let permissions = FaberPermissionsManager(userDefaults: defaults)
        let vm = WorkbenchViewModel(userDefaults: defaults, permissionsManager: permissions)
        vm.loadProject(at: tempRepo)

        #expect(vm.projectURL?.standardizedFileURL == tempRepo.standardizedFileURL)
        #expect(permissions.grantedFolders.count == 1)

        let result = try #require(await vm.runInProcessStaticAndAssetAudit(for: "macosMain"))
        #expect(result.sourceFilesScanned >= 1)
        #expect(result.assetFilesScanned >= 1)
        #expect(result.staticFindingCount >= 2)
        #expect(result.assetFindingCount >= 1)
        #expect(result.receipt.status == .fail) // empty.png is a measured error
        #expect(vm.targetState(id: "macosMain")?.auditReceipt == result.receipt)
        #expect(vm.runLedger.first?.kind == "audit.run")
        #expect(vm.lastStaticAuditSummary != nil)

        #if !DirectStudio || FABER_APP_STORE
        await vm.wakeTarget("macosMain")
        #expect(vm.liveRuntimeGuidanceBanner != nil)
        #expect(vm.liveRuntimeGuidanceBanner?.contains("App Sandbox") == true)
        #endif
    }

    @Test("FaberAppStore.entitlements is strictly App Sandbox compliant with security-scoped bookmarks")
    func appStoreEntitlementsCompliance() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let entitlementsURL = repoRoot.appendingPathComponent("Packaging/FaberAppStore.entitlements")
        let data = try Data(contentsOf: entitlementsURL)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        #expect(plist["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(plist["com.apple.security.files.user-selected.read-write"] as? Bool == true)
        #expect(plist["com.apple.security.files.bookmarks.app-scope"] as? Bool == true)
        #expect(plist["com.apple.security.virtualization"] == nil)
        #expect(plist.keys.contains(where: { $0.contains("temporary-exception") }) == false)
    }
}
