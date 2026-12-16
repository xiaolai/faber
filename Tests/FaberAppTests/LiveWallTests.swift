#if !FABER_APP_STORE
import FaberRuntime
import Foundation
import Testing
@testable import FaberApp

private final class StubLiveWallExecutor: RuntimeCommandExecutor, @unchecked Sendable {
    let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])

    func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        if spec.executable == "which" {
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "tool")\n")
        }
        if spec.executable == "sysctl" {
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
        }
        if spec.executable == "/usr/bin/ssh", let cmd = spec.arguments.last {
            if cmd.contains("sw_vers") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "26.0\n")
            }
            if cmd.contains("/bin/cat") {
                return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
            }
        }
        if spec.executable == "adb" && spec.arguments.contains("screencap") {
            return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
        }
        if spec.executable == "/usr/sbin/screencapture", let outPath = spec.arguments.last {
            try? fakePNG.write(to: URL(fileURLWithPath: outPath))
            return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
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

    @Test("LiveWallViewModel wires startSession, navigate, captureSnapshot, runFlow, refreshStatus, and stopSession")
    @MainActor
    func liveWallAsyncSessionLifecycleAndCaptures() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lw-lifecycle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let sessionsFile = tmpDir.appendingPathComponent("sessions.json")
        let capturesDir = tmpDir.appendingPathComponent("captures", isDirectory: true)

        let manager = LiveSessionManager(executor: StubLiveWallExecutor(), sessionsFileURL: sessionsFile)
        let manifest = RouteManifest(
            version: "1.0",
            app: "Gravitas",
            deepLinkScheme: "gravitas",
            routes: [
                RouteDefinition(
                    id: "home",
                    title: "Home",
                    group: "Primary",
                    deepLink: "gravitas://home",
                    fixtures: [],
                    platforms: [.web, .macos, .ios, .android]
                ),
                RouteDefinition(
                    id: "settings",
                    title: "Settings",
                    group: "Secondary",
                    deepLink: "gravitas://settings",
                    fixtures: [],
                    platforms: [.web, .macos, .ios, .android]
                ),
            ],
            flows: [
                RouteFlow(
                    id: "foldable-posture-check",
                    title: "Foldable Posture Check",
                    steps: [
                        RouteFlowStep(
                            fromRoute: "home",
                            action: RouteFlowAction(kind: .posture, posture: .unfolded),
                            toRoute: "home",
                            assertions: ["posture==unfolded"]
                        ),
                    ]
                ),
            ]
        )
        let vm = LiveWallViewModel(
            manifest: manifest,
            sessionManager: manager,
            captureOutputDirectory: capturesDir
        )
        vm.settleMs = 0

        // 1. Start macOS session (remote host) -> populates activeSessions & attachedVMMetadata
        vm.remoteHost = "remote-build-mini"
        let macSession = await vm.startSession(for: .macos)
        #expect(macSession != nil)
        #expect(vm.isSessionActive(for: .macos))
        #expect(vm.attachedVMMetadata[.macos]?.sessionId == macSession?.sessionId)
        #expect(vm.lastSessionError == nil)

        // 2. Refresh status -> syncs activeSessions & attachedVMMetadata from manager
        await vm.refreshStatus()
        #expect(vm.statusReport?.activeSessions.contains(where: { $0.platform == .macos }) == true)
        #expect(vm.attachedVMMetadata[.macos]?.host == "remote-build-mini")

        // 3. Navigate & Capture snapshot -> populates capturedFramePaths[.macos]
        let navReceipt = await vm.navigate(to: "home", platform: .macos)
        #expect(navReceipt?.ok == true)
        let snapReceipt = await vm.captureSnapshot(for: .macos)
        #expect(snapReceipt?.ok == true)
        #expect(vm.capturedFramePaths[.macos] == snapReceipt?.outputPath)
        #expect(FileManager.default.fileExists(atPath: snapReceipt?.outputPath ?? ""))

        // 4. Run flow on Android -> populates capturedFramePaths[.android] and lastFlowReport
        vm.remoteHost = ""
        let flowReport = await vm.runFlow(flowId: "foldable-posture-check", platform: .android)
        #expect(flowReport?.ok == true)
        #expect(vm.lastFlowReport?.flowId == "foldable-posture-check")
        #expect(vm.capturedFramePaths[.android] != nil)

        // 5. Stop macOS session -> clears activeSessions & attachedVMMetadata
        vm.remoteHost = "remote-build-mini"
        let stopReceipt = await vm.stopSession(for: .macos)
        #expect(stopReceipt?.ok == true)
        #expect(vm.isSessionActive(for: .macos) == false)
        #expect(vm.attachedVMMetadata[.macos] == nil)
    }
}
#endif
