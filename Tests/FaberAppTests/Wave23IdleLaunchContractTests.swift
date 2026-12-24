@testable import FaberDaemonCore
import FaberPluginHostUI
@testable import FaberPluginUICraft
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing

@Suite("Wave 2 & 3 Idle Launch, Single-Owner Logging & Stale Key Tests (Gate #5)")
@MainActor
struct Wave23IdleLaunchContractTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "faber.test.w23.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    private final class SpyDaemonBridge: AppDaemonBridgeProtocol, @unchecked Sendable {
        var listSessionsCalls = 0
        var subscribeMediaCalls = 0
        var capabilitiesCalls = 0
        var healthCalls = 0
        var sessionsToReturn: [DaemonSessionSummary] = []

        var mediaFrames: AsyncStream<MediaFrame> {
            AsyncStream { $0.finish() }
        }
        func review(_ request: ReviewRequest) async throws -> ReviewReceipt { throw CancellationError() }
        func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt { throw CancellationError() }
        func consoleOverlay(_ method: ConsoleOperation, _ request: ConsoleOverlayRequest) async throws -> ConsoleOverlayState {
            throw CancellationError()
        }
        func parity(_ request: ParityRequest) async throws -> ParityReceipt { throw CancellationError() }
        func healthSnapshot() async throws -> FaberCompanionHealthSnapshot { throw CancellationError() }
        func health() async throws -> DaemonHealthStatus {
            healthCalls += 1
            return DaemonHealthStatus(pid: 123, version: FaberVersion.current)
        }
        func listSessions(targetId: String?, platform: FaberPlatform?) async throws -> [DaemonSessionSummary] {
            listSessionsCalls += 1
            return sessionsToReturn
        }
        func startSession(
            targetId: String, platform: FaberPlatform, manifestPath: String?, posture: FaberPosture?,
            viewport: [Int]?, baseURL: String?, bundleId: String?, device: String?
        ) async throws -> DaemonSessionSummary { throw CancellationError() }
        func connectRealMachineRFB(
            host: String, port: Int, manifestPath: String?, ephemeralPassword: String?
        ) async throws -> DaemonSessionSummary { throw CancellationError() }
        func stopSession(session: String) async throws -> Bool { true }
        func resumeSession(session: String) async throws -> Bool { true }
        func runtimeCapabilities() async throws -> [FaberPlatform: DaemonRuntimeCapability] {
            capabilitiesCalls += 1
            return [:]
        }
        func provisionTarget(platform: FaberPlatform, name: String?, dryRun: Bool) async throws -> TargetProvisionReceipt {
            throw CancellationError()
        }
        func setTargetState(
            session: String, routeId: String?, fixture: String?, theme: String?, contrast: String?,
            textScale: Double?, locale: String?, posture: FaberPosture?, viewport: [Int]?, scope: String?
        ) async throws -> [String: TargetSetSessionResult] { [:] }
        func inspect(request: InspectRequest) async throws -> InspectObservation { throw CancellationError() }
        func act(request: ActRequest) async throws -> ActReceipt { throw CancellationError() }
        func previewInput(_ request: PreviewInputRequest) async throws {}
        func runMatrix(manifestPath: String, targets: [String]?, scenarios: [String]?, routes: [String]?) async throws -> MatrixRunResult {
            throw CancellationError()
        }
        func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult { throw CancellationError() }
        func runAudit(targetPath: String?, session: String?, snapshot: String?, platform: FaberPlatform) async throws -> FaberProtocol.AuditReceipt {
            throw CancellationError()
        }
        func subscribeMedia(
            session: String, codecPref: String, maxFps: Int,
            disconnected: @escaping @MainActor @Sendable (String) -> Void
        ) async throws -> MediaSubscribeReceipt {
            subscribeMediaCalls += 1
            return MediaSubscribeReceipt(streamToken: "tok", generation: 1)
        }
        func addPin(
            projectId: String, session: String, targetId: String, platform: FaberPlatform,
            deviceClass: PinRecord.DeviceClass, screenId: String, scenario: PinRecord.Scenario,
            nx: Double, ny: Double, node: InspectNode?, snapshot: String?, epoch: UInt64?,
            measuredRuleIds: [String], note: String?
        ) async throws -> PinRecord { throw CancellationError() }
        func listPins(projectId: String?) async throws -> [PinRecord] { [] }
        func verifyPin(pinId: String) async throws -> PinRecord? { nil }
        func resolvePin(pinId: String) async throws -> PinRecord? { nil }
        func startMediaStreamListener() {}
        func stopMediaStreamListener() {}
    }

    @Test("Opening WorkbenchViewModel with manifest:nil fires 0 SSH probes, 0 AI HTTP probes, 0 media.subscribe, and <=1 connectAndSync")
    func idleLaunchTriggersNoProbesOrSubscriptions() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-idle-launch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let doctorCalls = Mutex(0)
        let envScanCalls = Mutex(0)
        let healthModel = HealthDoctorModel(
            doctorRunner: { _ in
                doctorCalls.withLock { $0 += 1 }
                throw CancellationError()
            },
            environmentRunner: {
                envScanCalls.withLock { $0 += 1 }
                return EnvironmentScanReport(
                    hostArch: "arm64",
                    diskFreeBytes: 0,
                    memoryCeilingBytes: 0,
                    virtualizationSupported: false,
                    artifacts: [],
                    readyPlatforms: [],
                    partialPlatforms: [],
                    missingPlatforms: [],
                    totalEstimatedDownloadBytes: 0,
                    scannedAt: ""
                )
            },
            isFixtureBacked: true
        )
        let spy = SpyDaemonBridge()
        spy.sessionsToReturn = [
            DaemonSessionSummary(
                session: "zombie-unverified",
                targetId: "webDesktop",
                platform: "web",
                status: "unverified",
                epoch: 1,
                manifestPath: "/some/other/project/faber.yaml"
            )
        ]

        let vm = WorkbenchViewModel(
            manifest: nil,
            daemonClient: spy,
            userDefaults: defaults,
            workbenchStateURL: tmp.appendingPathComponent("workbench-state.json"),
            healthModel: healthModel
        )
        await vm.connectAndSyncWithDaemon()
        await vm.checkLocalDaemonHealthIfIdle()

        #expect(vm.manifest == nil)
        #expect(doctorCalls.withLock { $0 } == 0)
        #expect(envScanCalls.withLock { $0 } == 0)
        #expect(spy.subscribeMediaCalls == 0)
        #expect(spy.listSessionsCalls == 1)
        #expect(spy.healthCalls == 1)
    }

    @Test("Unverified and mismatched-manifest sessions are never auto-subscribed")
    func unverifiedAndMismatchedSessionsNotSubscribed() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-no-autosub-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let manifestURL = tmp.appendingPathComponent("faber.yaml")
        let yaml = """
        version: 1
        project: { id: "alpha", name: "Alpha" }
        targets:
          webDesktop: { platform: web, posture: desktop, viewport: [1440, 900] }
        routes:
          home: { title: "Home", webDesktop: { open: "/" } }
        """
        try yaml.write(to: manifestURL, atomically: true, encoding: .utf8)

        let spy = SpyDaemonBridge()
        spy.sessionsToReturn = [
            DaemonSessionSummary(
                session: "s-unverified",
                targetId: "webDesktop",
                platform: "web",
                status: "unverified",
                epoch: 1,
                manifestPath: manifestURL.path
            ),
            DaemonSessionSummary(
                session: "s-mismatch",
                targetId: "webDesktop",
                platform: "web",
                status: "running",
                epoch: 1,
                manifestPath: "/other/repo/faber.yaml"
            ),
        ]

        let vm = WorkbenchViewModel(
            daemonClient: spy,
            userDefaults: defaults,
            workbenchStateURL: tmp.appendingPathComponent("workbench-state.json")
        )
        vm.loadProject(at: manifestURL)
        await vm.connectAndSyncWithDaemon()

        #expect(spy.subscribeMediaCalls == 0)
    }

    @Test("restoreLastOpenedProjectIfAvailable clears stale lastOpenedManifestKey when path is missing")
    func staleManifestKeyClearedOnMissingPath() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-stale-key-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let missingPath = tmp.appendingPathComponent("deleted-project/faber.yaml").path
        defaults.set(missingPath, forKey: WorkbenchViewModel.lastOpenedManifestKey)

        let vm = WorkbenchViewModel(
            userDefaults: defaults,
            workbenchStateURL: tmp.appendingPathComponent("workbench-state.json")
        )
        #expect(vm.manifest == nil)
        #expect(defaults.string(forKey: WorkbenchViewModel.lastOpenedManifestKey) == nil)
    }

    @Test("Single failing RPC over real DaemonServer + AppDaemonBridge + WorkbenchViewModel logs exactly 1 error record")
    func singleFailingRPCLogsOnceEndToEnd() async throws {
        // Use a short /tmp path so Unix sockaddr_un.sun_path stays well under 104 bytes on macOS.
        let root = URL(fileURLWithPath: "/tmp/fw23a-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let server = DaemonServer(
            controlURL: paths.controlURL,
            mediaURL: paths.mediaURL,
            mediaHub: router.media,
            handler: router.handle
        )
        try server.start()
        defer { server.stop() }

        let bridge = AppDaemonBridge(
            controlSocketURL: paths.controlURL,
            mediaSocketURL: paths.mediaURL
        )
        let vm = WorkbenchViewModel(
            manifest: .starter,
            daemonClient: bridge,
            userDefaults: defaults,
            workbenchStateURL: root.appendingPathComponent("workbench-state.json")
        )
        await vm.handlePostDispatchFailure(
            DaemonClientError.rpcError(code: -32003, message: "simulated"),
            targetId: "webDesktop",
            actionKind: "act"
        )
        // Invoke real failing RPC through AppDaemonBridge against real DaemonServer.
        await #expect(throws: DaemonClientError.self) {
            _ = try await bridge.stopSession(session: "nonexistent-session-for-log-test")
        }
        // Exactly 1 structured error record across faberd.jsonl + faber-app.jsonl!
        let daemonLogs = FaberErrorLog.read(source: .daemon, level: .error, directory: paths.logsURL)
        let appLogsFromBridge = FaberErrorLog.read(source: .app, level: .error, directory: paths.logsURL)
        let defaultAppLogs = FaberErrorLog.read(source: .app, level: .error)
        #expect(daemonLogs.count == 1)
        #expect(appLogsFromBridge.isEmpty)
        #expect(daemonLogs.first?.requestId?.isEmpty == false)
        #expect(!defaultAppLogs.contains { $0.rpcMethod == "act" && $0.message == "simulated" })
        #expect(!defaultAppLogs.contains { $0.sessionId == "nonexistent-session-for-log-test" })
    }
}
