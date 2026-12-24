import AppKit
import CoreGraphics
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

private func isolatedAndroidReply(_ spec: RuntimeCommandSpec) -> RuntimeCommandOutput? {
    guard spec.executable == "adb" else { return nil }
    if spec.arguments == ["devices"] {
        return .init(exitCode: 0, stdoutString: "List of devices attached\nemulator-5554 device\n")
    }
    switch spec.arguments.last {
    case "sys.boot_completed": return .init(exitCode: 0, stdoutString: "1")
    case "name": return .init(exitCode: 0, stdoutString: "Fold\nOK\n")
    case "print-state": return .init(exitCode: 0, stdoutString: "2")
    default: return nil
    }
}

private final class StubLiveWallExecutor: RuntimeCommandExecutor, @unchecked Sendable {
    let fakePNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

    func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        if let reply = isolatedAndroidReply(spec) { return reply }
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
        if spec.executable == "limactl", spec.arguments.contains("grim") || spec.arguments.last?.contains("grim -") == true {
            return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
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
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suite = "review.faber.tests.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        return (ud, suite)
    }

    @Test("LiveWallViewModel loads contracts/faber.routes.json from a repository and groups routes")
    @MainActor
    func loadRepositoryAndGroupRoutes() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-livewall-repo-\(UUID().uuidString)", isDirectory: true)
        let tmpRepo = tmpRoot.appendingPathComponent("repo", isDirectory: true)
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        try FileManager.default.createDirectory(at: tmpRepo, withIntermediateDirectories: true)

        let manifest = RouteManifest.starter(app: "Mochie", deepLinkScheme: "mochie")
        try manifest.save(to: RouteManifest.manifestURL(inRepo: tmpRepo))

        let manager = LiveSessionManager(
            executor: StubLiveWallExecutor(),
            sessionsFileURL: tmpRoot.appendingPathComponent("sessions.json")
        )
        let vm = LiveWallViewModel(
            sessionManager: manager,
            captureOutputDirectory: tmpRoot.appendingPathComponent("captures", isDirectory: true),
            userDefaults: defaults
        )
        vm.loadRepository(at: tmpRepo)

        #expect(vm.repoLoadError == nil)
        #expect(vm.manifest.app == "Mochie")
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
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-livewall-flow-\(UUID().uuidString)", isDirectory: true)
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        let manager = LiveSessionManager(
            executor: StubLiveWallExecutor(),
            sessionsFileURL: tmpRoot.appendingPathComponent("sessions.json")
        )
        let manifest = RouteManifest.starter(app: "Gravitas", deepLinkScheme: "gravitas")
        let vm = LiveWallViewModel(
            manifest: manifest,
            sessionManager: manager,
            captureOutputDirectory: tmpRoot.appendingPathComponent("captures", isDirectory: true),
            userDefaults: defaults
        )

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
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lw-pin-\(UUID().uuidString)", isDirectory: true)
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        let manager = LiveSessionManager(
            executor: StubLiveWallExecutor(),
            sessionsFileURL: tmpRoot.appendingPathComponent("sessions.json")
        )
        let manifest = RouteManifest.starter(app: "Gravitas", deepLinkScheme: "gravitas")
        let vm = LiveWallViewModel(
            manifest: manifest,
            sessionManager: manager,
            captureOutputDirectory: tmpRoot.appendingPathComponent("captures", isDirectory: true),
            userDefaults: defaults
        )
        vm.selectRoute("settings")
        vm.appearance = .dark
        vm.fixture = .error
        vm.posture = .unfolded

        let pin = try #require(vm.addPinnedIssue(
            platform: .macos,
            normalizedX: 0.42,
            normalizedY: 0.78,
            note: "Inspector divider clips in dark mode"
        ))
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
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = LiveWallViewModel(sessionManager: manager, userDefaults: defaults)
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
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = LiveWallViewModel(
            manifest: manifest,
            sessionManager: manager,
            captureOutputDirectory: capturesDir,
            userDefaults: defaults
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

    @Test("LiveWallViewModel falls back to runners.json per-platform SSH host when remoteHost is empty and allows override")
    @MainActor
    func liveWallUsesRunnersJSONFallbackAndOverride() async throws {
        final class HostAwareStubAdapter: LiveSurfaceAdapter, @unchecked Sendable {
            let platform: LivePlatform
            let isImplemented: Bool = true
            let reachableHosts: Set<String>
            var stopConfirmed = true
            var lastProbedHost: String?
            var lastStartHost: String?
            var lastNavigateHost: String?
            var lastCaptureHost: String?

            init(platform: LivePlatform, reachableHosts: Set<String>) {
                self.platform = platform
                self.reachableHosts = reachableHosts
            }

            func probe(host: String?) -> LiveCapabilityStatus {
                lastProbedHost = host
                let effective = host ?? "local"
                return LiveCapabilityStatus(
                    platform: platform,
                    tier: platform.tier,
                    available: reachableHosts.contains(effective),
                    implemented: true,
                    host: effective,
                    tools: []
                )
            }

            func start(options: LiveStartOptions) throws -> LiveSession {
                lastStartHost = options.host
                return LiveSession(
                    sessionId: "\(platform.rawValue)-sess-1",
                    platform: platform,
                    device: options.device,
                    posture: options.posture,
                    host: options.host ?? "local",
                    status: "running",
                    startedAt: "2026-01-01T00:00:00Z",
                    metadata: [:]
                )
            }

            func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
                LiveActionReceipt(ok: stopConfirmed, platform: platform, action: "stop",
                                  detail: stopConfirmed ? "stopped on \(host ?? "local")" : "stop rejected")
            }

            func navigate(
                route: RouteDefinition,
                deepLink: String,
                fixture: String?,
                theme: LiveTheme?,
                session: LiveSession?
            ) throws -> LiveActionReceipt {
                lastNavigateHost = session?.host
                return LiveActionReceipt(ok: true, platform: platform, action: "navigate", detail: "ok")
            }

            func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
                LiveActionReceipt(ok: true, platform: platform, action: "input", detail: "ok")
            }

            func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
                lastCaptureHost = session?.host
                return LiveCaptureReceipt(ok: true, platform: platform, outputPath: outputPath, bytes: 16)
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lw-runners-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let configURL = tmpDir.appendingPathComponent("runners.json")
        let sessionsURL = tmpDir.appendingPathComponent("sessions.json")
        let json = """
        {
          "schemaVersion": "1.0",
          "runners": {
            "windows": { "transport": "ssh", "host": "win-runner-lab", "enabled": true }
          }
        }
        """
        try Data(json.utf8).write(to: configURL)

        let registry = try RunnerProfileRegistry.load(from: configURL)
        let winStub = HostAwareStubAdapter(platform: .windows, reachableHosts: ["win-runner-lab", "override-win"])
        let webStub = HostAwareStubAdapter(platform: .web, reachableHosts: ["local", "override-win"])
        let manager = LiveSessionManager(
            sessionsFileURL: sessionsURL,
            customAdapters: [.windows: winStub, .web: webStub],
            runnerRegistry: registry
        )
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
                    platforms: [.web, .windows]
                ),
            ],
            flows: []
        )
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = LiveWallViewModel(
            manifest: manifest,
            sessionManager: manager,
            captureOutputDirectory: tmpDir.appendingPathComponent("captures", isDirectory: true),
            userDefaults: defaults
        )

        // 1. Empty UI SSH Host falls back to runners.json ("win-runner-lab" for Windows, local for Web).
        vm.remoteHost = ""
        #expect(vm.resolvedHost(for: .windows) == "win-runner-lab")
        #expect(vm.resolvedHost(for: .web) == nil)

        await vm.refreshStatus()
        let winCap = try #require(vm.capability(for: .windows))
        let webCap = try #require(vm.capability(for: .web))
        #expect(winCap.available == true)
        #expect(winCap.host == "win-runner-lab")
        #expect(vm.capabilityStatusLabel(for: winCap) == "Ready (win-runner-lab)")
        #expect(vm.capabilityPillLabel(for: winCap, platform: .windows) == "Ready · win-runner-lab")
        #expect(webCap.available == true)
        #expect(webCap.host == "local")
        #expect(vm.capabilityStatusLabel(for: webCap) == "Ready")

        // 2. Session lifecycle (start / navigate / capture) with blank remoteHost routes to runners.json host.
        let started = await vm.startSession(for: .windows)
        #expect(started?.host == "win-runner-lab")
        #expect(winStub.lastStartHost == "win-runner-lab")
        let nav = await vm.navigate(to: "home", platform: .windows)
        #expect(nav?.ok == true)
        #expect(winStub.lastNavigateHost == "win-runner-lab")
        let cap = await vm.captureSnapshot(for: .windows)
        #expect(cap?.ok == true)
        #expect(winStub.lastCaptureHost == "win-runner-lab")

        winStub.stopConfirmed = false
        let rejected = await vm.stopSession(for: .windows)
        #expect(rejected == nil)
        #expect(vm.activeSession(for: .windows)?.sessionId == started?.sessionId)
        #expect(vm.platformErrors[.windows] == "stop rejected")
        #expect(!vm.isPlatformBusy(.windows))
        let errors = try manager.wallErrorsReport(platform: .windows)
        #expect(!errors.ok)
        #expect(errors.lastErrorMessage == "stop rejected")

        // 3. Non-empty UI SSH Host overrides runners.json.
        vm.remoteHost = "override-win"
        #expect(vm.resolvedHost(for: .windows) == "override-win")
        await vm.refreshStatus()
        let winOverride = try #require(vm.capability(for: .windows))
        #expect(winOverride.available == true)
        #expect(winOverride.host == "override-win")
        #expect(vm.capabilityStatusLabel(for: winOverride) == "Ready (override-win)")

        // 4. Unreachable remote host surfaces clean "Offline (<host>)" label rather than "Installed: No".
        vm.remoteHost = "unreachable-win"
        await vm.refreshStatus()
        let winOffline = try #require(vm.capability(for: .windows))
        #expect(winOffline.available == false)
        #expect(vm.capabilityStatusLabel(for: winOffline) == "Offline (unreachable-win)")
    }

    @Test("Web Base URL resolves custom-scheme routes to HTTPS, auto-captures on Start/Navigate, isolates bundleId, and syncs CLI state")
    @MainActor
    func webResolutionAutoCaptureAndCLISync() async throws {
        final class ScriptedExecutor: RuntimeCommandExecutor, @unchecked Sendable {
            let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x11, 0x22, 0x33])
            private let lock = NSLock()
            private var _shouldFailWebCapture = false
            private var _capturedPlaywrightURLs: [String] = []
            private var _sshHosts: [String] = []

            var shouldFailWebCapture: Bool {
                get { lock.withLock { _shouldFailWebCapture } }
                set { lock.withLock { _shouldFailWebCapture = newValue } }
            }
            var capturedPlaywrightURLs: [String] { lock.withLock { _capturedPlaywrightURLs } }
            var sshHosts: [String] { lock.withLock { _sshHosts } }

            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                if spec.executable == "/usr/bin/ssh" {
                    if let dashDashIdx = spec.arguments.firstIndex(of: "--"),
                       dashDashIdx + 1 < spec.arguments.count {
                        let host = spec.arguments[dashDashIdx + 1]
                        lock.withLock { _sshHosts.append(host) }
                    }
                    if let last = spec.arguments.last, last.contains("-EncodedCommand ") {
                        let enc = String(last.split(separator: " ").last ?? "")
                        let decoded = WindowsLiveAdapter.decodePowerShellCommand(enc) ?? ""
                        if let marker = decoded.range(of: "'start' '--session' '"),
                           let end = decoded[marker.upperBound...].firstIndex(of: "'") {
                            let session = decoded[marker.upperBound..<end]
                            return RuntimeCommandOutput(exitCode: 0, stdoutString:
                                #"{"ok":true,"action":"start","session":"\#(session)"}"#)
                        }
                        if decoded.contains("'health'") {
                            return RuntimeCommandOutput(
                                exitCode: 0,
                                stdoutString: #"{"ok":true,"agentVersion":"1.0.0","osVersion":"Windows 11","arch":"ARM64","dpiScale":1.0,"theme":"light","dotnetVersion":"4.0","hostname":"WIN-RUNNER-LAB"}"#
                            )
                        }
                        if decoded.contains("'capture'") {
                            return RuntimeCommandOutput(exitCode: 0, stdoutString: fakePNG.base64EncodedString())
                        }
                    }
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: #"{"ok":true}"#)
                }
                if spec.executable == "node", spec.arguments.count >= 3,
                   let data = spec.arguments[2].data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let url = json["url"] as? String {
                        lock.withLock { _capturedPlaywrightURLs.append(url) }
                    }
                    if let outPath = json["outputPath"] as? String {
                        if lock.withLock({ _shouldFailWebCapture }) {
                            return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "Simulated capture failure")
                        }
                        try? fakePNG.write(to: URL(fileURLWithPath: outPath))
                    }
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
                }
                if spec.executable == "which" {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "tool")\n")
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lw-sync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let repoDir = tmpDir.appendingPathComponent("mochie-clients", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)

        let manifest = RouteManifest(
            version: "1.0",
            app: "Mochie",
            deepLinkScheme: "mochie",
            webBaseURL: "https://app.mochie.cn",
            macOSBundleID: "im.mochie.app",
            routes: [
                RouteDefinition(
                    id: "auth",
                    title: "Auth",
                    group: "Onboarding",
                    deepLink: "mochie://route/auth",
                    fixtures: [RouteFixture(name: "Populated")],
                    platforms: [.web, .macos, .windows]
                ),
                RouteDefinition(
                    id: "chat",
                    title: "Chat",
                    group: "Primary",
                    deepLink: "mochie://route/chat",
                    fixtures: [RouteFixture(name: "Populated")],
                    platforms: [.web, .macos, .windows]
                ),
            ],
            flows: []
        )
        try manifest.save(to: RouteManifest.manifestURL(inRepo: repoDir))

        let runnersURL = tmpDir.appendingPathComponent("runners.json")
        let runnersJSON = """
        {
          "schemaVersion": "1.0",
          "runners": {
            "windows": { "transport": "ssh", "host": "win-runner-lab", "enabled": true }
          }
        }
        """
        try Data(runnersJSON.utf8).write(to: runnersURL)

        let registry = try RunnerProfileRegistry.load(from: runnersURL)
        let executor = ScriptedExecutor()
        let sessionsURL = tmpDir.appendingPathComponent("sessions.json")
        let cliManager = LiveSessionManager(
            executor: executor,
            sessionsFileURL: sessionsURL,
            runnerRegistry: registry
        )

        // 1. CLI opens workspace & captures Web + Windows frames (zero Studio interaction).
        let openReceipt = try cliManager.openWorkspace(repoURL: repoDir)
        #expect(openReceipt.webBaseURL == "https://app.mochie.cn")
        #expect(openReceipt.targetBundleId == "im.mochie.app")

        _ = try cliManager.start(platform: .web, options: LiveStartOptions(baseURL: "https://app.mochie.cn"))
        let cliWebPNG = tmpDir.appendingPathComponent("cli-web.png")
        let webSnap = try cliManager.snapshot(
            platform: .web,
            outputPath: cliWebPNG.path,
            theme: .light,
            url: "https://app.mochie.cn/route/auth"
        )
        #expect(webSnap.ok && webSnap.bytes == executor.fakePNG.count)

        let cliWinPNG = tmpDir.appendingPathComponent("cli-win.png")
        let winSnap = try cliManager.snapshot(platform: .windows, outputPath: cliWinPNG.path)
        #expect(winSnap.ok && winSnap.bytes == executor.fakePNG.count)
        #expect(executor.sshHosts.contains("win-runner-lab"))

        // 2. Studio ViewModel auto-hydrates repo, webBaseURL, targetBundleId, active sessions, and CLI PNGs.
        let studioManager = LiveSessionManager(
            executor: executor,
            sessionsFileURL: sessionsURL,
            runnerRegistry: registry
        )
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = LiveWallViewModel(
            sessionManager: studioManager,
            captureOutputDirectory: tmpDir.appendingPathComponent("studio-captures", isDirectory: true),
            userDefaults: defaults
        )
        #expect(vm.repoURL?.standardizedFileURL.path == repoDir.standardizedFileURL.path)
        #expect(vm.manifest.app == "Mochie")
        #expect(vm.webBaseURL == "https://app.mochie.cn")
        #expect(vm.targetBundleId == "im.mochie.app")
        #expect(vm.hasHTTPWebURL == true)
        #expect(vm.resolvedDeepLink(for: .web) == "https://app.mochie.cn/route/auth?fixture=Populated&theme=light")
        #expect(vm.capturedFramePaths[.web] == cliWebPNG.path)
        #expect(vm.capturedFramePaths[.windows] == cliWinPNG.path)
        #expect(vm.selectedPlatforms.contains(.windows))
        #expect(vm.effectiveBundleId(for: .macos) == "im.mochie.app")
        #expect(vm.effectiveBundleId(for: .windows) == nil)

        // 3. CLI navigates to 'chat' -> Studio watcher picks up route change seamlessly.
        _ = try cliManager.navigate(manifest: manifest, routeId: "chat", platform: .web, theme: .dark, fixture: "Populated", repoPath: repoDir.path)
        vm.syncFromSharedStateIfAvailable(force: false)
        #expect(vm.selectedRouteId == "chat")
        #expect(vm.appearance == .dark)
        #expect(vm.resolvedDeepLink(for: .web) == "https://app.mochie.cn/route/chat?fixture=Populated&theme=dark")

        // 4. Studio Start & Navigate auto-capture PNGs; failure surfaces clear per-platform error banner.
        vm.remoteHost = "   "
        let startedWin = await vm.startSession(for: .windows)
        #expect(startedWin?.host == "win-runner-lab")
        #expect(vm.platformErrors[.windows] == nil)
        #expect(vm.capturedFramePaths[.windows] != cliWinPNG.path)

        executor.shouldFailWebCapture = true
        let webNav = await vm.navigate(to: "auth", platform: .web)
        #expect(webNav?.ok == true)
        #expect(vm.platformErrors[.web]?.contains("Simulated capture failure") == true)
    }

    @Test("LiveSurfaceCoordinateMapper maps aspect-fit clicks to native pixels, ignores letterbox margins, and reads true DPI-independent PNG pixels")
    func coordinateMappingAndDPIAwarePixelSize() throws {
        // 1. Portrait image (1080x2400) inside wide container (600x400) -> fitted width=180, height=400, originX=210
        let container = CGSize(width: 600, height: 400)
        let portraitPixels = CGSize(width: 1080, height: 2400)
        let fitted = LiveSurfaceCoordinateMapper.aspectFitRect(containerSize: container, imageSize: portraitPixels)
        #expect(abs(fitted.origin.x - 210) < 0.01)
        #expect(abs(fitted.origin.y - 0) < 0.01)
        #expect(abs(fitted.size.width - 180) < 0.01)
        #expect(abs(fitted.size.height - 400) < 0.01)

        // Left & right letterbox margins must return nil (no misfire)
        #expect(LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 50, y: 200), containerSize: container, imagePixelSize: portraitPixels) == nil)
        #expect(LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 500, y: 200), containerSize: container, imagePixelSize: portraitPixels) == nil)

        // Center of fitted rect maps to (540, 1200)
        let centerTap = try #require(
            LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 300, y: 200), containerSize: container, imagePixelSize: portraitPixels)
        )
        #expect(centerTap.pixelX == 540)
        #expect(centerTap.pixelY == 1200)

        // Top-left & bottom-right inside fitted rect clamp cleanly to [0, width-1] x [0, height-1]
        let topLeft = try #require(
            LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 210, y: 0), containerSize: container, imagePixelSize: portraitPixels)
        )
        #expect(topLeft.pixelX == 0)
        #expect(topLeft.pixelY == 0)

        let bottomRight = try #require(
            LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 389.9, y: 399.9), containerSize: container, imagePixelSize: portraitPixels)
        )
        #expect(bottomRight.pixelX == 1079)
        #expect(bottomRight.pixelY == 2399)

        // 2. Landscape image (2560x1600) inside tall container (400x600) -> top/bottom letterbox margins ignored
        let tallContainer = CGSize(width: 400, height: 600)
        let landscapePixels = CGSize(width: 2560, height: 1600)
        #expect(LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 200, y: 10), containerSize: tallContainer, imagePixelSize: landscapePixels) == nil)
        #expect(LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 200, y: 590), containerSize: tallContainer, imagePixelSize: landscapePixels) == nil)
        let landscapeCenter = try #require(
            LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 200, y: 300), containerSize: tallContainer, imagePixelSize: landscapePixels)
        )
        #expect(landscapeCenter.pixelX == 1280)
        #expect(landscapeCenter.pixelY == 800)

        // 3. DPI-scaled NSImage (size=500x1000 points, native backing=1000x2000 pixels) must return 1000x2000
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 1000,
                pixelsHigh: 2000,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        rep.size = NSSize(width: 500, height: 1000)
        let hiDPIImage = NSImage(size: NSSize(width: 500, height: 1000))
        hiDPIImage.addRepresentation(rep)
        let detectedPixels = try #require(LiveSurfaceCoordinateMapper.nativePixelSize(of: hiDPIImage))
        #expect(Int(detectedPixels.width) == 1000)
        #expect(Int(detectedPixels.height) == 2000)
    }

    @Test("LiveWallViewModel interactive tap & keyboard input forward to non-Web devices, refresh PNG, enforce 1-2 col layout, and format Harmony status")
    @MainActor
    func interactiveTapAndKeyboardInputRefreshFrame() async throws {
        final class InteractiveMockExecutor: RuntimeCommandExecutor, @unchecked Sendable {
            let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x99, 0x88])
            private let lock = NSLock()
            var tapArguments: [[String]] = []
            var typeArguments: [[String]] = []
            var keyArguments: [[String]] = []
            var screencapCount = 0

            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                if let reply = isolatedAndroidReply(spec) { return reply }
                if spec.executable == "which" {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "adb")\n")
                }
                if spec.executable == "adb" {
                    if spec.arguments.contains("tap") {
                        lock.lock(); tapArguments.append(spec.arguments); lock.unlock()
                        return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
                    }
                    if spec.arguments.contains("text") {
                        lock.lock(); typeArguments.append(spec.arguments); lock.unlock()
                        return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
                    }
                    if spec.arguments.contains("keyevent") {
                        lock.lock(); keyArguments.append(spec.arguments); lock.unlock()
                        return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
                    }
                    if spec.arguments.contains("screencap") {
                        lock.lock(); screencapCount += 1; lock.unlock()
                        return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
                    }
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lw-tap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let exec = InteractiveMockExecutor()
        let manager = LiveSessionManager(executor: exec, sessionsFileURL: tmpDir.appendingPathComponent("sessions.json"))
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = LiveWallViewModel(
            manifest: RouteManifest.starter(app: "Mochie", deepLinkScheme: "mochie"),
            sessionManager: manager,
            captureOutputDirectory: tmpDir.appendingPathComponent("captures", isDirectory: true),
            userDefaults: defaults
        )
        vm.tapSettleNanoseconds = 0

        // 1. Tap on letterbox margin does nothing
        let marginReceipt = await vm.handleSurfaceTap(
            platform: .android,
            containerPoint: CGPoint(x: 20, y: 250),
            containerSize: CGSize(width: 500, height: 500),
            imagePixelSize: CGSize(width: 1080, height: 2400)
        )
        #expect(marginReceipt == nil)
        #expect(exec.tapArguments.isEmpty)

        // 2. Tap inside fitted rect on Android forwards pixel coords and auto-re-captures
        vm.isPinModeEnabled = false
        let tapReceipt = await vm.handleSurfaceTap(
            platform: .android,
            containerPoint: CGPoint(x: 250, y: 250),
            containerSize: CGSize(width: 500, height: 500),
            imagePixelSize: CGSize(width: 1080, height: 2400)
        )
        #expect(tapReceipt?.ok == true)
        #expect(exec.tapArguments == [["-s", "emulator-5554", "shell", "input", "tap", "540", "1200"]])
        #expect(exec.screencapCount == 1)
        #expect(vm.capturedFramePaths[.android] != nil)
        #expect(vm.tapFeedbacks[.android] == nil)

        // 3. When Pin Issue is ON or platform is .web, handleSurfaceTap does not fire remote tap
        vm.isPinModeEnabled = true
        #expect(await vm.handleSurfaceTap(
            platform: .android,
            containerPoint: CGPoint(x: 250, y: 250),
            containerSize: CGSize(width: 500, height: 500),
            imagePixelSize: CGSize(width: 1080, height: 2400)
        ) == nil)
        vm.isPinModeEnabled = false
        #expect(await vm.handleSurfaceTap(
            platform: .web,
            containerPoint: CGPoint(x: 250, y: 250),
            containerSize: CGSize(width: 500, height: 500),
            imagePixelSize: CGSize(width: 1080, height: 2400)
        ) == nil)
        #expect(exec.tapArguments.count == 1)

        // 4. Text and quick key actions forward and trigger fresh PNG capture
        let typeReceipt = await vm.sendText(platform: .android, text: "hello world")
        #expect(typeReceipt?.ok == true)
        #expect(exec.typeArguments == [["-s", "emulator-5554", "shell", "input", "text", "hello%sworld"]])
        #expect(exec.screencapCount == 2)

        let keyReceipt = await vm.sendKey(platform: .android, key: .enter)
        #expect(keyReceipt?.ok == true)
        #expect(exec.keyArguments == [["-s", "emulator-5554", "shell", "input", "keyevent", "KEYCODE_ENTER"]])
        #expect(exec.screencapCount == 3)

        // 5. Layout mode and Grid columns are strictly Tab/Grid and 1/2 columns
        #expect(LiveWallLayoutMode.allCases == [.tab, .grid])
        #expect(LiveWallGridColumns.allCases.map(\.rawValue) == [1, 2])

        // 6. Harmony capability status distinguishes Not Configured vs Ready (no device)
        let harmonyUnconfigured = LiveCapabilityStatus(
            platform: .harmony,
            tier: 3,
            available: false,
            implemented: true,
            host: "local",
            tools: []
        )
        #expect(vm.capabilityStatusLabel(for: harmonyUnconfigured) == "Not Configured")
        #expect(vm.capabilityPillLabel(for: harmonyUnconfigured, platform: .harmony) == "Not Configured")

        let harmonyNoDevice = LiveCapabilityStatus(
            platform: .harmony,
            tier: 3,
            available: true,
            implemented: true,
            host: "local",
            tools: [],
            devices: []
        )
        #expect(vm.capabilityStatusLabel(for: harmonyNoDevice) == "Ready (no device)")
        #expect(vm.capabilityPillLabel(for: harmonyNoDevice, platform: .harmony) == "Ready · No Device")
    }

    @Test("Opening a standalone manifest preserves the source and project root")
    @MainActor
    func standaloneManifestRestoresExactSourceAndRoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let source = root.appendingPathComponent("custom.JSON")
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let manager = LiveSessionManager(executor: StubLiveWallExecutor(),
                                         sessionsFileURL: root.appendingPathComponent("sessions.json"))
        try RouteManifest.sampleStarter().save(to: source)
        let vm = LiveWallViewModel(sessionManager: manager, userDefaults: defaults)
        vm.loadRepository(at: source)
        #expect(vm.repoURL?.path == root.standardizedFileURL.path)
        #expect(defaults.string(forKey: LiveWallViewModel.lastOpenedRepoDefaultsKey) == source.standardizedFileURL.path)
        defaults.removeObject(forKey: LiveWallViewModel.lastOpenedRepoDefaultsKey)
        let reopened = LiveWallViewModel(sessionManager: manager, userDefaults: defaults)
        #expect(reopened.repoURL?.path == root.standardizedFileURL.path)
        #expect(reopened.repoLoadError == nil)
        #expect(reopened.selectedRouteId == vm.selectedRouteId)
    }

    @Test
    @MainActor
    func lastOpenedRepoPersistenceAndSampleFallback() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lw-persist-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tmpRoot.appendingPathComponent("mochie-clients", isDirectory: true)
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)

        let sessionsA = tmpRoot.appendingPathComponent("sessionsA.json")
        let managerA = LiveSessionManager(executor: StubLiveWallExecutor(), sessionsFileURL: sessionsA)

        // 1. Fresh launch with no opened repo starts cleanly on an empty state, never Gravitas or Starter
        let freshVM = LiveWallViewModel(
            sessionManager: managerA,
            captureOutputDirectory: tmpRoot.appendingPathComponent("capA", isDirectory: true),
            userDefaults: defaults
        )
        #expect(freshVM.repoURL == nil)
        #expect(freshVM.manifest.app == "No Project Open")
        #expect(freshVM.manifest.routes.isEmpty)
        #expect(freshVM.repoDisplayName == "No Project Open")

        // 2. Opening a repo persists path to UserDefaults & live-wall-state.json
        let repoManifest = RouteManifest(
            version: "1.0",
            app: "Mochie",
            deepLinkScheme: "mochie",
            webBaseURL: "https://app.mochie.cn",
            macOSBundleID: "im.mochie.app",
            routes: [
                RouteDefinition(
                    id: "auth",
                    title: "Auth",
                    group: "Onboarding",
                    deepLink: "mochie://route/auth",
                    fixtures: [],
                    platforms: [.web, .macos]
                ),
            ],
            flows: []
        )
        try repoManifest.save(to: RouteManifest.manifestURL(inRepo: repoDir))

        freshVM.loadRepository(at: repoDir)
        #expect(freshVM.repoDisplayName == "mochie-clients")
        #expect(defaults.string(forKey: LiveWallViewModel.lastOpenedRepoDefaultsKey) == repoDir.standardizedFileURL.path)

        // 3. Relaunch with a blank live-wall-state.json still restores last opened repo via UserDefaults
        let sessionsB = tmpRoot.appendingPathComponent("sessionsB.json")
        let managerB = LiveSessionManager(executor: StubLiveWallExecutor(), sessionsFileURL: sessionsB)
        let relaunchedVM = LiveWallViewModel(
            sessionManager: managerB,
            captureOutputDirectory: tmpRoot.appendingPathComponent("capB", isDirectory: true),
            userDefaults: defaults
        )
        #expect(relaunchedVM.repoURL?.standardizedFileURL.path == repoDir.standardizedFileURL.path)
        #expect(relaunchedVM.manifest.app == "Mochie")
        #expect(relaunchedVM.repoDisplayName == "mochie-clients")
        #expect(relaunchedVM.webBaseURL == "https://app.mochie.cn")
        #expect(relaunchedVM.targetBundleId == "im.mochie.app")

        // 4. If saved repo folder is deleted on disk, relaunch falls back cleanly to an empty state with no error
        try FileManager.default.removeItem(at: repoDir)
        let sessionsC = tmpRoot.appendingPathComponent("sessionsC.json")
        let managerC = LiveSessionManager(executor: StubLiveWallExecutor(), sessionsFileURL: sessionsC)
        let missingFallbackVM = LiveWallViewModel(
            sessionManager: managerC,
            captureOutputDirectory: tmpRoot.appendingPathComponent("capC", isDirectory: true),
            userDefaults: defaults
        )
        #expect(missingFallbackVM.repoURL == nil)
        #expect(missingFallbackVM.manifest.app == "No Project Open")
        #expect(missingFallbackVM.manifest.routes.isEmpty)
        #expect(missingFallbackVM.repoDisplayName == "No Project Open")
        #expect(missingFallbackVM.repoLoadError == nil)
    }

    @Test("LiveWallViewModel persists Studio banner errors and errorHistory and clears platform errors on capture success")
    @MainActor
    func studioErrorPersistenceAndClearing() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lw-errors-\(UUID().uuidString)", isDirectory: true)
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)

        final class ToggleExecutor: RuntimeCommandExecutor, @unchecked Sendable {
            var shouldFailLinux = true
            let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])

            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                if spec.executable == "limactl", spec.arguments.contains("grim") || spec.arguments.last?.contains("grim -") == true {
                    if shouldFailLinux {
                        return RuntimeCommandOutput(exitCode: 127, stdout: Data(), stderr: Data("sh: 1: exec: grim: not found".utf8))
                    }
                    return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
                }
                return RuntimeCommandOutput(exitCode: 0, stdout: Data("[]".utf8), stderr: Data())
            }
        }

        let exec = ToggleExecutor()
        let sessionsFile = tmpRoot.appendingPathComponent("sessions.json")
        let wallStateFile = tmpRoot.appendingPathComponent("live-wall-state.json")
        let manager = LiveSessionManager(
            executor: exec,
            sessionsFileURL: sessionsFile,
            liveWallStateURL: wallStateFile
        )
        let vm = LiveWallViewModel(
            sessionManager: manager,
            captureOutputDirectory: tmpRoot.appendingPathComponent("captures", isDirectory: true),
            userDefaults: defaults
        )

        // 1. Trigger a Studio capture failure on Linux.
        let failedReceipt = await vm.captureSnapshot(for: .linux)
        #expect(failedReceipt == nil)
        #expect(vm.platformErrors[.linux] != nil)
        #expect(vm.lastSessionError != nil)

        let reportAfterFail = try manager.wallErrorsReport()
        #expect(reportAfterFail.ok == false)
        #expect(reportAfterFail.platformErrors.count == 1)
        #expect(reportAfterFail.platformErrors.first?.platform == .linux)
        #expect(reportAfterFail.lastBannerError?.platform == .linux)
        #expect(reportAfterFail.lastBannerError?.source == "studio")
        #expect(reportAfterFail.lastBannerError?.action == "capture")
        #expect(reportAfterFail.errorHistory.count == 1)

        // 2. Trigger an Open Repo error (non-platform banner error).
        vm.loadRepository(at: tmpRoot.appendingPathComponent("does-not-exist", isDirectory: true))
        let reportAfterOpenFail = try manager.wallErrorsReport()
        #expect(reportAfterOpenFail.lastBannerError?.platform == nil)
        #expect(reportAfterOpenFail.lastBannerError?.action == "open-repo")
        #expect(reportAfterOpenFail.errorHistory.count == 2)

        // 3. Recover Linux capture cleanly -> active linux card error clears while bounded history retains prior entries.
        exec.shouldFailLinux = false
        let recoveredReceipt = await vm.captureSnapshot(for: .linux)
        #expect(recoveredReceipt?.ok == true)
        #expect(vm.platformErrors[.linux] == nil)

        let reportAfterRecover = try manager.wallErrorsReport()
        #expect(reportAfterRecover.platformErrors.isEmpty)
        #expect(reportAfterRecover.errorHistory.count == 2)
    }

    @Test("LiveWallViewModel persists Web navigation errors to liveWallStateStore and runs flow across all selected platforms")
    @MainActor
    func webNavErrorPersistenceAndMultiPlatformFlow() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lw-wave1-\(UUID().uuidString)", isDirectory: true)
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)

        let manager = LiveSessionManager(
            executor: StubLiveWallExecutor(),
            sessionsFileURL: tmpRoot.appendingPathComponent("sessions.json"),
            liveWallStateURL: tmpRoot.appendingPathComponent("live-wall-state.json")
        )
        let vm = LiveWallViewModel(
            sessionManager: manager,
            captureOutputDirectory: tmpRoot.appendingPathComponent("captures", isDirectory: true),
            userDefaults: defaults
        )
        vm.selectedPlatforms = [.android, .linux]
        vm.manifest = RouteManifest(
            version: "1.0",
            app: "Sample",
            deepLinkScheme: "sample",
            routes: [
                RouteDefinition(id: "home", title: "Home", group: "Primary", deepLink: "sample://home", fixtures: [], platforms: [.android, .linux]),
            ],
            flows: [
                RouteFlow(
                    id: "posture-flow",
                    title: "Posture Flow",
                    steps: [
                        RouteFlowStep(
                            fromRoute: "home",
                            action: RouteFlowAction(kind: .posture, posture: .unfolded),
                            toRoute: "home",
                            assertions: ["posture == unfolded"]
                        ),
                    ]
                ),
            ]
        )

        // 1. Web navigation error is persisted into shared live-wall-state.json and cleared when resolved.
        vm.updateWebNavigationState(isLoading: false, error: "Could not connect to server")
        #expect(vm.platformErrors[.web] == "Could not connect to server")
        let errReport = try manager.wallErrorsReport(platform: .web)
        #expect(errReport.platformErrors.first?.message == "Could not connect to server")

        vm.updateWebNavigationState(isLoading: false, error: nil)
        #expect(vm.platformErrors[.web] == nil)
        let clearedReport = try manager.wallErrorsReport(platform: .web)
        #expect(clearedReport.platformErrors.isEmpty)

        // 2. Run Flow across selected platforms populates frames for both Android and Linux.
        await vm.runFlowAcrossSelectedPlatforms(flowId: "posture-flow")
        #expect(vm.capturedFramePaths[.android] != nil)
        #expect(vm.capturedFramePaths[.linux] != nil)
    }

    @Test("LiveWallViewModel bidirectionally syncs PinnedIssues with shared LiveWallStateStore for CLI parity")
    @MainActor
    func pinnedIssuesBidirectionalSyncWithSharedStore() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-lw-pins-sync-\(UUID().uuidString)", isDirectory: true)
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)

        let sessionsURL = tmpRoot.appendingPathComponent("sessions.json")
        let wallStateURL = tmpRoot.appendingPathComponent("live-wall-state.json")
        let cliManager = LiveSessionManager(
            executor: StubLiveWallExecutor(),
            sessionsFileURL: sessionsURL,
            liveWallStateURL: wallStateURL
        )
        let studioManager = LiveSessionManager(
            executor: StubLiveWallExecutor(),
            sessionsFileURL: sessionsURL,
            liveWallStateURL: wallStateURL
        )

        let vm = LiveWallViewModel(
            sessionManager: studioManager,
            captureOutputDirectory: tmpRoot.appendingPathComponent("captures", isDirectory: true),
            userDefaults: defaults
        )

        // 1. Pinning inside Studio persists into shared live-wall-state.json visible to CLI.
        vm.addPinnedIssue(platform: .macos, normalizedX: 0.4, normalizedY: 0.6, note: "Toolbar spacing")
        let pinsFromCLI = cliManager.pinsReport(platform: .macos)
        #expect(pinsFromCLI.issueCount == 1)
        #expect(pinsFromCLI.issues.first?.note == "Toolbar spacing")

        // 2. Adding a pin from CLI appears in Studio ViewModel upon sync.
        _ = try cliManager.addPin(
            platform: .ios,
            normalizedX: 0.15,
            normalizedY: 0.85,
            note: "Bottom button clipped",
            routeId: "settings",
            fixture: "Populated",
            theme: .dark,
            posture: .phone
        )
        // The GUI still has one pin. Editing it must not drop the previous CLI write.
        let local = try #require(vm.pinnedIssues.first)
        vm.updatePinnedIssueNote(id: local.id, note: "Toolbar spacing revised")
        #expect(cliManager.pinsReport().issueCount == 2)
        #expect(vm.pinnedIssues.first?.note == "Toolbar spacing revised")
        vm.syncFromSharedStateIfAvailable(force: true)
        #expect(vm.pinnedIssues.count == 2)
        #expect(vm.pinnedIssues.contains { $0.platform == .ios && $0.note == "Bottom button clipped" })

        // 3. Clearing pins in Studio clears the shared store as well.
        vm.clearPinnedIssues()
        #expect(cliManager.pinsReport().issueCount == 0)
    }

    @Test("A corrupt session registry preserves the last snapshot and reports once until repaired")
    @MainActor
    func unreadableSessionSnapshot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("sessions.json")
        let manager = LiveSessionManager(executor: StubLiveWallExecutor(), sessionsFileURL: file,
                                         liveWallStateURL: root.appendingPathComponent("wall.json"))
        let session = LiveSession(sessionId: "active", platform: .web, device: nil, posture: nil,
            host: "local", status: "live", startedAt: "2026-01-01T00:00:00Z")
        try JSONEncoder().encode([session]).write(to: file)
        let model = LiveWallViewModel(sessionManager: manager,
            captureOutputDirectory: root.appendingPathComponent("captures"), userDefaults: defaults)
        model.syncFromSharedStateIfAvailable(force: true)
        let token = model.lastSessionsModToken
        #expect(model.activeSessions[.web] == session)
        try Data("{".utf8).write(to: file)
        for _ in 0..<2 { model.syncFromSharedStateIfAvailable(force: true) }
        #expect(model.lastSessionsModToken == token)
        #expect(model.activeSessions[.web] == session)
        #expect(model.lastSessionError?.contains("registry") == true)
        #expect(try Data(contentsOf: file) == Data("{".utf8))
        let report = try manager.wallErrorsReport()
        #expect(!report.ok)
        #expect(report.lastBannerError?.action == "session.read")
        #expect(report.errorHistory.count == 1)
        try Data("[]".utf8).write(to: file)
        model.syncFromSharedStateIfAvailable()
        #expect(model.activeSessions.isEmpty)
        #expect(model.lastSessionError == nil)
        #expect(try manager.wallErrorsReport().ok)
    }

    @Test("Only the current host and newest outstanding status probe can publish")
    @MainActor
    func overlappingLiveWallProbes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let manager = LiveSessionManager(executor: StubLiveWallExecutor(),
            sessionsFileURL: root.appendingPathComponent("sessions.json"),
            liveWallStateURL: root.appendingPathComponent("wall.json"))
        let model = LiveWallViewModel(sessionManager: manager, userDefaults: defaults)
        let old = model.beginProbe()
        let next = model.beginProbe()
        model.finishProbe(old, report: nil, error: "old")
        #expect(model.isRefreshingStatus)
        #expect(model.statusError == nil)
        model.remoteHost = "test.invalid"
        let report = LiveStatusReport(host: "local", activeSessions: [], capabilities: [])
        model.finishProbe(next, report: report, error: nil)
        #expect(!model.isRefreshingStatus)
        #expect(model.statusReport == nil)
        let current = model.beginProbe()
        model.finishProbe(current, report: nil, error: "current")
        #expect(model.statusError == "current")
        model.finishProbe(old, report: report, error: nil)
        #expect(model.statusError == "current")
    }

    @Test("An unreadable project snapshot cannot replace the current project's pins or consume its token")
    @MainActor
    func unreadableIncomingSnapshot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let (defaults, suite) = makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manager = LiveSessionManager(executor: StubLiveWallExecutor(),
            sessionsFileURL: root.appendingPathComponent("sessions.json"),
            liveWallStateURL: root.appendingPathComponent("wall.json"))
        let model = LiveWallViewModel(sessionManager: manager,
            captureOutputDirectory: root.appendingPathComponent("captures"), userDefaults: defaults)
        let original = try #require(model.addPinnedIssue(platform: .ios, normalizedX: 0.4, normalizedY: 0.5, note: "retain"))
        let token = model.lastWallStateModToken
        _ = try manager.liveWallStateStore.update {
            $0.repoPath = root.appendingPathComponent("missing").path
            $0.pinnedIssues = []
        }
        model.syncFromSharedStateIfAvailable(force: true)
        #expect(model.repoLoadError != nil)
        #expect(model.pinnedIssues == [original])
        #expect(model.lastWallStateModToken == token)
        let previous = try Data(contentsOf: manager.liveWallStateStore.fileURL)
        model.draftPinNote = "not yet saved"
        #expect(model.addPinnedIssue(platform: .ios, normalizedX: 0.1, normalizedY: 0.2) == nil)
        #expect(model.pinnedIssues == [original])
        #expect(model.draftPinNote == "not yet saved")
        #expect(model.lastSessionError?.contains("project changed") == true)
        model.persistStudioWallState()
        model.recordStudioError(platform: .ios, action: "late", message: "stale")
        model.clearStudioPlatformError(.ios)
        #expect(model.wallWriteFailed)
        #expect(try Data(contentsOf: manager.liveWallStateStore.fileURL) == previous)
    }

    @Test("LiveWallViewModel isolates captureOutputDirectory to temp state dir and reconciles stale host/screencapture errors")
    @MainActor
    func testIsolationAndStaleErrorReconciliation() throws {
        let suiteName = "faber.test.stale-reconcile.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-stale-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)

        let sessionsURL = tmpRoot.appendingPathComponent("sessions.json")
        let wallStateURL = tmpRoot.appendingPathComponent("live-wall-state.json")
        let manager = LiveSessionManager(
            executor: StubLiveWallExecutor(),
            sessionsFileURL: sessionsURL,
            liveWallStateURL: wallStateURL
        )

        // 1. Default captureOutputDirectory derives from temp liveWallStateURL, never ~/.faber.
        let vm = LiveWallViewModel(
            manifest: RouteManifest.sampleStarter(),
            sessionManager: manager,
            userDefaults: defaults
        )
        #expect(vm.captureOutputDirectory.path.hasPrefix(tmpRoot.standardizedFileURL.path))

        // 2. Seed stale Windows nonexistent.invalid error, stale macOS local screencapture error, and real HarmonyOS missing hdc error.
        vm.allowHostWindow = false
        vm.platformErrors[.windows] =
            "Command '/usr/bin/ssh -o BatchMode=yes -- nonexistent.invalid powershell.exe' failed with exit code 255: ssh: Could not resolve hostname nonexistent.invalid"
        vm.platformErrors[.macos] =
            "Command '/usr/sbin/screencapture -x -o -l 990 -t png /tmp/test.png' failed with exit code 1: could not create image from window"
        vm.platformErrors[.harmony] =
            "Missing required tool 'hdc' for 'harmony': Install Huawei DevEco Studio SDK."

        let report = LiveStatusReport(
            host: "local",
            activeSessions: [],
            capabilities: [
                LiveCapabilityStatus(
                    platform: .windows,
                    tier: 3,
                    available: true,
                    implemented: true,
                    host: "win-runner-lab",
                    tools: [],
                    devices: ["WIN11"],
                    notes: "Ready"
                ),
                LiveCapabilityStatus(
                    platform: .macos,
                    tier: 2,
                    available: false,
                    implemented: true,
                    host: "local",
                    tools: [],
                    devices: [],
                    notes: "Not Configured"
                ),
                LiveCapabilityStatus(
                    platform: .harmony,
                    tier: 3,
                    available: false,
                    implemented: true,
                    host: "local",
                    tools: [],
                    devices: [],
                    notes: "Missing hdc"
                ),
            ]
        )

        vm.reconcileStalePlatformErrors(against: report)

        #expect(vm.platformErrors[.windows] == nil)
        #expect(vm.platformErrors[.macos] == nil)
        #expect(vm.platformErrors[.harmony] == nil)
        #expect(LiveWallViewModel.isNotConfigured(capability: report.capabilities[2]))
    }

    @Test("LiveWallViewModel skips Not Configured platforms without recording red capture errors and clears stale -1743 errors")
    @MainActor
    func notConfiguredPlatformsSkippedCleanly() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-not-configured-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let manager = LiveSessionManager(
            executor: StubLiveWallExecutor(),
            sessionsFileURL: tmp.appendingPathComponent("sessions.json"),
            liveWallStateURL: tmp.appendingPathComponent("live-wall-state.json")
        )
        let vm = LiveWallViewModel(manifest: RouteManifest.sampleStarter(), sessionManager: manager)
        let report = LiveStatusReport(
            host: "local",
            activeSessions: [],
            capabilities: [
                LiveCapabilityStatus(
                    platform: .macos,
                    tier: 2,
                    available: true,
                    implemented: true,
                    host: "remote-mac",
                    tools: [],
                    devices: [],
                    notes: "Ready"
                ),
                LiveCapabilityStatus(
                    platform: .harmony,
                    tier: 3,
                    available: false,
                    implemented: true,
                    host: "local",
                    tools: [],
                    devices: [],
                    notes: "Configure a HarmonyOS runner in ~/.config/faber/runners.json"
                ),
            ]
        )
        vm.statusReport = report
        vm.platformErrors[.macos] = "Not authorized to send Apple events to System Events. (-1743)"
        vm.platformErrors[.harmony] = "Missing required tool 'hdc' for 'harmony'"

        vm.reconcileStalePlatformErrors(against: report)
        #expect(vm.platformErrors[.macos] == nil)
        #expect(vm.platformErrors[.harmony] == nil)
        #expect(vm.isPlatformNotConfigured(.harmony))
        #expect(!vm.isPlatformNotConfigured(.macos))

        // Attempting Start/Navigate/Capture on a Not Configured platform is a clean no-op with zero red errors.
        let started = await vm.startSession(for: .harmony)
        let navigated = await vm.navigate(platform: .harmony)
        let captured = await vm.captureSnapshot(for: .harmony)
        #expect(started == nil)
        #expect(navigated == nil)
        #expect(captured == nil)
        #expect(vm.platformErrors[.harmony] == nil)
        #expect(vm.lastSessionError == nil)
    }

    @Test("LiveWall removes WKWebView and 500ms JSON polling and renders FBM1 frames through MediaSocketFrameView")
    @MainActor
    func mediaSocketFrameViewReplacesWKWebViewAndPolling() throws {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 8,
                pixelsHigh: 8,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let header = try MediaFrameHeader(
            codec: .png,
            captureKind: .sampledPreview,
            flags: [.keyframe],
            sessionHash: MediaFrameHeader.sessionHash("s-harm-1"),
            generation: 2,
            seq: 7,
            ptsNs: 700,
            width: 8,
            height: 8,
            payloadLen: UInt32(png.count)
        )
        let frame = MediaFrame(header: header, payload: png)
        let decoded = try #require(DecodedMediaFrame.decode(from: frame, sessionId: "s-harm-1"))
        #expect(decoded.header.captureKind == .sampledPreview)
        #expect(decoded.header.generation == 2)
        #expect(decoded.header.seq == 7)

        // Ensure MediaSocketFrameView renders cleanly in all visual states (Live/Sampled, Applying, Asleep)
        let liveView = MediaSocketFrameView(
            platform: .web,
            frame: decoded,
            statusWord: .sampled,
            scaleMode: .fit,
            overlayMode: .off,
            isApplying: false,
            isAsleep: false,
            isHeld: false,
            isPinModeEnabled: false,
            observation: nil,
            hoveredNode: nil,
            pins: []
        )
        _ = liveView.body

        let asleepView = MediaSocketFrameView(
            platform: .macos,
            frame: decoded,
            statusWord: .asleep,
            scaleMode: .oneToOne,
            overlayMode: .hitTargets,
            isApplying: true,
            isAsleep: true,
            isHeld: true,
            isPinModeEnabled: true,
            observation: nil,
            hoveredNode: nil,
            pins: []
        )
        _ = asleepView.body

        // Confirm LiveWallSources have zero WKWebView or LiveWebSurfaceView symbols
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let liveWallDir = repoRoot.appendingPathComponent("Sources/FaberApp/LiveWall", isDirectory: true)
        let enumerator = try #require(FileManager.default.enumerator(at: liveWallDir, includingPropertiesForKeys: nil))
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            let codeOnly = text
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            #expect(!codeOnly.contains("WKWebView"))
            #expect(!codeOnly.contains("LiveWebSurfaceView"))
            #expect(!codeOnly.contains("runLiveSyncLoop"))
            // UNKNOWN and INCOMPATIBLE can both offer setup for an installed guest.
            #expect(!codeOnly.contains("Runtime Not Provisioned"))
        }
    }
}
