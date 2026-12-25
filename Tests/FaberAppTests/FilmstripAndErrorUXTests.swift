@testable import FaberApp
@testable import FaberDaemonCore
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
import FaberProtocol
import FaberRuntime
import Foundation
import Testing

private final class FilmstripTestDaemonBridge: AppDaemonBridgeProtocol, @unchecked Sendable {
    let mediaFrames: AsyncStream<MediaFrame>
    private let continuation: AsyncStream<MediaFrame>.Continuation
    private let lock = NSLock()

    var sessions: [DaemonSessionSummary] = []
    var capabilities: [FaberPlatform: DaemonRuntimeCapability] = [:]
    var subscriptions: [String] = []
    var stoppedSessions: [String] = []
    var onStopSession: (@MainActor @Sendable (String) -> Void)?

    init() {
        var cont: AsyncStream<MediaFrame>.Continuation!
        self.mediaFrames = AsyncStream<MediaFrame> { cont = $0 }
        self.continuation = cont
    }

    func health() async throws -> DaemonHealthStatus {
        DaemonHealthStatus(pid: 99, version: FaberVersion.current)
    }

    func listSessions(targetId: String?, platform: FaberPlatform?) async throws -> [DaemonSessionSummary] {
        lock.withLock { sessions }
    }

    func startSession(
        targetId: String,
        platform: FaberPlatform,
        manifestPath: String?,
        posture: FaberPosture?,
        viewport: [Int]?,
        baseURL: String?,
        bundleId: String?,
        device: String?
    ) async throws -> DaemonSessionSummary {
        DaemonSessionSummary(
            session: "sess-\(targetId)",
            targetId: targetId,
            platform: platform.rawValue,
            posture: posture,
            status: "running",
            captureKind: .sampledPreview,
            epoch: 1,
            device: device,
            manifestPath: manifestPath
        )
    }

    func stopSession(session: String) async throws -> Bool {
        await onStopSession?(session)
        lock.withLock {
            stoppedSessions.append(session)
            sessions.removeAll { $0.session == session }
        }
        return true
    }

    func resumeSession(session: String) async throws -> Bool { true }

    func runtimeCapabilities() async throws -> [FaberPlatform: DaemonRuntimeCapability] {
        lock.withLock { capabilities }
    }

    func provisionTarget(platform: FaberPlatform, name: String?, dryRun: Bool) async throws -> TargetProvisionReceipt {
        TargetProvisionReceipt(
            status: "VERIFIED",
            platform: platform.rawValue,
            name: name ?? platform.rawValue,
            channel: "stable",
            source: "test",
            steps: [],
            exitCode: 0,
            checkedAt: "2026-12-25T00:00:00Z"
        )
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
        viewport: [Int]?,
        scope: String?
    ) async throws -> [String: TargetSetSessionResult] {
        [session: TargetSetSessionResult(status: "sampled", frameSha256: nil, epoch: 1, unverifiedSettings: nil, error: nil)]
    }

    func inspect(request: InspectRequest) async throws -> InspectObservation {
        throw DaemonClientError.invalidResponse("unused in unit test")
    }

    func act(request: ActRequest) async throws -> ActReceipt {
        throw DaemonClientError.invalidResponse("unused in unit test")
    }

    func previewInput(_ request: PreviewInputRequest) async throws {}

    func runMatrix(manifestPath: String, targets: [String]?, scenarios: [String]?, routes: [String]?) async throws -> MatrixRunResult {
        MatrixRunResult(runId: "r", cells: [], artifactsDir: nil)
    }

    func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult {
        DiffRunResult(passed: true, pixelDiffRatio: 0, ssim: 1, heatmapPath: nil, sheetPath: nil)
    }

    func runAudit(targetPath: String?, session: String?, snapshot: String?, platform: FaberPlatform) async throws -> FaberProtocol.AuditReceipt {
        try FaberProtocol.AuditReceipt(platform: platform, findings: [])
    }

    func subscribeMedia(
        session: String,
        codecPref: String,
        maxFps: Int,
        disconnected: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> MediaSubscribeReceipt {
        lock.withLock { subscriptions.append(session) }
        return MediaSubscribeReceipt(streamToken: "tok-\(session)", generation: 1)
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
        throw DaemonClientError.invalidResponse("unused in unit test")
    }

    func listPins(projectId: String?) async throws -> [PinRecord] { [] }
    func verifyPin(pinId: String) async throws -> PinRecord? { nil }
    func resolvePin(pinId: String) async throws -> PinRecord? { nil }
    func startMediaStreamListener() {}
    func stopMediaStreamListener() {}
}

@Suite("Faber UI filmstrip, sidebar remote badges, errors, scoping, and app mismatch (Bugs A–G)")
@MainActor
struct FilmstripAndErrorUXTests {
    private static let onePixelPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-ui-fixes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeFrame(sessionId: String, generation: UInt64 = 1, seq: UInt64 = 1) throws -> MediaFrame {
        let header = try MediaFrameHeader(
            codec: .png,
            captureKind: .sampledPreview,
            flags: [.keyframe],
            sessionHash: MediaFrameHeader.sessionHash(sessionId),
            generation: generation,
            seq: seq,
            ptsNs: seq,
            width: 1,
            height: 1,
            payloadLen: UInt32(Self.onePixelPNG.count)
        )
        return MediaFrame(header: header, payload: Self.onePixelPNG)
    }

    private func makeObservation(
        session: String = "s-win",
        platform: FaberPlatform = .windows,
        nodes: [InspectNode]
    ) throws -> InspectObservation {
        let frame = try InspectFrame(
            clean: InspectImage(image: "/tmp/clean.png", px: [1280, 720]),
            som: nil,
            unit: .dip,
            toPx: [1, 0, 0, 1, 0, 0],
            captureKind: .sampledPreview
        )
        return try InspectObservation(
            session: session,
            epoch: 1,
            snapshot: "snap-1",
            revision: 1,
            platform: platform,
            frame: frame,
            nodes: nodes,
            consistency: .bracketed,
            settle: .stable,
            skewBoundMs: 10
        )
    }

    private func makeViewModel(
        yaml: String,
        bridge: FilmstripTestDaemonBridge,
        machinesDocument: MachinesConfigDocument = .defaultDocument(),
        folderName: String = "claviger/main"
    ) throws -> (vm: WorkbenchViewModel, manifestURL: URL, cleanup: () -> Void) {
        let root = try makeTempDir()
        let projectDir = root.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let manifestURL = projectDir.appendingPathComponent("faber.yaml")
        try yaml.write(to: manifestURL, atomically: true, encoding: .utf8)

        let suiteName = "faber.filmstrip.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let healthModel = HealthDoctorModel(daemonPaths: DaemonPaths(rootURL: root), isFixtureBacked: true)
        healthModel.machinesDocument = machinesDocument

        let vm = WorkbenchViewModel(
            daemonClient: bridge,
            userDefaults: defaults,
            workbenchStateURL: root.appendingPathComponent("workbench-state.json"),
            allowTempManifests: true,
            healthModel: healthModel
        )
        vm.loadProject(at: manifestURL)
        return (vm, manifestURL, {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        })
    }

    private func multiPlatformYAML() -> String {
        """
        version: 1
        project: { id: "claviger", name: "Claviger" }
        targets:
          macos: { platform: macos, app: "pro.claviger.macos", posture: desktop, viewport: [1280, 800] }
          windows: { platform: windows, app: "dist/Claviger.exe", posture: desktop, viewport: [1280, 800] }
          linux: { platform: linux, desktop: gnome, posture: desktop, viewport: [1280, 800] }
          web: { platform: web, app: "http://127.0.0.1:4173", posture: desktop, viewport: [1280, 800] }
          ios: { platform: ios, app: "pro.claviger.ios", posture: phone, viewport: [390, 844] }
        routes:
          home: { title: "Home", macos: { open: "/" }, windows: { open: "/" }, linux: { open: "/" }, web: { open: "/" }, ios: { open: "/" } }
        """
    }

    private func lanSSHMachines(linuxBareMetal: Bool = true) -> MachinesConfigDocument {
        var doc = MachinesConfigDocument.defaultDocument()
        let linuxEntry = MachineEntry(
            id: "linux-box",
            name: "Linux Box",
            kind: .lanSSH,
            platforms: [.linux],
            host: "linux-box",
            linuxRemoteKind: linuxBareMetal ? .bareMetalSSH : .remoteLima
        )
        doc.machines.append(linuxEntry)
        for plat in [FaberPlatform.macos, .windows, .linux] {
            var cfg = doc.platformConfig(for: plat)
            cfg.activeMode = .lanSSH
            if plat == .linux {
                cfg.selectedMachineId = linuxEntry.id
            }
            doc.platforms[plat.rawValue] = cfg
        }
        return doc
    }

    // MARK: - Bug A: Filmstrip Status & Thumbnail Binding

    @Test("Bug A: refreshSessionsFromDaemon subscribes non-focused running sessions and keeps filmstrip Live with thumbnail")
    func filmstripShowsLiveAndRetainsThumbnail() async throws {
        let bridge = FilmstripTestDaemonBridge()
        let (vm, manifestURL, cleanup) = try makeViewModel(yaml: multiPlatformYAML(), bridge: bridge)
        defer { cleanup() }

        vm.focusTarget("macos")
        bridge.sessions = [
            DaemonSessionSummary(session: "s-mac", targetId: "macos", platform: "macos", status: "running", captureKind: .continuousVideo, epoch: 1, manifestPath: manifestURL.path),
            DaemonSessionSummary(session: "s-win", targetId: "windows", platform: "windows", status: "running", captureKind: .sampledPreview, epoch: 1, manifestPath: manifestURL.path),
            DaemonSessionSummary(session: "s-ios", targetId: "ios", platform: "ios", status: "running", captureKind: .continuousVideo, epoch: 1, manifestPath: manifestURL.path),
        ]

        // Simulate stale pre-existing error state on windows with .offline status word.
        if let idx = vm.targets.firstIndex(where: { $0.id == "windows" }) {
            vm.targets[idx].statusWord = .offline
            vm.targets[idx].lastError = "Desktop guest command failed [capture] (exit 1): transient"
        }

        _ = await vm.refreshSessionsFromDaemon(preservingErrors: true)
        #expect(Set(bridge.subscriptions) == Set(["s-mac", "s-win", "s-ios"]))

        // Non-focused iOS peer receives its frame and shows Live (never Offline).
        vm.ingestMediaFrame(try makeFrame(sessionId: "s-ios", generation: 1, seq: 1))
        let iosPeer = try #require(vm.focusPeerTargets.first { $0.id == "ios" })
        #expect(iosPeer.lastGoodFrame != nil)
        #expect(vm.effectiveStatusWord(for: iosPeer) == .sampled)
        #expect(vm.quietTileHeader(for: "ios").contains("Sampled"))
        #expect(!vm.quietTileHeader(for: "ios").contains("Offline"))

        // Second refresh does not re-subscribe already-subscribed sessions.
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: true)
        #expect(bridge.subscriptions.count == 3)

        // Windows peer with running session & stale error shows Issues (not Offline).
        let winPeer = try #require(vm.focusPeerTargets.first { $0.id == "windows" })
        #expect(vm.effectiveStatusWord(for: winPeer) == .issues)
        #expect(!vm.quietTileHeader(for: "windows").contains("Offline"))
    }

    // MARK: - Bug B: Sidebar Remote Badge & Consistent Status Dot

    @Test("Bug B: lan_ssh platforms always show Remote pill alongside a live status dot")
    func remoteBadgeAndStatusDotConsistentAcrossLanSSHPlatforms() throws {
        let bridge = FilmstripTestDaemonBridge()
        let (vm, _, cleanup) = try makeViewModel(
            yaml: multiPlatformYAML(),
            bridge: bridge,
            machinesDocument: lanSSHMachines()
        )
        defer { cleanup() }

        for id in ["macos", "windows", "linux"] {
            let target = try #require(vm.targetState(id: id))
            #expect(vm.isRemoteTarget(target) == true)
            #expect(TargetReadinessBadge.showsRemotePill(kind: .ready, isRemote: vm.isRemoteTarget(target)) == true)
            #expect(TargetReadinessBadge.showsRemotePill(kind: .live, isRemote: vm.isRemoteTarget(target)) == true)
        }
        for id in ["web", "ios"] {
            let target = try #require(vm.targetState(id: id))
            #expect(vm.isRemoteTarget(target) == false)
            #expect(TargetReadinessBadge.showsRemotePill(kind: .ready, isRemote: vm.isRemoteTarget(target)) == false)
        }

        // Solid green ONLY when live; hollow green when stopped ready; red when issues; muted gray when stopped remoteReady.
        let liveDot = TargetReadinessBadge.dotPresentation(kind: .live, statusWord: .live)
        #expect(liveDot.filled == true && liveDot.color == .green)

        let stoppedReadyDot = TargetReadinessBadge.dotPresentation(kind: .ready, statusWord: .offline)
        #expect(stoppedReadyDot.filled == false && stoppedReadyDot.color == .green)

        let remoteStoppedDot = TargetReadinessBadge.dotPresentation(kind: .remoteReady, statusWord: .offline)
        #expect(remoteStoppedDot.filled == true && remoteStoppedDot.label == "Offline")

        let issueDot = TargetReadinessBadge.dotPresentation(kind: .remoteReady, statusWord: .issues)
        #expect(issueDot.filled == true && issueDot.color == .red)
    }

    // MARK: - Bug C: Windows Guest Error Subcommand/Stderr & Auto-Clear

    @Test("Bug C: Error catalog surfaces subcommand and stderr; fresh valid frame auto-clears stale error")
    func windowsGuestErrorSummaryAndAutoClear() async throws {
        let withStderr = FaberErrorCatalog.describe(
            "Desktop guest command failed [capture] (exit 1): Access denied",
            platform: .windows
        )
        #expect(withStderr.title == "Windows guest helper failed")
        #expect(withStderr.summary.contains("capture"))
        #expect(withStderr.summary.contains("exit 1"))
        #expect(withStderr.summary.contains("Access denied"))

        let noStderr = FaberErrorCatalog.describe(
            "Desktop guest command failed [ax-tree] (exit 1). Check its agent and permissions.",
            platform: .windows
        )
        #expect(noStderr.summary.contains("ax-tree"))
        #expect(noStderr.summary.contains("exit 1"))

        let wrapped = FaberErrorCatalog.describe(
            "Media frame capture failed: Desktop guest command failed (exit 1): Timed out reading screen",
            platform: .windows
        )
        #expect(wrapped.summary.contains("capture"))
        #expect(wrapped.summary.contains("Timed out reading screen"))

        let rpcWrapped = FaberErrorCatalog.describe(
            "faberd RPC error (-32003): Desktop guest command failed [capture] (exit 1): Access denied",
            platform: .windows
        )
        #expect(rpcWrapped.summary == "capture failed (exit 1): Access denied")

        let bridge = FilmstripTestDaemonBridge()
        let (vm, manifestURL, cleanup) = try makeViewModel(yaml: multiPlatformYAML(), bridge: bridge)
        defer { cleanup() }

        bridge.sessions = [
            DaemonSessionSummary(session: "s-win", targetId: "windows", platform: "windows", status: "running", captureKind: .sampledPreview, epoch: 1, manifestPath: manifestURL.path),
        ]
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: false)
        if let idx = vm.targets.firstIndex(where: { $0.id == "windows" }) {
            vm.targets[idx].lastError = "Desktop guest command failed [capture] (exit 1): Access denied"
            vm.targets[idx].statusWord = .issues
        }
        vm.ingestMediaFrame(try makeFrame(sessionId: "s-win", generation: 1, seq: 2))
        let win = try #require(vm.targetState(id: "windows"))
        #expect(win.lastError == nil)
        #expect(win.statusWord == .sampled)

        // Unrelated non-capture guest error ([input]) survives a fresh frame.
        if let idx = vm.targets.firstIndex(where: { $0.id == "windows" }) {
            vm.targets[idx].lastError = "Desktop guest command failed [input] (exit 1): Focus lost"
            vm.targets[idx].statusWord = .issues
        }
        vm.ingestMediaFrame(try makeFrame(sessionId: "s-win", generation: 1, seq: 3))
        #expect(vm.targetState(id: "windows")?.lastError?.contains("[input]") == true)
        #expect(vm.targetState(id: "windows")?.statusWord == .issues)
    }

    // MARK: - Bug D: Linux bare_metal_ssh Labeling

    @Test("Bug D: bare_metal_ssh Linux target uses Typical scenario label and binds ssh device")
    func linuxBareMetalLabelAndBinding() async throws {
        let bridge = FilmstripTestDaemonBridge()
        let (vm, manifestURL, cleanup) = try makeViewModel(
            yaml: multiPlatformYAML(),
            bridge: bridge,
            machinesDocument: lanSSHMachines(linuxBareMetal: true)
        )
        defer { cleanup() }

        let linuxBefore = try #require(vm.targetState(id: "linux"))
        #expect(vm.isBareMetalLinuxTarget(linuxBefore) == true)
        #expect(vm.targetDisplayTitle(for: linuxBefore) == "Linux")
        #expect(vm.quietTileHeader(for: "linux") == "Linux · Typical · Offline")
        #expect(!vm.quietTileHeader(for: "linux").contains("Desktop preview"))

        bridge.sessions = [
            DaemonSessionSummary(
                session: "linux-ssh-abc12345",
                targetId: "linux",
                platform: "linux",
                status: "running",
                captureKind: .sampledPreview,
                epoch: 1,
                device: "linux-box",
                manifestPath: manifestURL.path,
                transport: "ssh",
                host: "linux-box"
            ),
        ]
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: false)
        #expect(vm.targetState(id: "linux")?.sessionId == "linux-ssh-abc12345")
        #expect(vm.quietTileHeader(for: "linux") == "Linux · Typical · Sampled")

        // Local managed Lima desktop keeps its Desktop preview label.
        let (localVM, _, localCleanup) = try makeViewModel(yaml: multiPlatformYAML(), bridge: FilmstripTestDaemonBridge())
        defer { localCleanup() }
        #expect(localVM.quietTileHeader(for: "linux").contains("Desktop preview"))
    }

    // MARK: - Bug E: Clean Media Socket Teardown

    @Test("Bug E: Unknown session / Session stopped -32602 errors are classified as clean teardown, and stopTarget clears mediaTicket first")
    func cleanMediaSocketTeardown() async throws {
        #expect(MediaStreamHub.isCleanSessionEndedError(
            DaemonClientError.rpcError(code: -32602, message: "Unknown session")
        ) == true)
        #expect(MediaStreamHub.isCleanSessionEndedError(
            JSONRPCError(code: -32602, message: "Unknown session")
        ) == true)
        #expect(MediaStreamHub.isCleanSessionEndedError(
            AgentFailure(code: .staleRef, message: "Session stopped.")
        ) == true)
        #expect(MediaStreamHub.isCleanSessionEndedError(
            DaemonClientError.rpcError(code: -32602, message: "Invalid params")
        ) == false)
        #expect(MediaStreamHub.isCleanSessionEndedError(
            DaemonClientError.rpcError(code: -32003, message: "Guest offline")
        ) == false)
        #expect(MediaStreamHub.isCleanSessionEndedError(POSIXError(.ECONNRESET)) == false)

        let bridge = FilmstripTestDaemonBridge()
        let (vm, manifestURL, cleanup) = try makeViewModel(yaml: multiPlatformYAML(), bridge: bridge)
        defer { cleanup() }

        bridge.sessions = [
            DaemonSessionSummary(session: "s-web", targetId: "web", platform: "web", status: "running", epoch: 1, manifestPath: manifestURL.path),
        ]
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: false)
        #expect(vm.targetState(id: "web")?.mediaTicket != nil)

        var ticketDuringStop: UUID?
        bridge.onStopSession = { _ in
            ticketDuringStop = vm.targetState(id: "web")?.mediaTicket
        }
        await vm.stopTarget("web")
        #expect(ticketDuringStop == nil)
        #expect(bridge.stoppedSessions == ["s-web"])
        #expect(vm.targetState(id: "web")?.sessionId == nil)
    }

    // MARK: - Bug F: Strict Project/Manifest Scoping

    @Test("Bug F: Foreign-project and unscoped daemon sessions never bind to Claviger workspace")
    func strictManifestSessionScoping() async throws {
        let bridge = FilmstripTestDaemonBridge()
        let (vm, manifestURL, cleanup) = try makeViewModel(yaml: multiPlatformYAML(), bridge: bridge)
        defer { cleanup() }

        let otherManifest = manifestURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("mochie/clients/faber.yaml").path

        bridge.sessions = [
            DaemonSessionSummary(session: "mochie-mac", targetId: "macos", platform: "macos", status: "running", epoch: 2, manifestPath: otherManifest),
            DaemonSessionSummary(session: "mochie-win", targetId: "windows", platform: "windows", status: "running", epoch: 3, manifestPath: otherManifest),
            DaemonSessionSummary(session: "unscoped-web", targetId: "web", platform: "web", status: "running", epoch: 1, manifestPath: nil),
        ]

        _ = await vm.refreshSessionsFromDaemon(preservingErrors: false)
        #expect(vm.targets.allSatisfy { $0.sessionId == nil })
        #expect(bridge.subscriptions.isEmpty)
        #expect(vm.foreignProjectSessions.count == 3)
        let banner = try #require(vm.foreignProjectSessionsBannerText())
        #expect(banner.contains("3 live sessions"))
        #expect(banner.contains("clients/faber.yaml"))

        // Stop All foreign sessions only stops foreign IDs.
        await vm.stopAllForeignSessions()
        #expect(Set(bridge.stoppedSessions) == Set(["mochie-mac", "mochie-win", "unscoped-web"]))
        #expect(vm.foreignProjectSessions.isEmpty)
    }

    // MARK: - Bug G: Declared App vs Captured Foreground App Mismatch

    @Test("Bug G: Wrong foreground app sets Issues banner and survives fresh media frames until matching app appears")
    func wrongAppMismatchGuard() async throws {
        let wrongObs = try makeObservation(nodes: [
            InspectNode(
                ref: "@e1",
                role: "window",
                name: "Mochie",
                bounds: AgentRect(x: 0, y: 0, width: 1280, height: 720),
                interactive: false,
                enabled: true
            ),
        ])
        let mismatch = WorkbenchViewModel.detectDeclaredAppMismatch(
            declaredApp: "dist/Claviger.exe",
            observation: wrongObs,
            hostLabel: "win-runner"
        )
        #expect(mismatch == "Expected Claviger (dist/Claviger.exe), but captured desktop shows Mochie — launch Claviger on win-runner")
        let presented = FaberErrorCatalog.describe(try #require(mismatch), platform: .windows)
        #expect(presented.title == "Unexpected app in capture")

        let bridge = FilmstripTestDaemonBridge()
        let (vm, manifestURL, cleanup) = try makeViewModel(yaml: multiPlatformYAML(), bridge: bridge)
        defer { cleanup() }

        bridge.sessions = [
            DaemonSessionSummary(session: "s-win", targetId: "windows", platform: "windows", status: "running", captureKind: .sampledPreview, epoch: 1, manifestPath: manifestURL.path, host: "win-runner"),
        ]
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: false)
        vm.updateObservation(wrongObs, for: "windows")
        #expect(vm.targetState(id: "windows")?.statusWord == .issues)
        #expect(vm.targetState(id: "windows")?.appMismatchMessage != nil)

        // Fresh frame does NOT erase the active app mismatch warning.
        vm.ingestMediaFrame(try makeFrame(sessionId: "s-win", generation: 1, seq: 3))
        #expect(vm.targetState(id: "windows")?.appMismatchMessage != nil)
        #expect(vm.targetState(id: "windows")?.statusWord == .issues)

        // Once the real Claviger window appears, mismatch clears cleanly.
        let rightObs = try makeObservation(nodes: [
            InspectNode(
                ref: "@e1",
                role: "window",
                name: "Claviger — Vault",
                bounds: AgentRect(x: 0, y: 0, width: 1280, height: 720),
                interactive: false,
                enabled: true
            ),
        ])
        vm.updateObservation(rightObs, for: "windows")
        #expect(vm.targetState(id: "windows")?.appMismatchMessage == nil)
        #expect(vm.targetState(id: "windows")?.lastError == nil)
        #expect(vm.targetState(id: "windows")?.statusWord == .sampled)

        // Session replacement clears stale appMismatchMessage even when lastError != mediaError.
        vm.updateObservation(wrongObs, for: "windows")
        #expect(vm.targetState(id: "windows")?.appMismatchMessage != nil)
        if let idx = vm.targets.firstIndex(where: { $0.id == "windows" }) {
            vm.targets[idx].bindSession("s-win-2")
        }
        #expect(vm.targetState(id: "windows")?.appMismatchMessage == nil)
        #expect(vm.targetState(id: "windows")?.lastError == nil)
    }

    // MARK: - Follow-Up Wave 1: Daemon-Side Bug G Fields & #3213 P1 Polish

    @Test("Wave 1: DaemonSessionSummary and InspectObservation wire fields are backward-compatible and drive Bug G when autoInspection is false")
    func daemonBugGWireFieldsAndNoAutoInspect() async throws {
        // Backward-compatible decode without the 4 new optional fields.
        let legacySummaryJSON = Data(#"{"session":"s1","targetId":"windows","platform":"windows","epoch":1}"#.utf8)
        let legacySummary = try JSONDecoder().decode(DaemonSessionSummary.self, from: legacySummaryJSON)
        #expect(legacySummary.expectedApp == nil)
        #expect(legacySummary.foregroundApp == nil)
        #expect(legacySummary.foregroundWindowTitle == nil)
        #expect(legacySummary.launchError == nil)

        // Round-trip with all 4 fields populated on InspectObservation (strictFields decoder).
        let enrichedObs = try InspectObservation(
            session: "s-win",
            epoch: 1,
            snapshot: "p1",
            revision: 1,
            platform: .windows,
            frame: InspectFrame(clean: .init(image: "/tmp/a.png", px: [100, 100]), unit: .dip, toPx: [1, 0, 0, 1, 0, 0], captureKind: .sampledPreview),
            nodes: [],
            consistency: .bracketed,
            settle: .stable,
            skewBoundMs: 5,
            expectedApp: "dist/Claviger.exe",
            foregroundApp: "Mochie",
            foregroundWindowTitle: "Mochie Studio",
            launchError: "Executable not found"
        )
        let obsData = try JSONEncoder().encode(enrichedObs)
        let decodedObs = try JSONDecoder().decode(InspectObservation.self, from: obsData)
        #expect(decodedObs.expectedApp == "dist/Claviger.exe")
        #expect(decodedObs.foregroundApp == "Mochie")
        #expect(decodedObs.foregroundWindowTitle == "Mochie Studio")
        #expect(decodedObs.launchError == "Executable not found")

        // Direct daemon foreground fields catch wrong app even with autoInspection == false and NO InspectObservation.
        let bridge = FilmstripTestDaemonBridge()
        let (vm, manifestURL, cleanup) = try makeViewModel(yaml: multiPlatformYAML(), bridge: bridge)
        defer { cleanup() }

        bridge.sessions = [
            DaemonSessionSummary(
                session: "s-win",
                targetId: "windows",
                platform: "windows",
                status: "running",
                captureKind: .sampledPreview,
                epoch: 1,
                manifestPath: manifestURL.path,
                autoInspection: false,
                host: "win-runner",
                expectedApp: "dist/Claviger.exe",
                foregroundApp: "Mochie",
                foregroundWindowTitle: "Mochie — Main"
            ),
        ]
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: false)
        #expect(vm.targetState(id: "windows")?.autoInspection == false)
        #expect(vm.targetState(id: "windows")?.statusWord == .issues)
        #expect(vm.targetState(id: "windows")?.appMismatchMessage == "Expected Claviger (dist/Claviger.exe), but captured desktop shows Mochie — launch Claviger on win-runner")

        // Already-bound session (action == .keep) updates foreground mismatch live and clears when matching app returns.
        bridge.sessions = [
            DaemonSessionSummary(
                session: "s-win",
                targetId: "windows",
                platform: "windows",
                status: "running",
                captureKind: .sampledPreview,
                epoch: 1,
                manifestPath: manifestURL.path,
                autoInspection: false,
                host: "win-runner",
                expectedApp: "dist/Claviger.exe",
                foregroundApp: "Claviger",
                foregroundWindowTitle: "Claviger — Vault"
            ),
        ]
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: true)
        #expect(vm.targetState(id: "windows")?.appMismatchMessage == nil)
        #expect(vm.targetState(id: "windows")?.lastError == nil)
        #expect(vm.targetState(id: "windows")?.statusWord == .sampled)

        // Daemon launchError sets Issues and survives fresh media frames until cleared.
        bridge.sessions = [
            DaemonSessionSummary(
                session: "s-win",
                targetId: "windows",
                platform: "windows",
                status: "running",
                captureKind: .sampledPreview,
                epoch: 1,
                manifestPath: manifestURL.path,
                autoInspection: false,
                host: "win-runner",
                expectedApp: "dist/Claviger.exe",
                foregroundApp: "Claviger",
                launchError: "App crashed on launch (exit 0xc000027b)"
            ),
        ]
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: true)
        #expect(vm.targetState(id: "windows")?.statusWord == .issues)
        #expect(vm.targetState(id: "windows")?.lastError == "App crashed on launch (exit 0xc000027b)")
        vm.ingestMediaFrame(try makeFrame(sessionId: "s-win", generation: 1, seq: 9))
        #expect(vm.targetState(id: "windows")?.lastError == "App crashed on launch (exit 0xc000027b)")
    }

    @Test("Wave 1 (#3213 P1): Skip suspended auto-subscribe, continue stopAllForeignSessions, clear lastError on rebind, and check media error before desktop command failed")
    func wave1PolishFixes() async throws {
        // 1. Suspended sessions are skipped during auto-subscribe.
        let bridge = FilmstripTestDaemonBridge()
        let (vm, manifestURL, cleanup) = try makeViewModel(yaml: multiPlatformYAML(), bridge: bridge)
        defer { cleanup() }

        bridge.sessions = [
            DaemonSessionSummary(session: "s-mac", targetId: "macos", platform: "macos", status: "suspended", epoch: 1, manifestPath: manifestURL.path),
            DaemonSessionSummary(session: "s-web", targetId: "web", platform: "web", status: "running", epoch: 1, manifestPath: manifestURL.path),
        ]
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: false)
        #expect(bridge.subscriptions == ["s-web"])

        // 2. Rebinding a fresh session clears stale lastError alongside appMismatchMessage / launchError
        //    without erasing unrelated errors preserved across initial attach.
        let idx = try #require(vm.targets.firstIndex(where: { $0.id == "web" }))
        vm.targets[idx].appMismatchMessage = "Expected Claviger (Claviger.app), but captured desktop shows Mochie — launch Claviger on local"
        vm.targets[idx].lastError = vm.targets[idx].appMismatchMessage
        vm.targets[idx].bindSession("s-web-2")
        #expect(vm.targets[idx].appMismatchMessage == nil)
        #expect(vm.targets[idx].lastError == nil)
        vm.targets[idx].launchError = "Launch failed (exit 1)"
        vm.targets[idx].lastError = vm.targets[idx].launchError
        vm.targets[idx].bindSession("s-web-3")
        #expect(vm.targets[idx].launchError == nil)
        #expect(vm.targets[idx].lastError == nil)

        // 3. stopAllForeignSessions continues past a session that vanished during refresh.
        let otherManifest = manifestURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("other/faber.yaml").path
        bridge.sessions = [
            DaemonSessionSummary(session: "f1", targetId: "macos", platform: "macos", status: "running", epoch: 1, manifestPath: otherManifest),
            DaemonSessionSummary(session: "f2", targetId: "windows", platform: "windows", status: "running", epoch: 1, manifestPath: otherManifest),
            DaemonSessionSummary(session: "f3", targetId: "ios", platform: "ios", status: "running", epoch: 1, manifestPath: otherManifest),
        ]
        bridge.onStopSession = { stoppedId in
            if stoppedId == "f1" {
                bridge.sessions.removeAll { $0.session == "f2" }
            }
        }
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: true)
        #expect(vm.foreignProjectSessions.map(\.session) == ["f1", "f2", "f3"])
        await vm.stopAllForeignSessions()
        #expect(bridge.stoppedSessions == ["f1", "f3"])
        #expect(vm.foreignProjectSessions.isEmpty)

        // 4. Media error substring takes precedence over "desktop guest command failed".
        #expect(WorkbenchViewModel.shouldAutoClearOnFreshFrame(
            error: "Media frame capture failed: desktop guest command failed (exit 1)",
            mediaError: nil,
            linuxRefreshError: nil,
            appMismatchMessage: nil
        ) == true)
        #expect(WorkbenchViewModel.shouldAutoClearOnFreshFrame(
            error: "Desktop guest command failed (exit 1)",
            mediaError: nil,
            linuxRefreshError: nil,
            appMismatchMessage: nil
        ) == false)
    }
}
