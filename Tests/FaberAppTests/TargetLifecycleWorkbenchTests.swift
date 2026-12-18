#if !FABER_APP_STORE
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberApp

private final class MockTargetLifecycleBridge: AppDaemonBridgeProtocol, @unchecked Sendable {
    let mediaFrames: AsyncStream<MediaFrame>
    private let lock = NSLock()

    var sessions: [DaemonSessionSummary] = []
    var capabilities: [FaberPlatform: DaemonRuntimeCapability] = [:]
    var startErrorsByTarget: [String: Error] = [:]
    var provisionReceiptByPlatform: [FaberPlatform: TargetProvisionReceipt] = [:]
    var capabilitiesAfterProvision: [FaberPlatform: DaemonRuntimeCapability] = [:]

    private(set) var startedTargets: [String] = []
    private(set) var stoppedSessions: [String] = []
    private(set) var provisionedPlatforms: [FaberPlatform] = []
    private(set) var listSessionsCallCount = 0
    private(set) var capabilitiesCallCount = 0

    init() {
        self.mediaFrames = AsyncStream<MediaFrame> { _ in }
    }

    func health() async throws -> DaemonHealthStatus {
        DaemonHealthStatus(pid: 1234, version: "0.3.5")
    }

    func listSessions(targetId: String?, platform: FaberPlatform?) async throws -> [DaemonSessionSummary] {
        lock.withLock {
            listSessionsCallCount += 1
            return sessions
        }
    }

    func startSession(
        targetId: String,
        platform: FaberPlatform,
        manifestPath: String?,
        posture: FaberPosture?,
        viewport: [Int]?,
        baseURL: String?,
        bundleId: String?
    ) async throws -> DaemonSessionSummary {
        try lock.withLock {
            startedTargets.append(targetId)
            if let error = startErrorsByTarget[targetId] {
                throw error
            }
            let summary = DaemonSessionSummary(
                session: "sess-\(targetId)-\(startedTargets.count)",
                targetId: targetId,
                platform: platform.rawValue,
                posture: posture,
                status: "live",
                captureKind: .continuousVideo,
                epoch: 1,
                snapshot: nil,
                viewport: viewport
            )
            sessions.removeAll { $0.targetId == targetId }
            sessions.append(summary)
            return summary
        }
    }

    func stopSession(session: String) async throws -> Bool {
        lock.withLock {
            stoppedSessions.append(session)
            sessions.removeAll { $0.session == session }
            return true
        }
    }

    func resumeSession(session: String) async throws -> Bool {
        true
    }

    func runtimeCapabilities() async throws -> [FaberPlatform: DaemonRuntimeCapability] {
        lock.withLock {
            capabilitiesCallCount += 1
            return capabilities
        }
    }

    func provisionTarget(platform: FaberPlatform, dryRun: Bool) async throws -> TargetProvisionReceipt {
        lock.withLock {
            provisionedPlatforms.append(platform)
            if let updated = capabilitiesAfterProvision[platform] {
                capabilities[platform] = updated
            }
            if let receipt = provisionReceiptByPlatform[platform] {
                return receipt
            }
            return TargetProvisionReceipt(
                status: "ready",
                platform: platform.rawValue,
                name: platform.rawValue,
                channel: "stable",
                source: "pins",
                steps: [],
                remediation: nil,
                exitCode: 0,
                checkedAt: "2026-12-18T22:20:00Z"
            )
        }
    }

    func setTargetState(
        session: String,
        routeId: String?,
        fixture: String?,
        theme: String?,
        contrast: String?,
        textScale: Double?,
        locale: String?,
        posture: FaberPosture?,
        scope: String?
    ) async throws -> [String: TargetSetSessionResult] {
        [:]
    }

    func inspect(request: InspectRequest) async throws -> InspectObservation {
        throw DaemonClientError.invalidResponse("mock inspect skipped")
    }

    func act(request: ActRequest) async throws -> ActReceipt {
        throw DaemonClientError.invalidResponse("mock act skipped")
    }

    func runMatrix(manifestPath: String, targets: [String]?, scenarios: [String]?, routes: [String]?) async throws -> MatrixRunResult {
        MatrixRunResult(runId: "mock", cells: [])
    }

    func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult {
        DiffRunResult(passed: true, pixelDiffRatio: 0, ssim: 1, heatmapPath: nil, sheetPath: nil)
    }

    func runAudit(targetPath: String?, session: String?, snapshot: String?, platform: FaberPlatform) async throws -> FaberProtocol.AuditReceipt {
        throw DaemonClientError.invalidResponse("mock audit skipped")
    }

    func subscribeMedia(session: String, codecPref: String, maxFps: Int) async throws -> MediaSubscribeReceipt {
        MediaSubscribeReceipt(streamToken: "tok-\(session)", generation: 1)
    }

    func addPin(
        projectId: String,
        session: String,
        targetId: String,
        platform: FaberPlatform,
        deviceClass: PinRecord.DeviceClass,
        screenId: String,
        scenario: PinRecord.Scenario,
        nx: Double,
        ny: Double,
        node: InspectNode?,
        snapshot: String?,
        epoch: UInt64?,
        measuredRuleIds: [String],
        note: String?
    ) async throws -> PinRecord {
        throw DaemonClientError.invalidResponse("mock pin skipped")
    }

    func listPins(projectId: String?) async throws -> [PinRecord] {
        []
    }

    func verifyPin(pinId: String) async throws -> PinRecord? {
        nil
    }

    func resolvePin(pinId: String) async throws -> PinRecord? {
        nil
    }

    func startMediaStreamListener() {}
    func stopMediaStreamListener() {}
}

@Suite("Workbench Target Lifecycle (Start / Stop / Restart / Provision / Project-Open Sync)")
@MainActor
struct TargetLifecycleWorkbenchTests {
    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "faber.lifecycle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeTestManifest() throws -> FaberManifest {
        let yaml = """
        version: 1
        project:
          id: lifecycle-test
          name: Lifecycle Test
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
          macosMain:
            platform: macos
            app: "com.example.mac"
            posture: desktop
            viewport: [1280, 800]
          androidPhone:
            platform: android
            app: "com.example.android"
            posture: phone
            viewport: [412, 915]
        routes:
          home:
            title: "Home"
            webDesktop: { open: "/" }
            macosMain: { open: "app://home" }
            androidPhone: { open: "app://home" }
        """
        return try FaberManifest.parse(yaml: yaml)
    }

    @Test("connectAndSyncWithDaemon populates runtime capabilities and needsProvisioning")
    func syncPopulatesCapabilities() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.capabilities = [
            .web: DaemonRuntimeCapability(status: "VERIFIED", remediation: nil, quarantined: [], checkedAt: "2026-12-18T22:00:00Z"),
            .macos: DaemonRuntimeCapability(status: "UNKNOWN", remediation: "Run faber target provision macos.", quarantined: [], checkedAt: ""),
            .android: DaemonRuntimeCapability(status: "INCOMPATIBLE", remediation: "Install scrcpy.", quarantined: ["scrcpy"], checkedAt: "2026-12-18T22:00:00Z"),
        ]
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        await vm.connectAndSyncWithDaemon()

        #expect(bridge.capabilitiesCallCount == 1)
        #expect(vm.targetState(id: "webDesktop")?.runtimeStatus == "VERIFIED")
        #expect(vm.targetState(id: "webDesktop")?.needsProvisioning == false)
        #expect(vm.targetState(id: "macosMain")?.runtimeStatus == "UNKNOWN")
        #expect(vm.targetState(id: "macosMain")?.needsProvisioning == true)
        #expect(vm.targetState(id: "macosMain")?.runtimeRemediation == "Run faber target provision macos.")
        #expect(vm.targetState(id: "androidPhone")?.runtimeStatus == "INCOMPATIBLE")
        #expect(vm.targetState(id: "androidPhone")?.needsProvisioning == true)
    }

    @Test("startTarget, stopTarget, and restartTarget update session state cleanly")
    func startStopRestartLifecycle() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.capabilities = [
            .web: DaemonRuntimeCapability(status: "VERIFIED"),
        ]
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        await vm.connectAndSyncWithDaemon()

        await vm.startTarget("webDesktop")
        let started = try #require(vm.targetState(id: "webDesktop"))
        #expect(started.isRunning == true)
        #expect(started.isBusy == false)
        let firstSession = try #require(started.sessionId)
        #expect(bridge.startedTargets == ["webDesktop"])

        await vm.restartTarget("webDesktop")
        let restarted = try #require(vm.targetState(id: "webDesktop"))
        #expect(restarted.isRunning == true)
        #expect(restarted.sessionId != firstSession)
        #expect(bridge.stoppedSessions == [firstSession])
        #expect(bridge.startedTargets == ["webDesktop", "webDesktop"])

        let secondSession = try #require(restarted.sessionId)
        await vm.stopTarget("webDesktop")
        let stopped = try #require(vm.targetState(id: "webDesktop"))
        #expect(stopped.sessionId == nil)
        #expect(stopped.isRunning == false)
        #expect(stopped.isBusy == false)
        #expect(stopped.statusWord == .offline)
        #expect(bridge.stoppedSessions == [firstSession, secondSession])
    }

    @Test("startTarget surfaces structured remediation on -32005 RPC failure")
    func startTargetFailureSurfacesRemediation() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.startErrorsByTarget["macosMain"] = DaemonClientError.rpcError(
            code: -32005,
            message: "macos start requires clone, boot.",
            remediation: "Run faber doctor --platform macos --deep."
        )
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())

        await vm.startTarget("macosMain")
        let target = try #require(vm.targetState(id: "macosMain"))
        #expect(target.sessionId == nil)
        #expect(target.isBusy == false)
        #expect(target.statusWord == .offline)
        #expect(target.runtimeStatus == "INCOMPATIBLE")
        #expect(target.runtimeRemediation == "Run faber doctor --platform macos --deep.")
        #expect(target.lastError?.contains("macos start requires") == true)
    }

    @Test("provisionTarget refreshes capabilities and records ledger entry")
    func provisionTargetUpdatesCapabilitiesAndLedger() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.capabilities = [
            .macos: DaemonRuntimeCapability(status: "UNKNOWN", remediation: "Provision macOS VM."),
        ]
        bridge.capabilitiesAfterProvision = [
            .macos: DaemonRuntimeCapability(status: "VERIFIED", remediation: nil, quarantined: [], checkedAt: "2026-12-18T22:25:00Z"),
        ]
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        await vm.connectAndSyncWithDaemon()
        #expect(vm.targetState(id: "macosMain")?.needsProvisioning == true)

        await vm.provisionTarget("macosMain")
        let target = try #require(vm.targetState(id: "macosMain"))
        #expect(bridge.provisionedPlatforms == [.macos])
        #expect(target.isBusy == false)
        #expect(target.runtimeStatus == "VERIFIED")
        #expect(target.needsProvisioning == false)
        #expect(target.lastError == nil)
        #expect(vm.runLedger.first?.kind == "target.provision")
        #expect(vm.runLedger.first?.verdict == "READY")
    }

    @Test("startAllReadyTargets starts only offline VERIFIED targets sequentially")
    func startAllReadyTargets() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.capabilities = [
            .web: DaemonRuntimeCapability(status: "VERIFIED"),
            .macos: DaemonRuntimeCapability(status: "VERIFIED"),
            .android: DaemonRuntimeCapability(status: "UNKNOWN", remediation: "Provision Android"),
        ]
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        await vm.connectAndSyncWithDaemon()

        await vm.startAllReadyTargets()
        #expect(Set(bridge.startedTargets) == Set(["webDesktop", "macosMain"]))
        #expect(vm.targetState(id: "webDesktop")?.isRunning == true)
        #expect(vm.targetState(id: "macosMain")?.isRunning == true)
        #expect(vm.targetState(id: "androidPhone")?.isRunning == false)
    }

    @Test("project-open loadProject followed by connectAndSyncWithDaemon syncs new targets")
    func projectOpenSync() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-proj-open-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let yaml = """
        version: 1
        project:
          id: opened-proj
          name: Opened Project
        targets:
          webOpened:
            platform: web
            app: "http://127.0.0.1:3000"
            posture: desktop
            viewport: [1280, 800]
        routes:
          main:
            title: "Main"
            webOpened: { open: "/" }
        """
        let manifestURL = dir.appendingPathComponent("faber.yaml")
        try yaml.write(to: manifestURL, atomically: true, encoding: .utf8)

        let bridge = MockTargetLifecycleBridge()
        bridge.sessions = [
            DaemonSessionSummary(
                session: "sess-opened-1",
                targetId: "webOpened",
                platform: "web",
                posture: .desktop,
                status: "live",
                captureKind: .continuousVideo,
                epoch: 2
            ),
        ]
        bridge.capabilities = [
            .web: DaemonRuntimeCapability(status: "VERIFIED"),
        ]

        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        vm.loadProject(at: dir)
        await vm.connectAndSyncWithDaemon()

        let openedTarget = try #require(vm.targetState(id: "webOpened"))
        #expect(openedTarget.sessionId == "sess-opened-1")
        #expect(openedTarget.isRunning == true)
        #expect(openedTarget.runtimeStatus == "VERIFIED")
    }
}
#endif
