#if !FABER_APP_STORE
import FaberRuntime
import Foundation
import Testing
@testable import FaberApp

private final class StubLiveWallExecutor: RuntimeCommandExecutor, @unchecked Sendable {
    func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        if spec.executable == "which" {
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "tool")\n")
        }
        if spec.executable == "sysctl" {
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
        }
        return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
    }
}

@Suite("Faber Studio Live Wall Tests (Phase 2, #1691)")
struct LiveWallTests {
    @Test("LiveWallViewModel loads contracts/faber.routes.json from a repository and groups routes")
    @MainActor
    func loadRepositoryAndGroupRoutes() throws {
        let tmpRepo = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-livewall-repo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRepo) }
        try FileManager.default.createDirectory(at: tmpRepo, withIntermediateDirectories: true)

        let manifest = RouteManifest.starter(app: "Gravitas", deepLinkScheme: "gravitas")
        try manifest.save(to: RouteManifest.manifestURL(inRepo: tmpRepo))

        let vm = LiveWallViewModel()
        vm.loadRepository(at: tmpRepo)

        #expect(vm.repoLoadError == nil)
        #expect(vm.manifest.app == "Gravitas")
        #expect(vm.validationResult.valid == true)
        #expect(vm.groupedRoutes.count == 2)
        #expect(vm.selectedRouteId == "home")

        // Missing manifest surfaces clean error without crashing
        let emptyDir = tmpRepo.appendingPathComponent("missing", isDirectory: true)
        vm.loadRepository(at: emptyDir)
        #expect(vm.repoLoadError != nil)
    }

    @Test("LiveWallViewModel steps through Flows (Before -> Action -> After) and resolves deep links")
    @MainActor
    func flowSteppingAndDeepLinks() {
        let manifest = RouteManifest.starter(app: "Gravitas", deepLinkScheme: "gravitas")
        let vm = LiveWallViewModel(manifest: manifest)

        vm.selectFlow("home-to-settings")
        #expect(vm.selectedRouteId == "home")
        #expect(vm.isShowingFlowAfterState == false)
        #expect(vm.canStepFlowBackward == false)
        #expect(vm.canStepFlowForward == true)

        vm.stepFlowForward()
        #expect(vm.isShowingFlowAfterState == true)
        #expect(vm.selectedRouteId == "settings")
        #expect(vm.canStepFlowBackward == true)

        vm.stepFlowBackward()
        #expect(vm.isShowingFlowAfterState == false)
        #expect(vm.selectedRouteId == "home")

        // Appearance, Fixture, Posture, and Web Base URL resolution
        vm.appearance = .dark
        vm.fixture = .streaming
        vm.posture = .unfolded
        vm.webBaseURL = "http://127.0.0.1:5173"
        let link = vm.resolvedDeepLink(for: .web)
        #expect(link.contains("fixture=Streaming"))
        #expect(link.contains("theme=dark"))
        #expect(vm.activeContextJSONPreview.contains("\"posture\" : \"unfolded\""))
    }

    @Test("LiveWallViewModel Click-to-Pin Issue records coordinates and exports clean JSON & Markdown")
    @MainActor
    func clickToPinAndExport() throws {
        let manifest = RouteManifest.starter(app: "Gravitas", deepLinkScheme: "gravitas")
        let vm = LiveWallViewModel(manifest: manifest)
        vm.selectRoute("settings")
        vm.appearance = .dark
        vm.fixture = .error
        vm.posture = .unfolded

        let pin = vm.addPinnedIssue(
            platform: .macos,
            normalizedX: 0.42,
            normalizedY: 0.78,
            note: "Inspector divider clips in dark mode"
        )
        #expect(vm.pinnedIssues.count == 1)
        #expect(vm.pinnedIssues(for: .macos).count == 1)
        #expect(vm.pinnedIssues(for: .ios).isEmpty)
        #expect(pin.routeId == "settings")
        #expect(pin.theme == .dark)
        #expect(pin.fixture == "Error")
        #expect(pin.posture == .unfolded)

        // JSON export round-trips cleanly
        let jsonString = vm.exportPinnedIssuesJSON()
        let decoded = try JSONDecoder().decode(PinnedIssuesExportBundle.self, from: Data(jsonString.utf8))
        #expect(decoded.app == "Gravitas")
        #expect(decoded.issueCount == 1)
        #expect(decoded.issues[0].routeId == "settings")
        #expect(decoded.issues[0].platform == .macos)
        #expect(decoded.issues[0].normalizedPoint.x == 0.42)
        #expect(decoded.issues[0].normalizedPoint.y == 0.78)
        #expect(decoded.issues[0].note == "Inspector divider clips in dark mode")

        // Markdown export includes all structured fields
        let md = vm.exportPinnedIssuesMarkdown()
        #expect(md.contains("`settings` on `macos`"))
        #expect(md.contains("(0.42, 0.78)"))
        #expect(md.contains("Inspector divider clips in dark mode"))

        // Update & remove
        vm.updatePinnedIssueNote(id: pin.id, note: "Updated note")
        #expect(vm.pinnedIssues[0].note == "Updated note")
        vm.removePinnedIssue(id: pin.id)
        #expect(vm.pinnedIssues.isEmpty)
    }

    @Test("LiveWallViewModel refreshes live capabilities showing linux and macos implemented")
    @MainActor
    func liveCapabilitiesRefresh() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lw-sess-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let manager = LiveSessionManager(executor: StubLiveWallExecutor(), sessionsFileURL: tmp)
        let vm = LiveWallViewModel(sessionManager: manager)
        vm.refreshCapabilitiesSynchronously()

        #expect(vm.statusError == nil)
        #expect(vm.statusReport?.capabilities.count == 7)
        #expect(vm.capability(for: .linux)?.implemented == true)
        #expect(vm.capability(for: .macos)?.implemented == true)
    }
}
#endif
