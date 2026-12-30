@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

private final class MockTargetLifecycleBridge: AppDaemonBridgeProtocol, @unchecked Sendable {
    let mediaFrames: AsyncStream<MediaFrame>
    private let mediaContinuation: AsyncStream<MediaFrame>.Continuation
    private let lock = NSLock()

    var sessions: [DaemonSessionSummary] = []
    var autoInspection: Bool?
    var failCapabilities = false
    var capabilities: [FaberPlatform: DaemonRuntimeCapability] = [:]
    var rejectStop = false
    var changeStatus = "sampled"
    var rejectPinList = false
    var pinReply: PinRecord?
    private var resolutionRequests: [String] = []
    var pinResolutions: [String] { lock.withLock { resolutionRequests } }
    var startTargetOverride: String?
    var beforeStartReply: (@MainActor @Sendable () -> Void)?
    var beforeConnectRFBReply: (@MainActor @Sendable () -> Void)?
    var startErrorsByTarget: [String: Error] = [:]
    var provisionReceiptByPlatform: [FaberPlatform: TargetProvisionReceipt] = [:]
    var capabilitiesAfterProvision: [FaberPlatform: DaemonRuntimeCapability] = [:]

    private(set) var startedTargets: [String] = []
    private(set) var requestedDevices: [String] = []
    private(set) var requestedBundleIDs: [String] = []
    private(set) var requestedGuests: [String] = []
    private(set) var subscriptions: [String] = []
    private(set) var inspectedEpochs: [UInt64] = []
    var beforeInspectionReply: (@MainActor @Sendable () async -> Void)?
    var suppliesLinuxInspection = false
    var mediaError: DaemonClientError?
    var disconnect: (@MainActor @Sendable (String) -> Void)?
    private(set) var changes: [(session: String, route: String?, theme: String?, viewport: [Int]?)] = []
    private(set) var stoppedSessions: [String] = []
    private(set) var provisionedPlatforms: [FaberPlatform] = []
    private(set) var listSessionsCallCount = 0
    private(set) var capabilitiesCallCount = 0
    private(set) var connectedRFBEndpoints: [(host: String, port: Int)] = []
    var rfbSamplePNG: Data?

    init() {
        var continuation: AsyncStream<MediaFrame>.Continuation!
        self.mediaFrames = AsyncStream<MediaFrame> { continuation = $0 }
        self.mediaContinuation = continuation
    }

    func yieldMediaFrame(_ frame: MediaFrame) {
        mediaContinuation.yield(frame)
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
        bundleId: String?,
        device: String?
    ) async throws -> DaemonSessionSummary {
        await beforeStartReply?()
        return try lock.withLock {
            startedTargets.append(targetId)
            if let device { requestedDevices.append(device) }
            if let bundleId { requestedBundleIDs.append(bundleId) }
            if let error = startErrorsByTarget[targetId] {
                throw error
            }
            let summary = DaemonSessionSummary(
                session: "sess-\(targetId)-\(startedTargets.count)",
                targetId: startTargetOverride ?? targetId,
                platform: platform.rawValue,
                posture: posture,
                status: "live",
                captureKind: .continuousVideo,
                epoch: 1,
                snapshot: nil,
                device: device,
                manifestPath: manifestPath,
                viewport: viewport, autoInspection: autoInspection
            )
            sessions.removeAll { $0.targetId == targetId }
            sessions.append(summary)
            return summary
        }
    }

    func connectRealMachineRFB(
        host: String,
        port: Int,
        manifestPath: String?,
        ephemeralPassword: String?
    ) async throws -> DaemonSessionSummary {
        await beforeConnectRFBReply?()
        let summary = lock.withLock { () -> DaemonSessionSummary in
            connectedRFBEndpoints.append((host: host, port: port))
            let targetId = "real-machine-\(host)-\(port)"
            let sessionId = "rfb-\(connectedRFBEndpoints.count)"
            let summary = DaemonSessionSummary(
                session: sessionId,
                targetId: targetId,
                platform: FaberPlatform.macos.rawValue,
                posture: .desktop,
                status: "running",
                captureKind: .sampledPreview,
                epoch: 1,
                snapshot: nil,
                device: "\(host):\(port)",
                manifestPath: manifestPath,
                viewport: [800, 600],
                autoInspection: false
            )
            sessions.append(summary)
            return summary
        }
        if let png = rfbSamplePNG {
            let now = DispatchTime.now().uptimeNanoseconds
            let header = try MediaFrameHeader(
                codec: .png,
                captureKind: .sampledPreview,
                flags: .keyframe,
                sessionHash: MediaFrameHeader.sessionHash(summary.session),
                generation: summary.epoch,
                seq: now,
                ptsNs: now,
                width: 2,
                height: 2,
                payloadLen: UInt32(png.count)
            )
            mediaContinuation.yield(MediaFrame(header: header, payload: png))
        }
        return summary
    }

    func stopSession(session: String) async throws -> Bool {
        lock.withLock {
            stoppedSessions.append(session)
            guard !rejectStop else { return false }
            sessions.removeAll { $0.session == session }
            return true
        }
    }

    func resumeSession(session: String) async throws -> Bool {
        true
    }

    func runtimeCapabilities() async throws -> [FaberPlatform: DaemonRuntimeCapability] {
        if failCapabilities { throw URLError(.networkConnectionLost) }
        return lock.withLock {
            capabilitiesCallCount += 1
            return capabilities
        }
    }

    func provisionTarget(platform: FaberPlatform, name: String?, dryRun: Bool) async throws -> TargetProvisionReceipt {
        lock.withLock {
            provisionedPlatforms.append(platform)
            if let name { requestedGuests.append(name) }
            if let updated = capabilitiesAfterProvision[platform] {
                capabilities[platform] = updated
            }
            if let receipt = provisionReceiptByPlatform[platform] {
                return receipt
            }
            return TargetProvisionReceipt(
                status: "ready",
                platform: platform.rawValue,
                name: name ?? platform.rawValue,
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
        viewport: [Int]?,
        scope: String?
    ) async throws -> [String: TargetSetSessionResult] {
        lock.withLock {
            changes.append((session, routeId, theme, viewport))
            return [session: TargetSetSessionResult(
                status: changeStatus, frameSha256: nil, epoch: UInt64(changes.count + 1), unverifiedSettings: nil, error: nil
            )]
        }
    }

    func inspect(request: InspectRequest) async throws -> InspectObservation {
        await beforeInspectionReply?()
        guard suppliesLinuxInspection else { throw DaemonClientError.invalidResponse("mock inspect skipped") }
        lock.withLock { inspectedEpochs.append(request.epoch) }
        let image = try InspectImage(image: "preview.png", px: [800, 600])
        let frame = try InspectFrame(clean: image, unit: .pt, toPx: [1, 0, 0, 1, 0, 0], captureKind: .sampledPreview)
        return try InspectObservation(session: request.session, epoch: request.epoch, snapshot: "snap-\(request.epoch)",
                                      revision: request.epoch, platform: .linux, frame: frame, nodes: [],
                                      consistency: .unstable, settle: .timeout)
    }

    var inputRequests: [PreviewInputRequest] = []
    var inputError: DaemonClientError?
    func previewInput(_ request: PreviewInputRequest) async throws {
        lock.withLock { inputRequests.append(request) }
        if let inputError { throw inputError }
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
        await beforeInspectionReply?()
        guard suppliesLinuxInspection else { throw DaemonClientError.invalidResponse("mock audit skipped") }
        return try FaberProtocol.AuditReceipt(platform: platform, findings: [])
    }

    func subscribeMedia(session: String, codecPref: String, maxFps: Int,
                        disconnected: @escaping @MainActor @Sendable (String) -> Void) async throws -> MediaSubscribeReceipt {
        lock.withLock {
            subscriptions.append(session)
            disconnect = disconnected
        }
        if let mediaError { throw mediaError }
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
        if let pinReply { return pinReply }
        throw DaemonClientError.invalidResponse("mock pin skipped")
    }

    func listPins(projectId: String?) async throws -> [PinRecord] {
        if rejectPinList { throw DaemonClientError.invalidResponse("pin list rejected") }
        return []
    }

    func verifyPin(pinId: String) async throws -> PinRecord? {
        nil
    }

    func resolvePin(pinId: String) async throws -> PinRecord? {
        lock.withLock { resolutionRequests.append(pinId) }
        guard pinReply?.pinId == pinId else { return nil }
        return try pinReply?.applying(.resolved("confirmed"))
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

    private func makeTestManifest(saveTo url: URL? = nil) throws -> FaberManifest {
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
        if let url { try Data(yaml.utf8).write(to: url) }
        return try FaberManifest.parse(yaml: yaml)
    }

    @Test("A direct Workbench YAML selection survives relaunch alongside a different default file")
    func directWorkbenchManifestRestore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("alternate.yaml")
        _ = try makeTestManifest(saveTo: source)
        try Data("invalid".utf8).write(to: root.appendingPathComponent("faber.yaml"))
        let defaults = makeIsolatedDefaults()
        let bridge = MockTargetLifecycleBridge()
        let model = WorkbenchViewModel(daemonClient: bridge, userDefaults: defaults, allowTempManifests: true)
        model.loadProject(at: source)
        let reopened = WorkbenchViewModel(daemonClient: bridge, userDefaults: defaults, allowTempManifests: true)
        #expect(reopened.sessionManifestURL?.path == source.standardizedFileURL.path)
        #expect(reopened.projectURL?.path == root.standardizedFileURL.path)
        #expect(reopened.projectLoadError == nil)
        #expect(reopened.targets.map(\.id) == model.targets.map(\.id))
    }

    @Test func passiveFreezeDoesNotStealFocusOrEraseSiblingDraft() throws {
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: MockTargetLifecycleBridge(),
                                    userDefaults: makeIsolatedDefaults())
        vm.focusTarget("webDesktop")
        let source = PreviewInputSource(targetID: "webDesktop", session: "live", ticket: UUID(),
                                        epoch: 1, width: 100, height: 200)
        vm.guestKeyFocus(source, active: true)
        vm.isPinModeEnabled = true
        _ = try #require(vm.beginSmartPin(targetId: "webDesktop", normalizedX: 0.4, normalizedY: 0.2))
        vm.focusFrozenConsole("macosMain", userInitiated: false)
        #expect(vm.focusedTargetId == "webDesktop" && vm.focusedGuestKeys == source)
        #expect(vm.pendingPinDraft?.targetId == "webDesktop" && vm.isPinModeEnabled)
        vm.focusFrozenConsole("macosMain", userInitiated: true)
        #expect(vm.focusedTargetId == "macosMain" && vm.focusedGuestKeys == nil)
        #expect(vm.pendingPinDraft?.targetId == "webDesktop")
        #expect(!vm.isPinModeEnabled)
        vm.pendingPinDraft?.note = "keep this note"
        vm.focusFrozenConsole("webDesktop", userInitiated: false)
        #expect(vm.pendingPinDraft?.note == "keep this note")
        vm.pendingPinDraft?.note = ""
        vm.focusFrozenConsole("webDesktop", userInitiated: false)
        #expect(vm.pendingPinDraft == nil)
    }

    @Test func refocusingBlockedCompareTargetDisarmsInputAndPinMode() async throws {
        let vm = try makeLinuxWorkbench(MockTargetLifecycleBridge())
        vm.selectLens(.compare)
        let index = try #require(vm.targets.firstIndex { $0.id == "gtk" })
        vm.targets[index].bindSession("blocked")
        let target = vm.targets[index]
        let console = ConsolePresentation(session: "blocked", epoch: target.epoch, project: vm.projectContext) { _, _ in
            .init(session: "blocked", epoch: target.epoch, token: "bad", image: Data())
        }
        vm.consoles[target.id] = console
        await console.refresh()
        #expect(console.blocksInput && console.token == nil)
        vm.focusTarget("qt")
        vm.isPinModeEnabled = true
        vm.guestKeyFocus(.init(targetID: "qt", session: "other", ticket: UUID(), epoch: 1,
                               width: 100, height: 100), active: true)
        vm.focusTarget(target.id)
        #expect(vm.focusedTargetId == target.id)
        #expect(!vm.isPinModeEnabled && vm.focusedGuestKeys == nil)
    }

    @Test func reopenedProjectDoesNotReuseFrozenState() throws {
        let vm = try makeLinuxWorkbench(MockTargetLifecycleBridge())
        let index = try #require(vm.targets.firstIndex { $0.id == "gtk" })
        vm.targets[index].bindSession("same")
        let target = vm.targets[index]
        let console = ConsolePresentation(session: "same", epoch: target.epoch, project: vm.projectContext) { _, _ in
            throw DaemonClientError.invalidResponse("unused")
        }
        vm.consoles[target.id] = console
        #expect(vm.console(for: target) === console)
        vm.projectGeneration = UUID()
        #expect(vm.console(for: target) == nil)
    }

    @Test("A changed scenario or removed target invalidates a pending pin")
    func pinCannotMigrateBetweenScenarios() throws {
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: MockTargetLifecycleBridge(),
                                    userDefaults: makeIsolatedDefaults())
        _ = try #require(vm.beginSmartPin(targetId: "webDesktop", normalizedX: 0.4, normalizedY: 0.2))
        vm.selectedScenarioName += " changed"
        #expect(vm.confirmPendingPin() == nil)
        #expect(vm.pendingPinDraft == nil)
        _ = try #require(vm.beginSmartPin(targetId: "webDesktop", normalizedX: 0.4, normalizedY: 0.2))
        vm.targets.removeAll()
        #expect(vm.confirmPendingPin() == nil)
        #expect(vm.pendingPinDraft == nil)
        #expect(vm.pins.isEmpty)
    }

    @Test("Resolution during pins.add follows the assigned daemon ID exactly once")
    func pinResolutionDuringAdd() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge,
                                    userDefaults: makeIsolatedDefaults())
        let index = try #require(vm.targets.firstIndex { $0.id == "webDesktop" })
        vm.targets[index].bindSession("web-session")
        vm.daemonConnected = true
        _ = try #require(vm.beginSmartPin(targetId: "webDesktop", normalizedX: 0.4, normalizedY: 0.5))
        let local = try #require(vm.confirmPendingPin())
        let remote = try PinRecord.assemble(id: "permanent", project: local.projectId,
            session: local.session, target: local.targetId, platform: local.platform, device: local.deviceClass,
            screen: local.screenId, scenario: local.scenario, desktopTitle: nil, nx: local.nx, ny: local.ny,
            node: local.node, rules: local.measuredRuleIds, note: local.note)
        bridge.pinReply = remote
        vm.pins.append(remote)
        vm.resolvePin(id: local.pinId)
        #expect(vm.resolvedPins.first?.pinId == local.pinId)
        for _ in 0..<100 {
            if vm.unsyncedPinIDs.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(bridge.pinResolutions == ["permanent"])
        #expect(vm.unsyncedPinIDs.isEmpty)
        #expect(vm.projectPins.count == 1)
        #expect(vm.selectedPinId == "permanent")
        #expect(vm.resolvedPins.first?.pinId == "permanent")
        #expect(vm.resolvedPins.first?.resolvedAt == "confirmed")
    }

    @Test("Console subscribers keep live media while explicit inspection remains available")
    func consoleInspection() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.autoInspection = false
        bridge.suppliesLinuxInspection = true
        let vm = try makeLinuxWorkbench(bridge)
        await vm.startTarget("gtk")
        let target = try #require(vm.targetState(id: "gtk"))
        let session = try #require(target.sessionId)
        #expect(target.autoInspection == false)
        #expect(!bridge.subscriptions.isEmpty)
        #expect(bridge.inspectedEpochs.isEmpty)
        await vm.refreshInspectionAndAudit(targetId: "gtk", sessionId: session, epoch: target.epoch)
        #expect(bridge.inspectedEpochs == [target.epoch])
    }

    @Test("Starting a route change invalidates startup inspection before target.set returns")
    func supersededInspection() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge,
                                    userDefaults: makeIsolatedDefaults())
        let index = try #require(vm.targets.firstIndex { $0.id == "webDesktop" })
        vm.targets[index].bindSession("web-session")
        bridge.beforeInspectionReply = { [weak vm] in vm?.beginApplyingState(targetIds: ["webDesktop"]) }
        let epoch = vm.targets[index].epoch
        await vm.refreshInspectionAndAudit(targetId: "webDesktop", sessionId: "web-session", epoch: epoch)
        #expect(vm.targets[index].isApplying)
        #expect(vm.targets[index].lastError == nil)
        #expect(vm.targets[index].statusWord == .applying)
        bridge.suppliesLinuxInspection = true
        await vm.refreshInspectionAndAudit(targetId: "webDesktop", sessionId: "web-session", epoch: epoch)
        #expect(bridge.inspectedEpochs.isEmpty)
    }

    @Test("Failed target status without an error string cannot be accepted or trigger inspection")
    func failedChangeWithoutMessage() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.changeStatus = "failed"
        bridge.suppliesLinuxInspection = true
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge,
                                    userDefaults: makeIsolatedDefaults())
        let index = try #require(vm.targets.firstIndex { $0.id == "webDesktop" })
        vm.targets[index].bindSession("web-session")
        vm.focusTarget("webDesktop")
        vm.daemonConnected = true
        await vm.applyScenarioToScope()
        #expect(bridge.changes.count == 1)
        #expect(bridge.inspectedEpochs.isEmpty)
        #expect(vm.targets[index].statusWord == .issues)
        #expect(!vm.targets[index].isApplying)
        #expect(vm.targets[index].lastError?.contains("failed") == true)
    }

    @Test("Failed pin list remains visible even when session.list succeeded")
    func failedPinSync() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.rejectPinList = true
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge,
                                    userDefaults: makeIsolatedDefaults())
        await vm.connectAndSyncWithDaemon()
        #expect(vm.daemonConnected)
        #expect(vm.lastPinFeedback?.contains("pin list rejected") == true)
        #expect(vm.runLedger.first?.kind == "pins.op")
        #expect(vm.runLedger.first?.verdict == "ERROR")
    }

    @Test("Route picker intersects target declarations and rejects unrelated scenarios before RPC")
    func routeScope() async throws {
        let manifest = try FaberManifest.parse(yaml: """
        version: 1
        project: { id: clients, name: Clients }
        targets:
          browser: { platform: web, app: "https://example.org" }
          phone: { platform: ios, app: "org.example.phone" }
          other: { platform: android, app: "org.example.other" }
        routes:
          phoneOnly:
            title: Phone
            phone: { open: "app://phone" }
          shared:
            title: Shared
            browser: { open: "/" }
            phone: { open: "app://shared" }
        """)
        let vm = WorkbenchViewModel(manifest: manifest, daemonClient: MockTargetLifecycleBridge(), userDefaults: makeIsolatedDefaults())
        vm.focusTarget("phone")
        vm.selectedScreenId = "phoneOnly"
        #expect(!vm.canBroadcastSelectedScreen)
        vm.focusTarget("browser")
        #expect(vm.orderedRouteIDs == ["shared"])
        #expect(vm.selectedScreenId == "shared")
        vm.selectedScreenId = "phoneOnly"
        #expect(vm.selectedScreenId.isEmpty)
        await vm.applyScenarioToScope()
        #expect(vm.liveRuntimeGuidanceBanner != nil)
        vm.applyScope = .allTargets
        #expect(vm.orderedRouteIDs.isEmpty && vm.selectedScreenId.isEmpty)
    }

    private func makeLinuxWorkbench(_ bridge: MockTargetLifecycleBridge) throws -> WorkbenchViewModel {
        let manifest = try FaberManifest.parse(yaml: """
        version: 1
        project: { id: linux-clients, name: Clients }
        targets:
          gtk: { platform: linux, desktop: gnome, toolkit: gtk4, app: "linux/gnome/build/mochie-gnome", sourcePaths: [linux/gnome], viewport: [1280, 800] }
          qt: { platform: linux, desktop: kde, toolkit: kirigami, app: "linux/kde/build/mochie-kde", sourcePaths: [linux/kde], viewport: [1440, 900] }
          legacy: { platform: linux }
        routes:
          oneOnly:
            title: GNOME Only
            gtk: { open: "demo:empty" }
          shared:
            title: Inbox
            gtk: { open: "demo:populated" }
            qt: { open: "demo:populated" }
          settings:
            title: Settings
            gtk: { open: "demo:prefs" }
            qt: { open: "demo:prefs" }
        """)
        let vm = WorkbenchViewModel(manifest: manifest, daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        vm.projectURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return vm
    }

    @Test func namedWindowsSharing() throws {
        let manifest = try FaberManifest.parse(yaml: """
        version: 1
        project: { id: named-windows, name: Windows }
        targets:
          win: { platform: windows }
        """)
        let model = WorkbenchViewModel(manifest: manifest, daemonClient: MockTargetLifecycleBridge(),
                                       userDefaults: makeIsolatedDefaults())
        var target = try #require(model.targetState(id: "win"))
        target.bindSession("named")
        target.sessionDevice = "test-arm64"
        target.sessionTransport = "qemu-rfb"
        target.sessionHost = "127.0.0.1:2222"
        guard case .guest(_, _, _, .windows, let name, _, _) = SharingDestination(target, project: model.projectContext) else {
            Issue.record("Missing Windows guest")
            return
        }
        #expect(name == "test-arm64")
        target.bindSession(nil)
        #expect(target.sessionDevice == nil)
        #expect(target.sessionTransport == nil)
        #expect(target.sessionHost == nil)
    }

    @Test("Remote lan_ssh Windows/Linux sessions never route to local QEMU openGuest")
    func remoteLanSSHNeverRoutesToLocalGuest() throws {
        let manifest = try FaberManifest.parse(yaml: """
        version: 1
        project: { id: lan-ssh-sharing, name: LAN SSH Sharing }
        targets:
          win: { platform: windows }
          lin: { platform: linux }
        """)
        let vm = WorkbenchViewModel(manifest: manifest, daemonClient: MockTargetLifecycleBridge(),
                                    userDefaults: makeIsolatedDefaults())
        let docs = MachinesConfigDocument(
            platforms: [
                "windows": MachinePlatformConfig(activeMode: .lanSSH, selectedMachineId: "win-node"),
                "linux": MachinePlatformConfig(activeMode: .lanSSH, selectedMachineId: "lin-node"),
            ],
            machines: [
                MachineEntry(
                    id: "win-node",
                    name: "Win Lab Node",
                    kind: .lanSSH,
                    platforms: [.windows],
                    host: "win-lab.example.invalid",
                    transport: "ssh",
                    vncPort: 5905,
                    rdpPort: 3390
                ),
                MachineEntry(
                    id: "lin-node",
                    name: "Linux Box",
                    kind: .lanSSH,
                    platforms: [.linux],
                    host: "linux-lab.example.invalid",
                    transport: "ssh",
                    vncPort: 5910,
                    rdpPort: 3389
                ),
            ]
        )

        var win = try #require(vm.targetState(id: "win"))
        win.bindSession("win-ssh-1")
        win.sessionTransport = "ssh-win-agent"
        win.sessionHost = "win-lab.example.invalid"
        win.sessionDevice = "win11-arm64"
        guard case .remoteMachine(let wHost, let wVNC, let wRDP, let wID, .windows, let wTunnel, let wTitle) =
                SharingDestination(win, project: vm.projectContext, machines: docs) else {
            Issue.record("Remote lan_ssh Windows session must route to .remoteMachine, never .guest")
            return
        }
        #expect(wHost == "win-lab.example.invalid")
        #expect(wVNC == 5905)
        #expect(wRDP == 3390)
        #expect(wID == "win-node")
        #expect(wTunnel == true)
        #expect(wTitle == "Win Lab Node")

        var lin = try #require(vm.targetState(id: "lin"))
        lin.bindSession("linux-ssh-1")
        lin.sessionTransport = "ssh"
        lin.sessionHost = "linux-lab.example.invalid"
        lin.sessionDevice = "linux-lab.example.invalid"
        guard case .remoteMachine(let lHost, let lVNC, let lRDP, let lID, .linux, let lTunnel, _) =
                SharingDestination(lin, project: vm.projectContext, machines: docs) else {
            Issue.record("Remote lan_ssh Linux session must route to .remoteMachine, never .guest")
            return
        }
        #expect(lHost == "linux-lab.example.invalid")
        #expect(lVNC == 5910)
        #expect(lRDP == 3389)
        #expect(lID == "lin-node")
        #expect(lTunnel == true)

        // Direct tcp-rfb session routes to .remoteMachine without SSH tunnel.
        var direct = try #require(vm.targetState(id: "win"))
        direct.bindSession("rfb-1")
        direct.sessionTransport = "tcp-rfb"
        direct.sessionHost = "127.0.0.1:5902"
        direct.sessionDevice = "127.0.0.1:5902"
        guard case .remoteMachine(let dHost, let dVNC, _, let dID, .windows, let dTunnel, _) =
                SharingDestination(direct, project: vm.projectContext, machines: docs) else {
            Issue.record("Direct tcp-rfb session must route to .remoteMachine")
            return
        }
        #expect(dHost == "127.0.0.1")
        #expect(dVNC == 5902)
        #expect(dID == nil)
        #expect(dTunnel == false)

        // Missing transport on local host must NOT slip into local QEMU openGuest.
        var unknown = try #require(vm.targetState(id: "win"))
        unknown.bindSession("unknown-1")
        unknown.sessionHost = "local"
        unknown.sessionTransport = nil
        #expect(SharingDestination(unknown, project: vm.projectContext, machines: MachinesConfigDocument.defaultDocument()) == nil)
    }

    @Test("MachinesConfig persists optional rdpPort alongside vncPort")
    func rdpPortCodableRoundTrip() throws {
        let entry = MachineEntry(
            id: "rdp-win",
            name: "RDP Windows",
            kind: .lanSSH,
            platforms: [.windows],
            host: "win-rdp.example.invalid",
            transport: "ssh",
            vncPort: 5901,
            rdpPort: 3391
        )
        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(MachineEntry.self, from: data)
        #expect(decoded.vncPort == 5901)
        #expect(decoded.rdpPort == 3391)
    }

    @Test func sharingPortValidation() {
        #expect(ScreenSharingSheet.parsePort(" 5900\n") == 5900)
        #expect(ScreenSharingSheet.parsePort("65535") == 65535)
        for invalid in ["", "port", "-1", "0", "65536", "9 9"] {
            #expect(ScreenSharingSheet.parsePort(invalid) == nil)
        }
    }

    @Test("resolveRDPFallback tunnels through SSH (forwarding sshPort & proxyJump) without direct TCP probe")
    func resolveRDPFallbackUsesTunnelWhenSSHEnabled() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-sheet-rdp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mockSSH = tempDir.appendingPathComponent("mock-ssh.py")
        let script = """
        #!/usr/bin/env python3
        import signal, socket, sys, time
        args = sys.argv[1:]
        port = None
        for i, a in enumerate(args):
            if a == "-L" and i + 1 < len(args):
                port = int(args[i + 1].split(":")[1])
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", port))
        s.listen(4)
        stop = False
        def handle(_sig, _frame):
            global stop
            stop = True
        signal.signal(signal.SIGTERM, handle)
        s.settimeout(0.1)
        while not stop:
            try:
                c, _ = s.accept()
                c.close()
            except socket.timeout:
                pass
        s.close()
        """
        try Data(script.utf8).write(to: mockSSH)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockSSH.path)

        var tunnelCalls: [(host: String, remotePort: Int, sshPort: Int?, proxyJump: String?)] = []
        var openedLease: SSHPortTunnelLease?
        var probedEndpoint: (host: String, port: Int)?
        var directCalls = 0

        let found = ScreenSharingSheet.resolveRDPFallback(
            host: "win-alias.example.invalid",
            vncPort: 5900,
            rdpPort: 3391,
            platform: .windows,
            viaSSHTunnel: true,
            sshPort: 2222,
            proxyJump: "bastion.example.invalid",
            openTunnel: { host, remotePort, sshPort, proxyJump in
                tunnelCalls.append((host, remotePort, sshPort, proxyJump))
                let lease = try SSHPortTunnelLease.open(
                    host: host,
                    remotePort: remotePort,
                    sshPort: sshPort,
                    proxyJump: proxyJump,
                    startupTimeout: 5.0,
                    executablePath: mockSSH.path
                )
                openedLease = lease
                return lease
            },
            rdpProbe: { host, port in
                probedEndpoint = (host, port)
                return true
            },
            directProbe: { _, _, _, _ in
                directCalls += 1
                return ScreenSharingPreflightReport(
                    host: "unexpected",
                    port: 5900,
                    platform: "windows",
                    viaSSHTunnel: false,
                    status: .rdpOnly,
                    rdpPortOpen: true,
                    rdpPort: 3391,
                    suggestScreenSharingFallback: false,
                    canOpenScreenSharing: false,
                    preferredProtocol: .rdp,
                    summary: "unexpected"
                )
            }
        )
        #expect(found == true)
        #expect(directCalls == 0)
        try #require(tunnelCalls.count == 1)
        #expect(tunnelCalls[0].host == "win-alias.example.invalid")
        #expect(tunnelCalls[0].remotePort == 3391)
        #expect(tunnelCalls[0].sshPort == 2222)
        #expect(tunnelCalls[0].proxyJump == "bastion.example.invalid")
        #expect(probedEndpoint?.host == "127.0.0.1")
        #expect(probedEndpoint?.port == openedLease?.localPort)
        #expect(openedLease?.isActive == false)

        // Throwing SSH opener must fail closed with zero direct TCP fallback calls.
        var throwingDirect = 0
        let throwFound = ScreenSharingSheet.resolveRDPFallback(
            host: "win-alias.example.invalid",
            vncPort: 5900,
            rdpPort: 3391,
            platform: .windows,
            viaSSHTunnel: true,
            sshPort: 2222,
            proxyJump: "bastion.example.invalid",
            openTunnel: { _, _, _, _ in throw SSHVNCTunnelError.portAllocationFailed },
            directProbe: { _, _, _, _ in
                throwingDirect += 1
                return ScreenSharingPreflightReport(
                    host: "unexpected", port: 5900, platform: "windows", viaSSHTunnel: false,
                    status: .rdpOnly, rdpPortOpen: true, rdpPort: 3391,
                    suggestScreenSharingFallback: false, canOpenScreenSharing: false,
                    preferredProtocol: .rdp, summary: "unexpected"
                )
            }
        )
        #expect(throwFound == false)
        #expect(throwingDirect == 0)

        // Negative RDP probe over tunnel must return false, avoid direct fallback, and close the lease.
        var negLease: SSHPortTunnelLease?
        var negDirect = 0
        let negFound = ScreenSharingSheet.resolveRDPFallback(
            host: "win-alias.example.invalid",
            vncPort: 5900,
            rdpPort: 3391,
            platform: .windows,
            viaSSHTunnel: true,
            openTunnel: { host, remotePort, sshPort, proxyJump in
                let lease = try SSHPortTunnelLease.open(
                    host: host, remotePort: remotePort, sshPort: sshPort, proxyJump: proxyJump,
                    startupTimeout: 5.0, executablePath: mockSSH.path
                )
                negLease = lease
                return lease
            },
            rdpProbe: { _, _ in false },
            directProbe: { _, _, _, _ in
                negDirect += 1
                return ScreenSharingPreflightReport(
                    host: "unexpected", port: 5900, platform: "windows", viaSSHTunnel: false,
                    status: .rdpOnly, rdpPortOpen: true, rdpPort: 3391,
                    suggestScreenSharingFallback: false, canOpenScreenSharing: false,
                    preferredProtocol: .rdp, summary: "unexpected"
                )
            }
        )
        #expect(negFound == false)
        #expect(negDirect == 0)
        #expect(negLease?.isActive == false)

        // Non-tunnel path uses directProbe and never opens an SSH tunnel.
        var nonTunnelOpens = 0
        var nonTunnelDirect = 0
        let directFound = ScreenSharingSheet.resolveRDPFallback(
            host: "127.0.0.1",
            vncPort: 5900,
            rdpPort: 3389,
            platform: .windows,
            viaSSHTunnel: false,
            openTunnel: { _, _, _, _ in
                nonTunnelOpens += 1
                throw SSHVNCTunnelError.portAllocationFailed
            },
            directProbe: { _, _, _, _ in
                nonTunnelDirect += 1
                return ScreenSharingPreflightReport(
                    host: "127.0.0.1",
                    port: 5900,
                    platform: "windows",
                    viaSSHTunnel: false,
                    status: .rdpOnly,
                    rdpPortOpen: true,
                    rdpPort: 3389,
                    suggestScreenSharingFallback: false,
                    canOpenScreenSharing: false,
                    preferredProtocol: .rdp,
                    summary: "rdp only"
                )
            }
        )
        #expect(directFound == true)
        #expect(nonTunnelOpens == 0)
        #expect(nonTunnelDirect == 1)
    }

    @Test("persistVNCPasswordBestEffort returns non-fatal warning on Keychain failure without throwing or leaking secret")
    func persistVNCPasswordBestEffortHandlesFailure() {
        let secret = "Sup3rS3cr3t-Keychain-Test!"
        let warning = ScreenSharingSheet.persistVNCPasswordBestEffort(
            password: secret,
            host: "127.0.0.1",
            port: 5901,
            platform: .macos,
            save: { _, _, _ in
                throw VNCKeychainError.keychainStatus(-25293)
            }
        )
        #expect(warning != nil)
        let summary = warning?.summary ?? ""
        #expect(!summary.contains(secret))

        let ok = ScreenSharingSheet.persistVNCPasswordBestEffort(
            password: secret,
            host: "127.0.0.1",
            port: 5901,
            platform: .macos,
            save: { _, _, _ in }
        )
        #expect(ok == nil)
    }

    @Test("Connect in Workbench registers tcp-rfb session, publishes frame to MediaHub, and focuses tile")
    func connectRealMachineRFBRegistersSessionPublishesFrameAndFocusesTile() async throws {
        // Valid 2x2 RGBA PNG payload so DecodedMediaFrame decodes cleanly without discarding.
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP4z8AARAwQCgAf7gP9i18U1AAAAABJRU5ErkJggg=="
        let samplePNG = try #require(Data(base64Encoded: pngBase64))
        let bridge = MockTargetLifecycleBridge()
        bridge.rfbSamplePNG = samplePNG

        let manifest = try FaberManifest.parse(yaml: """
        version: 1
        project: { id: rfb-connect-test, name: RFB Connect Test }
        targets:
          web: { platform: web, app: "http://127.0.0.1:3000" }
        """)
        let vm = WorkbenchViewModel(manifest: manifest, daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        vm.activeLens = .review
        vm.selectedDeviceClass = .phone

        let targetId = try await vm.connectRealMachineRFB(host: "127.0.0.1", port: 5901, ephemeralPassword: nil)

        #expect(targetId == "real-machine-127.0.0.1-5901")
        #expect(bridge.connectedRFBEndpoints.count == 1)
        #expect(bridge.connectedRFBEndpoints[0].host == "127.0.0.1")
        #expect(bridge.connectedRFBEndpoints[0].port == 5901)
        #expect(vm.focusedTargetId == targetId)
        #expect(vm.activeLens == .focus)
        #expect(vm.selectedDeviceClass == .desktop)

        let connected = try #require(vm.targetState(id: targetId))
        #expect(connected.sessionId == "rfb-1")
        #expect(connected.sessionDevice == "127.0.0.1:5901")
        #expect(connected.displayTitle == "Real Machine · 127.0.0.1:5901")
        #expect(connected.autoInspection == false)
        #expect(bridge.subscriptions.contains("rfb-1"))

        // Yield to let the media consumer task ingest the published MediaFrame.
        for _ in 0..<20 where vm.targetState(id: targetId)?.lastGoodFrame == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let refreshed = try #require(vm.targetState(id: targetId))
        #expect(refreshed.lastGoodFrame != nil)
        #expect(refreshed.lastGoodFrame?.sessionId == "rfb-1")
        #expect(refreshed.lastGoodFrame?.header.generation == 1)
        vm.stopDaemonStreams()
    }

    @Test("Screen Sharing binds only a running named desktop at the selected epoch")
    func sharingDestinations() throws {
        let model = try makeLinuxWorkbench(MockTargetLifecycleBridge())
        for id in ["gtk", "qt", "legacy"] {
            var target = try #require(model.targetState(id: id))
            #expect(SharingDestination(target, project: model.projectContext) == nil)
            target.bindSession("active")
            target.epoch = 42
            target.sessionTransport = "qemu-rfb"
            target.sessionHost = "local"
            if let desktop = target.desktop {
                let destination = try #require(SharingDestination(target, project: model.projectContext))
                guard case .guest(let selected, let session, let epoch, let platform, let name, _, _) = destination else {
                    Issue.record("Expected a local desktop")
                    continue
                }
                #expect(selected == id && session == "active" && epoch == 42)
                #expect(platform == .linux && name == desktop.defaultDevice)
                model.projectGeneration = UUID()
                #expect(SharingDestination(target, project: model.projectContext) != destination)
                let current = SharingDestination(target, project: model.projectContext)
                target.sessionDevice = "test-desktop"
                #expect(SharingDestination(target, project: model.projectContext) != current)
                target.autoInspection = false
                target.bindSession("active")
                #expect(!target.autoInspection)
                guard case .guest(_, _, _, _, let selectedDevice, _, _) = SharingDestination(target, project: model.projectContext) else {
                    Issue.record("Missing named Linux session")
                    continue
                }
                #expect(selectedDevice == "test-desktop")
            } else {
                #expect(SharingDestination(target, project: model.projectContext) == nil)
            }
            target.isAsleep = true
            #expect(SharingDestination(target, project: model.projectContext) == nil)
        }
    }

    @Test("Static checks scan only the selected Linux client and its declared assets")
    func linuxClientAudit() async throws {
        let vm = try makeLinuxWorkbench(MockTargetLifecycleBridge())
        let root = try #require(vm.projectURL)
        let gtk = root.appendingPathComponent("linux/gnome")
        let qt = root.appendingPathComponent("linux/kde")
        try FileManager.default.createDirectory(at: gtk, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: qt, withIntermediateDirectories: true)
        try "adw.NewApplicationWindow(app)".write(to: gtk.appendingPathComponent("main.go"), atomically: true, encoding: .utf8)
        try "Kirigami.ApplicationWindow { color: \"#abcdef\" }".write(to: qt.appendingPathComponent("Main.qml"), atomically: true, encoding: .utf8)
        try Data().write(to: qt.appendingPathComponent("empty.png"))
        let gnome = try #require(await vm.runInProcessStaticAndAssetAudit(for: "gtk"))
        let kde = try #require(await vm.runInProcessStaticAndAssetAudit(for: "qt"))
        #expect(gnome.receipt.status == .pass && gnome.assetFilesScanned == 0)
        #expect(kde.staticFindingCount == 1 && kde.assetFindingCount == 1)
        #expect(vm.targetState(id: "gtk")?.auditReceipt == gnome.receipt)
        #expect(vm.lastStaticAuditSummary?.contains("Static checks only") == true)
    }

    @Test func failedAndSupersededPinInspectionsExplainRejectionAndAllowRetry() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = try makeLinuxWorkbench(bridge)
        let index = try #require(vm.targets.firstIndex { $0.id == "gtk" })
        vm.targets[index].bindSession("pin-session")
        vm.targets[index].epoch = 2
        vm.targets[index].appliedRouteID = "settings"
        vm.focusTarget("gtk")
        vm.daemonConnected = true
        vm.isPinModeEnabled = true
        bridge.sessions = [
            DaemonSessionSummary(session: "pin-session", targetId: "gtk", platform: "linux", epoch: 2,
                                 device: LinuxDesktop.gnome.defaultDevice, manifestPath: vm.sessionManifestURL?.path)
        ]
        vm.targets[index].awaitingInputInspection = true
        await vm.placePin(targetId: "gtk", normalizedX: 0.2, normalizedY: 0.3)
        #expect(vm.pendingPinDraft == nil && !vm.targets[index].awaitingInputInspection)
        #expect(vm.lastPinFeedback?.contains("mock inspect skipped") == true)
        vm.lastPinFeedback = nil
        await vm.placePin(targetId: "gtk", normalizedX: 0.2, normalizedY: 0.3)
        #expect(vm.lastPinFeedback?.contains("mock inspect skipped") == true)
        bridge.suppliesLinuxInspection = true
        vm.previewDispatch = Task { @MainActor [weak vm] in
            vm?.targets[index].mediaTicket = UUID()
        }
        await vm.placePin(targetId: "gtk", normalizedX: 0.2, normalizedY: 0.3)
        #expect(vm.pendingPinDraft == nil && vm.lastPinFeedback?.contains("preview changed") == true)
        #expect(bridge.inspectedEpochs.isEmpty)
        vm.previewDispatch = nil
        vm.lastPinFeedback = nil
        bridge.beforeInspectionReply = { [weak vm] in vm?.targets[index].epoch = 3 }
        await vm.placePin(targetId: "gtk", normalizedX: 0.2, normalizedY: 0.3)
        #expect(vm.pendingPinDraft == nil && vm.lastPinFeedback?.contains("preview changed") == true)
        bridge.beforeInspectionReply = nil
        await vm.placePin(targetId: "gtk", normalizedX: 0.2, normalizedY: 0.3)
        #expect(vm.pendingPinDraft?.snapshot == "snap-3")
    }

    @Test func livePinOwnsInspectionUntilReply() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = try makeLinuxWorkbench(bridge)
        let index = try #require(vm.targets.firstIndex { $0.id == "gtk" })
        vm.targets[index].bindSession("pin-session")
        vm.targets[index].epoch = 2
        vm.targets[index].appliedRouteID = "settings"
        vm.focusTarget("gtk")
        vm.daemonConnected = true
        vm.isPinModeEnabled = true
        bridge.suppliesLinuxInspection = true
        bridge.beforeInspectionReply = { [weak vm, weak bridge] in
            bridge?.beforeInspectionReply = nil
            await vm?.refreshInspectionAndAudit(targetId: "gtk", sessionId: "pin-session", epoch: 2)
            await vm?.placePin(targetId: "gtk", normalizedX: 0.8, normalizedY: 0.9)
        }
        await vm.placePin(targetId: "gtk", normalizedX: 0.2, normalizedY: 0.3)
        #expect(bridge.inspectedEpochs == [2])
        #expect(vm.pendingPinDraft?.snapshot == "snap-2")
    }

    @Test func livePinInspectsAtPlacementAndRejectsReplacedSnapshot() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = try makeLinuxWorkbench(bridge)
        let index = try #require(vm.targets.firstIndex { $0.id == "gtk" })
        vm.targets[index].bindSession("pin-session")
        vm.targets[index].epoch = 2
        vm.targets[index].appliedRouteID = "settings"
        vm.focusTarget("gtk")
        vm.daemonConnected = true
        vm.isPinModeEnabled = true
        bridge.suppliesLinuxInspection = true
        await vm.placePin(targetId: "gtk", normalizedX: 0.2, normalizedY: 0.3)
        #expect(bridge.inspectedEpochs == [2])
        #expect(vm.pendingPinDraft?.snapshot == "snap-2")
        vm.targets[index].latestObservation = nil
        #expect(vm.confirmPendingPin() == nil)
        #expect(vm.pins.isEmpty)
    }

    @Test func directInputRequiresTheDisplayedSessionButNoInspection() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = try makeLinuxWorkbench(bridge)
        defer { vm.stopDaemonStreams() }
        bridge.sessions = [
            DaemonSessionSummary(session: "preview", targetId: "gtk", platform: "linux", epoch: 3,
                                 device: LinuxDesktop.gnome.defaultDevice, manifestPath: vm.sessionManifestURL?.path)
        ]
        vm.focusTarget("gtk")
        await vm.connectAndSyncWithDaemon()
        #expect(vm.previewInputSource(for: "gtk") == nil)
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        func frame(seq: UInt64, width: UInt16) throws -> MediaFrame {
            let header = try MediaFrameHeader(codec: .png, captureKind: .sampledPreview,
                sessionHash: MediaFrameHeader.sessionHash("preview"), generation: 3, seq: seq, ptsNs: seq,
                width: width, height: 1, payloadLen: UInt32(png.count))
            return MediaFrame(header: header, payload: png)
        }
        vm.ingestMediaFrame(try frame(seq: 1, width: 2))
        #expect(vm.previewInputSource(for: "gtk") == nil)
        let finding = try AuditFinding(ruleId: "linux.hit.minimum", tier: .runtime, severity: .error,
            confidence: .measured, message: "Small target")
        vm.updateAuditReceipt(try AuditReceipt(platform: .linux, findings: [finding]), for: "gtk")
        vm.ingestMediaFrame(try frame(seq: 2, width: 1))
        #expect(vm.targetState(id: "gtk")?.statusWord == .issues)
        #expect(vm.targetState(id: "gtk")?.latestObservation == nil)
        let source = try #require(vm.previewInputSource(for: "gtk"))
        vm.guestKeyFocus(source, active: true)
        vm.isShowingProjectImporter = true
        #expect(vm.previewInputSource(for: "gtk") == nil)
        vm.isShowingProjectImporter = false
        #expect(vm.focusedGuestKeys == nil)
        #expect(vm.previewInputSource(for: "gtk") == source)
        vm.guestKeyFocus(source, active: true)
        vm.sharingDestination = .machine
        #expect(vm.stageInputSuspended)
        #expect(vm.focusedGuestKeys == nil)
        #expect(vm.previewInputSource(for: "gtk") == nil)
        vm.sharingDestination = nil
        #expect(!vm.stageInputSuspended)
        #expect(vm.previewInputSource(for: "gtk") == source)
        #expect(vm.focusedGuestKeys == nil)
        let tap = try ActRequest.Action(op: .tap, norm: [0.5, 0.25])
        let key = try #require(PreviewInputSource.keyboard(.return, characters: "", modifiers: []))
        let letter = try #require(PreviewInputSource.keyboard("p", characters: "p", modifiers: []))
        #expect(key.key == "Enter" && letter.text == "p")
        #expect(PreviewInputSource.keyboard("p", characters: "P", modifiers: [.shift])?.text == "P")
        #expect(PreviewInputSource.keyboard("1", characters: "!", modifiers: [.shift])?.text == "!")
        #expect(PreviewInputSource.keyboard("p", characters: "p", modifiers: [.command]) == nil)
        let scroll = try ActRequest.Action(op: .scroll, norm: [0.2, 0.3], delta: [0, 20])
        let inputs = [tap, letter, key, scroll]
        bridge.suppliesLinuxInspection = true
        let inspections = bridge.inspectedEpochs.count
        vm.enqueuePreviewInput(tap, from: source)
        await vm.previewDispatch?.value
        #expect(bridge.inputRequests.map(\.action) == [tap])
        #expect(bridge.inspectedEpochs.count == inspections)
        #expect(vm.targetState(id: "gtk")?.latestObservation == nil)
        vm.selectOverlay(.hitTargets)
        for action in inputs.dropFirst() { vm.enqueuePreviewInput(action, from: source) }
        await vm.previewDispatch?.value
        for _ in 0..<100 where vm.targetState(id: "gtk")?.latestObservation == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(vm.targetState(id: "gtk")?.latestObservation?.snapshot == "snap-3")
        #expect(bridge.inspectedEpochs.count == inspections + 1)
        #expect(bridge.inputRequests.map(\.action) == inputs)
        #expect(bridge.inputRequests.allSatisfy { $0.session == "preview" && $0.epoch == 3 && $0.width == 1 && $0.height == 1 })

        let console = ConsolePresentation(session: "preview", epoch: 3, project: vm.projectContext) { _, _ in
            .init(session: "preview", epoch: 3, token: "agent", seq: 8, image: png, width: 1, height: 1)
        }
        vm.consoles["gtk"] = console
        await console.refresh()
        #expect(vm.previewInputSource(for: "gtk") == nil)
        #expect(vm.beginSmartPin(targetId: "gtk", normalizedX: 0.5, normalizedY: 0.5) == nil)
        vm.enqueuePreviewInput(tap, from: source)
        #expect(vm.previewDispatch == nil)
        vm.consoles["gtk"] = nil

        vm.isLiveFrameHeld = true
        vm.enqueuePreviewInput(tap, from: source)
        vm.isLiveFrameHeld = false
        vm.isPinModeEnabled = true
        vm.enqueuePreviewInput(tap, from: source)
        vm.isPinModeEnabled = false
        vm.focusTarget("qt")
        vm.enqueuePreviewInput(tap, from: source)
        vm.focusTarget("gtk")
        #expect(vm.previewDispatch == nil)
        vm.enqueuePreviewInput(letter, from: source)
        vm.toggleHoldLiveFrame()
        vm.toggleHoldLiveFrame()
        await vm.previewDispatch?.value
        #expect(bridge.inputRequests.map(\.action) == inputs)
        bridge.inputError = .invalidResponse("Lost reply")
        vm.enqueuePreviewInput(tap, from: source)
        vm.enqueuePreviewInput(letter, from: source)
        await vm.previewDispatch?.value
        #expect(bridge.inputRequests.map(\.action) == inputs + [tap])
        #expect(vm.targetState(id: "gtk")?.statusWord == .issues)

        let idx = try #require(vm.targets.firstIndex(where: { $0.id == "gtk" }))
        vm.targets[idx].epoch = 4
        #expect(vm.previewInputSource(for: "gtk") == nil)
        vm.targets[idx].epoch = 3
        vm.targets[idx].bindSession("another")
        vm.enqueuePreviewInput(tap, from: source)
        #expect(vm.previewDispatch == nil)
    }

    @Test func previewSwipeUsesFramePixels() throws {
        let source = PreviewInputSource(targetID: "phone", session: "session", ticket: UUID(), epoch: 1,
                                        width: 1080, height: 1920)
        let swipe = try source.swipe(from: .init(x: 0.5, y: 0.75), to: .init(x: 0.25, y: 0.125), duration: 0.2)
        #expect(swipe.xy == [540, 1440])
        #expect(swipe.endXY == [270, 240])
        #expect(swipe.durationMs == 200)
    }

    @Test func mediaFailureCannotLeaveATileLiveOrInvalidateANewerSubscription() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = try makeLinuxWorkbench(bridge)
        defer { vm.stopDaemonStreams() }
        bridge.sessions = [
            DaemonSessionSummary(session: "ours", targetId: "gtk", platform: "linux", epoch: 3,
                                 device: LinuxDesktop.gnome.defaultDevice, manifestPath: vm.sessionManifestURL?.path)
        ]
        bridge.mediaError = .rpcError(code: -32003, message: "Capture unavailable")
        await vm.connectAndSyncWithDaemon()
        #expect(vm.targetState(id: "gtk")?.statusWord == .issues)
        #expect(vm.targetState(id: "gtk")?.lastError?.contains("Capture unavailable") == true)
        let retired = try #require(bridge.disconnect)
        bridge.mediaError = nil
        bridge.suppliesLinuxInspection = true
        await vm.connectAndSyncWithDaemon()
        bridge.disconnect?("retry socket")
        await vm.startTarget("gtk")
        #expect(bridge.startedTargets.isEmpty)
        #expect(bridge.subscriptions.last == "ours")
        #expect(vm.targetState(id: "gtk")?.waitingForFirstFrame == true)
        #expect(vm.targetState(id: "gtk")?.needsProvisioning == false)
        retired("late failure")
        #expect(vm.targetState(id: "gtk")?.mediaError == nil)
        bridge.disconnect?("lost socket")
        #expect(vm.targetState(id: "gtk")?.lastError == "lost socket")
        #expect(vm.targetState(id: "gtk")?.statusWord == .issues)
    }

    @Test("A successful dry run is not a named guest provisioning receipt")
    func plannedGuestDoesNotVerify() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = try makeLinuxWorkbench(bridge)
        bridge.provisionReceiptByPlatform[.linux] = TargetProvisionReceipt(
            status: "planned", platform: "linux", name: LinuxDesktop.kde.defaultDevice, channel: "stable", source: "lima",
            steps: [], remediation: nil, exitCode: 0, checkedAt: "2026-12-18T22:20:00Z")
        await vm.provisionTarget("qt")
        #expect(vm.targetState(id: "qt")?.runtimeStatus == "UNKNOWN")
        #expect(vm.targetState(id: "qt")?.lastError != nil)
        #expect(vm.runLedger.first?.verdict != "READY")
    }

    @Test("GNOME and KDE bind only the matching project, guest and media stream")
    func linuxGuestIsolation() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = try makeLinuxWorkbench(bridge)
        let path = try #require(vm.sessionManifestURL?.path)
        bridge.capabilities[.linux] = DaemonRuntimeCapability(status: "VERIFIED", checkedAt: "2026-12-18T22:00:00Z")
        bridge.sessions = [
            DaemonSessionSummary(session: "ours", targetId: "gtk", platform: "linux", epoch: 3, device: LinuxDesktop.gnome.defaultDevice, manifestPath: path),
            DaemonSessionSummary(session: "other", targetId: "gtk", platform: "linux", epoch: 9, device: LinuxDesktop.gnome.defaultDevice, manifestPath: path + ".other"),
            DaemonSessionSummary(session: "wrong-guest", targetId: "qt", platform: "linux", epoch: 1, device: LinuxDesktop.gnome.defaultDevice, manifestPath: path),
            DaemonSessionSummary(session: "unknown", targetId: "qt", platform: "linux", epoch: 1, device: LinuxDesktop.kde.defaultDevice),
        ]
        await vm.connectAndSyncWithDaemon()
        #expect(bridge.subscriptions == ["ours"])
        #expect(vm.targetState(id: "gtk")?.runtimeStatus != "VERIFIED")
        #expect(vm.targetState(id: "gtk")?.sessionId == "ours")
        #expect(vm.beginSmartPin(targetId: "gtk", normalizedX: 0.1, normalizedY: 0.2) == nil)
        #expect(vm.targetState(id: "qt")?.sessionId == nil)
        #expect(vm.targetState(id: "qt")?.runtimeStatus != "VERIFIED")
        #expect(vm.targetState(id: "legacy")?.runtimeStatus == "VERIFIED")
        await vm.provisionTarget("qt")
        #expect(bridge.requestedGuests == [LinuxDesktop.kde.defaultDevice])
        #expect(vm.targetState(id: "qt")?.runtimeStatus == "VERIFIED")
        #expect(vm.targetState(id: "gtk")?.sessionId == "ours")
        vm.stopDaemonStreams()
    }

    @Test("External Linux frames refresh scene and inspection once per epoch and invalidate stale pins")
    func linuxExternalRefresh() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = try makeLinuxWorkbench(bridge)
        let path = try #require(vm.sessionManifestURL?.path)
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        func frame(_ generation: UInt64, seq: UInt64 = 1) throws -> MediaFrame {
            let header = try MediaFrameHeader(codec: .png, captureKind: .sampledPreview,
                sessionHash: MediaFrameHeader.sessionHash("gnome-session"), generation: generation,
                seq: seq, ptsNs: seq, width: 1, height: 1, payloadLen: UInt32(png.count))
            return MediaFrame(header: header, payload: png)
        }
        func session(_ epoch: UInt64, error: String? = nil) -> DaemonSessionSummary {
            DaemonSessionSummary(session: "gnome-session", targetId: "gtk", platform: "linux", epoch: epoch,
                device: LinuxDesktop.gnome.defaultDevice, routeId: epoch == 1 ? "populated" : "settings",
                theme: epoch == 1 ? "light" : "dark", linuxRefreshError: error,
                manifestPath: path, viewport: epoch == 1 ? [1280, 800] : [800, 600])
        }
        bridge.suppliesLinuxInspection = true
        bridge.sessions = [session(1)]
        vm.focusTarget("gtk")
        await vm.connectAndSyncWithDaemon()
        defer { vm.stopDaemonStreams() }
        vm.ingestMediaFrame(try frame(1))
        #expect(vm.targetState(id: "gtk")?.latestObservation?.epoch == 1)
        #expect(vm.targetState(id: "gtk")?.appliedRouteID == "shared")
        #expect(vm.beginSmartPin(targetId: "gtk", normalizedX: 0.4, normalizedY: 0.6) != nil)

        bridge.sessions = [session(2)]
        vm.ingestMediaFrame(try frame(2))
        vm.ingestMediaFrame(try frame(2, seq: 2))
        vm.ingestMediaFrame(try frame(1, seq: 3))
        #expect(vm.targetState(id: "gtk")?.epoch == 2)
        #expect(vm.targetState(id: "gtk")?.latestObservation == nil)
        #expect(vm.confirmPendingPin() == nil)
        #expect(vm.beginSmartPin(targetId: "gtk", normalizedX: 0.4, normalizedY: 0.6) == nil)
        for _ in 0..<100 where vm.targetState(id: "gtk")?.auditReceipt == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let refreshed = try #require(vm.targetState(id: "gtk"))
        #expect(refreshed.frameSeq == 2 && refreshed.latestObservation?.epoch == 2)
        #expect(refreshed.appliedRouteID == "settings" && refreshed.appliedAppearance == "Dark")
        #expect(refreshed.viewport == [800, 600])
        #expect(bridge.inspectedEpochs == [1, 2])
        #expect(bridge.listSessionsCallCount == 2)
        #expect(vm.targetState(id: "qt")?.epoch == 0)

        bridge.sessions = [session(3, error: "Build failed")]
        vm.ingestMediaFrame(try frame(3))
        for _ in 0..<100 where vm.targetState(id: "gtk")?.lastError == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(vm.targetState(id: "gtk")?.lastError == "Build failed")
        #expect(vm.targetState(id: "gtk")?.statusWord == .issues)
        #expect(vm.beginSmartPin(targetId: "gtk", normalizedX: 0.4, normalizedY: 0.6) == nil)
    }

    @Test("Compare applies a shared Linux scene, theme and viewport while keeping pins on their own client")
    func linuxComparison() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = try makeLinuxWorkbench(bridge)
        vm.compareLinuxDesktops()
        #expect(vm.targetIDsForScope() == ["gtk", "qt"])
        #expect(vm.orderedRouteIDs == ["settings", "shared"])
        #expect(vm.quietTileHeader(for: "gtk").contains("GNOME"))
        #expect(vm.quietTileHeader(for: "qt").contains("KDE Plasma"))
        await vm.startTarget("gtk")
        await vm.startTarget("qt")
        #expect(bridge.requestedDevices == [LinuxDesktop.gnome.defaultDevice, LinuxDesktop.kde.defaultDevice])
        #expect(bridge.requestedBundleIDs.isEmpty)
        #expect(bridge.sessions.allSatisfy { $0.viewport == [1280, 800] })
        vm.selectedScreenId = "settings"
        vm.selectedAppearance = .dark
        vm.selectedLinuxViewport = [800, 600]
        await vm.applyScenarioToScope()
        #expect(bridge.changes.map(\.session) == ["sess-gtk-1", "sess-qt-2"])
        #expect(bridge.changes.allSatisfy { $0.route == "settings" && $0.theme == "dark" && $0.viewport == [800, 600] })

        vm.focusTarget("qt")
        vm.applyScope = .thisPlatform
        vm.selectedScreenId = "shared"
        await vm.applyScenarioToScope()
        #expect(bridge.changes.count == 3)
        #expect(bridge.changes.last?.session == "sess-qt-2")
        vm.beginSmartPin(targetId: "gtk", normalizedX: 0.1, normalizedY: 0.2)
        let pin = try #require(vm.confirmPendingPin())
        #expect(pin.targetId == "gtk" && pin.screenId == "settings")
        #expect(pin.scenario.viewport == [800, 600])
        #expect(pin.scenario.appearance == "Dark")
        #expect(pin.reproduce.contains("--id 'gtk' --route 'settings' --theme dark --width 800 --height 600"))
        #expect(vm.targetState(id: "gtk")?.epoch == 2)
        let gtk = try #require(vm.targetState(id: "gtk"))
        let qt = try #require(vm.targetState(id: "qt"))
        #expect(vm.visiblePins(for: gtk).map(\.pinId) == [pin.pinId])
        #expect(vm.visiblePins(for: qt).isEmpty)
        vm.beginSmartPin(targetId: "qt", normalizedX: 0.3, normalizedY: 0.4)
        await vm.stopTarget("qt")
        #expect(vm.confirmPendingPin() == nil)
        #expect(vm.targetState(id: "gtk")?.sessionId == "sess-gtk-1")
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

    @Test("Restart cannot launch a second session after the daemon rejects stop")
    func rejectedStop() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        await vm.startTarget("webDesktop")
        let original = try #require(vm.targetState(id: "webDesktop")?.sessionId)
        bridge.rejectStop = true
        await vm.restartTarget("webDesktop")
        #expect(bridge.stoppedSessions == [original])
        #expect(bridge.startedTargets == ["webDesktop"])
        #expect(vm.targetState(id: "webDesktop")?.sessionId == original)
        #expect(vm.targetState(id: "webDesktop")?.lastError != nil)
        #expect(vm.targetState(id: "webDesktop")?.isBusy == false)
    }

    @Test("Reopening the same manifest discards late starts without subscribing")
    func staleStart() async throws {
        let bridge = MockTargetLifecycleBridge()
        let manifest = try makeTestManifest()
        let vm = WorkbenchViewModel(manifest: manifest, daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        bridge.beforeStartReply = { [weak vm] in vm?.rebuildFromManifest(manifest) }
        await vm.startTarget("webDesktop")
        #expect(vm.targetState(id: "webDesktop")?.sessionId == nil)
        #expect(vm.targetState(id: "webDesktop")?.lastError == nil)
        #expect(bridge.subscriptions.isEmpty)
        bridge.beforeStartReply = nil
        bridge.startTargetOverride = "macosMain"
        await vm.startTarget("webDesktop")
        #expect(vm.targetState(id: "webDesktop")?.sessionId == nil)
        #expect(vm.targetState(id: "webDesktop")?.lastError != nil)
        #expect(bridge.subscriptions.isEmpty)
    }

    @Test("A confirmed new preview repairs an offline daemon badge after reconnect")
    func previewRecoversConnection() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge,
                                    userDefaults: makeIsolatedDefaults())
        vm.daemonConnected = false
        vm.daemonError = "Socket unavailable"
        await vm.startTarget("webDesktop")
        #expect(vm.daemonConnected && vm.daemonError == nil)
        #expect(vm.targetState(id: "webDesktop")?.isRunning == true)
    }

    @Test("startTarget, stopTarget, and restartTarget update session state cleanly")
    func startStopRestartLifecycle() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.capabilities = [
            .web: DaemonRuntimeCapability(status: "VERIFIED", checkedAt: "2026-12-18T22:00:00Z"),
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

    @Test("Missing, undated, malformed, quarantined and failed probes revoke prior readiness")
    func staleReadiness() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        let date = "2026-12-18T22:00:00Z"
        let invalid: [DaemonRuntimeCapability?] = [nil, .init(status: "VERIFIED"),
            .init(status: "VERIFIED", checkedAt: "invalid"),
            .init(status: "VERIFIED", quarantined: ["broken"], checkedAt: date)]
        for probe in invalid {
            bridge.capabilities[.web] = .init(status: "VERIFIED", checkedAt: date)
            await vm.refreshRuntimeCapabilities()
            #expect(vm.targetState(id: "webDesktop")?.runtimeStatus == "VERIFIED")
            bridge.capabilities[.web] = probe
            await vm.startAllReadyTargets()
            #expect(vm.targetState(id: "webDesktop")?.runtimeStatus == "UNKNOWN")
        }
        bridge.capabilities[.web] = .init(status: "VERIFIED", checkedAt: date)
        await vm.refreshRuntimeCapabilities()
        bridge.failCapabilities = true
        await vm.startAllReadyTargets()
        #expect(vm.targetState(id: "webDesktop")?.runtimeStatus == "UNKNOWN")
        #expect(bridge.startedTargets.isEmpty)
    }

    @Test("startAllReadyTargets starts only offline VERIFIED targets sequentially")
    func startAllReadyTargets() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.capabilities = [
            .web: DaemonRuntimeCapability(status: "VERIFIED", checkedAt: "2026-12-18T22:00:00Z"),
            .macos: DaemonRuntimeCapability(status: "VERIFIED", checkedAt: "2026-12-18T22:00:00Z"),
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
                epoch: 2,
                manifestPath: manifestURL.path
            ),
        ]
        bridge.capabilities = [
            .web: DaemonRuntimeCapability(status: "VERIFIED", checkedAt: "2026-12-18T22:00:00Z"),
        ]

        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        vm.loadProject(at: dir)
        await vm.connectAndSyncWithDaemon()

        let openedTarget = try #require(vm.targetState(id: "webOpened"))
        #expect(openedTarget.sessionId == "sess-opened-1")
        #expect(openedTarget.isRunning == true)
        #expect(openedTarget.runtimeStatus == "VERIFIED")
    }

    @Test("Defect 7: placePin uses a dedicated pin ticket unaffected by background inspectionTicket mutation")
    func placePinUsesDedicatedPinTicketWave1A() async throws {
        let bridge = MockTargetLifecycleBridge()
        bridge.suppliesLinuxInspection = true
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        let targetId = try #require(vm.targets.first?.id)
        let mediaTicket = UUID()
        vm.daemonConnected = true
        vm.isPinModeEnabled = true
        vm.focusTarget(targetId)
        if let idx = vm.targets.firstIndex(where: { $0.id == targetId }) {
            vm.targets[idx].bindSession("sess-pin-1")
            vm.targets[idx].epoch = 1
            vm.targets[idx].mediaTicket = mediaTicket
        }
        bridge.beforeInspectionReply = { @MainActor in
            // Simulate a background poll mutating inspectionTicket while placePin is awaiting inspect()
            if let idx = vm.targets.firstIndex(where: { $0.id == targetId }) {
                vm.targets[idx].inspectionTicket = UUID()
            }
        }
        await vm.placePin(targetId: targetId, normalizedX: 0.5, normalizedY: 0.5)
        #expect(vm.pendingPinDraft != nil)
        #expect(vm.pendingPinDraft?.targetId == targetId)
        #expect(vm.pinInspections[targetId] == nil)
    }

    @Test("P1-3: connectRealMachineRFB stops session and cancels if projectContext changes mid-connect")
    func connectRealMachineRFBCleansUpOnProjectChange() async throws {
        let bridge = MockTargetLifecycleBridge()
        let vm = WorkbenchViewModel(manifest: try makeTestManifest(), daemonClient: bridge, userDefaults: makeIsolatedDefaults())
        let otherDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-ctx-change-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: otherDir) }
        try """
        version: 1
        project:
          id: switched-proj
          name: Switched Project
        targets:
          web:
            platform: web
            app: "http://127.0.0.1:3000"
            viewport: [1280, 800]
        routes:
          main:
            title: "Main"
            web: { open: "/" }
        """.write(to: otherDir.appendingPathComponent("faber.yaml"), atomically: true, encoding: .utf8)

        bridge.beforeConnectRFBReply = { @MainActor in
            vm.loadProject(at: otherDir)
        }
        await #expect(throws: CancellationError.self) {
            try await vm.connectRealMachineRFB(host: "198.51.100.20", port: 5900, ephemeralPassword: nil)
        }
        #expect(bridge.stoppedSessions == ["rfb-1"])
        #expect(bridge.sessions.isEmpty)
        #expect(vm.targetState(id: "real-machine-198.51.100.20-5900") == nil)
    }

    @Test("ScreenSharingSheet route activates regardless of sidebar lens and importer failure ignores userCancelled")
    @MainActor
    func screenSharingRouteAndProjectImporterFailure() {
        let pluginUI = UICraftPluginUI(defaults: makeIsolatedDefaults())
        pluginUI.activeWorkspaceID = WorkbenchMode.designAtlas.rawValue
        pluginUI.handleAppRoute("screen-sharing-sheet")
        #expect(pluginUI.activeWorkspaceID == WorkbenchMode.workbench.rawValue)
        #expect(pluginUI.viewModel.sharingDestination == .machine)

        // Switching to a non-device sidebar (browser compare) leaves the hoisted sharing sheet state intact.
        pluginUI.viewModel.sharingDestination = nil
        pluginUI.activeWorkspaceID = WorkbenchMode.workbench.rawValue
        pluginUI.viewModel.activeLens = .compare
        pluginUI.viewModel.compareKind = .browsers
        #expect(pluginUI.viewModel.isBrowserCompareActive)
        pluginUI.handleAppRoute("screen-sharing-sheet")
        #expect(pluginUI.viewModel.sharingDestination == .machine)

        pluginUI.handleProjectImporterFailure(CocoaError(.userCancelled))
        #expect(pluginUI.viewModel.projectLoadError == nil)

        pluginUI.handleProjectImporterFailure(NSError(domain: "FaberTest", code: 13, userInfo: [
            NSLocalizedDescriptionKey: "Cannot read selected manifest",
        ]))
        #expect(pluginUI.viewModel.projectLoadError?.contains("Cannot read selected manifest") == true)
    }
}
