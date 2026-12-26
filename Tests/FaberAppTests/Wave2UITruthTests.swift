import AppKit
@testable import FaberApp
import FaberCore
import FaberDaemonCore
import FaberPluginHostUI
@testable import FaberIconCore
@testable import FaberPluginIconStudio
@testable import FaberPluginUICraft
@testable import FaberProtocol
import FaberRuntime
import FaberStageCore
import FaberStageUI
import Foundation
import Testing

@Suite("Wave 2 UI Truthfulness, Missing Loops & Dec 24 Holdovers")
@MainActor
struct Wave2UITruthTests {
    private static func makeTempDir(_ prefix: String = "faber-wave2") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makeDefaults() -> (UserDefaults, String) {
        let suite = "faber.test.wave2.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    private static func makeMinimalPNG(at url: URL) throws {
        let rep = NSBitmapImageRep(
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
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 8, height: 8).fill()
        NSGraphicsContext.restoreGraphicsState()
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url, options: .atomic)
    }

    private static func makeSampleManifest(id: String = "wave2-demo", name: String = "Wave2 Demo") throws -> FaberManifest {
        let yaml = """
        version: 1
        project:
          id: \(id)
          name: "\(name)"
        platforms:
          macos: { minOS: "26.0", targetOS: "26.0" }
          web: { baseline: "2026", wcag: "2.2" }
        targets:
          macos:
            platform: macos
            app: "com.example.wave2"
            posture: desktop
          web:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
        routes:
          home:
            title: "Home"
            macos: { open: "wave2://home" }
            web: { open: "/" }
        matrix:
          home-web:
            target: web
            route: home
            theme: light
        """
        return try FaberManifest.parse(yaml: yaml)
    }

    private final class SpyBridge: AppDaemonBridgeProtocol, @unchecked Sendable {
        var mediaFrames: AsyncStream<MediaFrame> { AsyncStream { $0.finish() } }
        var healthError: Error?
        var activeSessions: [DaemonSessionSummary] = []
        var snapshotCalls: [String] = []
        var restoreCalls: [String] = []
        var suspendCalls: [String] = []
        var resumeCalls: [String] = []
        var diffCalls: [(String, String)] = []
        var designRequests: [DesignRequest] = []
        var reviewV2Calls: [ReviewV2Request] = []
        var subscribeCalls: [String] = []

        func health() async throws -> DaemonHealthStatus {
            if let healthError { throw healthError }
            return DaemonHealthStatus(pid: 42, version: FaberVersion.current)
        }
        func listSessions(targetId: String?, platform: FaberPlatform?) async throws -> [DaemonSessionSummary] { activeSessions }
        func startSession(
            targetId: String, platform: FaberPlatform, manifestPath: String?, posture: FaberPosture?,
            viewport: [Int]?, baseURL: String?, bundleId: String?, device: String?
        ) async throws -> DaemonSessionSummary { fatalError("unused") }
        func stopSession(session: String) async throws -> Bool { true }
        func snapshotTarget(session: String) async throws -> Bool {
            snapshotCalls.append(session)
            return true
        }
        func restoreTarget(session: String) async throws -> Bool {
            restoreCalls.append(session)
            return true
        }
        func suspendTarget(session: String) async throws -> Bool {
            suspendCalls.append(session)
            return true
        }
        func resumeSession(session: String) async throws -> Bool {
            resumeCalls.append(session)
            return true
        }
        func runtimeCapabilities() async throws -> [FaberPlatform: DaemonRuntimeCapability] { [:] }
        func provisionTarget(platform: FaberPlatform, name: String?, dryRun: Bool) async throws -> TargetProvisionReceipt { fatalError("unused") }
        func setTargetState(
            session: String, routeId: String?, fixture: String?, theme: String?, contrast: String?,
            textScale: Double?, locale: String?, posture: FaberPosture?, viewport: [Int]?, scope: String?
        ) async throws -> [String: TargetSetSessionResult] { [:] }
        func inspect(request: InspectRequest) async throws -> InspectObservation { fatalError("unused") }
        func act(request: ActRequest) async throws -> ActReceipt { fatalError("unused") }
        func previewInput(_ request: PreviewInputRequest) async throws {}
        func runMatrix(manifestPath: String, targets: [String]?, scenarios: [String]?, routes: [String]?) async throws -> MatrixRunResult {
            MatrixRunResult(runId: "r1", cells: [])
        }
        func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult {
            diffCalls.append((beforePath, afterPath))
            return DiffRunResult(passed: false, pixelDiffRatio: 0.12, ssim: 0.88, heatmapPath: nil, sheetPath: nil)
        }
        func runAudit(targetPath: String?, session: String?, snapshot: String?, platform: FaberPlatform) async throws -> FaberProtocol.AuditReceipt {
            fatalError("unused")
        }
        func subscribeMedia(
            session: String, codecPref: String, maxFps: Int,
            disconnected: @escaping @MainActor @Sendable (String) -> Void
        ) async throws -> MediaSubscribeReceipt {
            subscribeCalls.append(session)
            return MediaSubscribeReceipt(streamToken: "tok", generation: 1)
        }
        func addPin(
            projectId: String, session: String, targetId: String, platform: FaberPlatform,
            deviceClass: PinRecord.DeviceClass, screenId: String, scenario: PinRecord.Scenario,
            nx: Double, ny: Double, node: InspectNode?, snapshot: String?, epoch: UInt64?,
            measuredRuleIds: [String], note: String?
        ) async throws -> PinRecord { fatalError("unused") }
        func listPins(projectId: String?) async throws -> [PinRecord] { [] }
        func verifyPin(pinId: String) async throws -> PinRecord? { nil }
        func resolvePin(pinId: String) async throws -> PinRecord? { nil }
        func design(_ request: DesignRequest) async throws -> DesignReceipt {
            designRequests.append(request)
            if request.op == .describe {
                return DesignReceipt(
                    op: .describe,
                    status: "ok",
                    operations: DesignOp.descriptors(for: .macDesignEnabled),
                    profile: .macDesignEnabled
                )
            }
            return DesignReceipt(
                op: .status,
                status: "ok",
                session: request.session,
                projectId: request.projectId,
                ownerId: "agent-1",
                writerId: "writer-1",
                epoch: 3,
                leaseGeneration: 2,
                currentSessionStatus: "active"
            )
        }
        func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt {
            reviewV2Calls.append(request)
            switch request.op {
            case .open:
                let pkt = ReviewPacketV2(
                    packetId: "pkt-1",
                    outputId: "out-1",
                    revisionId: "rev-1",
                    sequence: 1,
                    bladeId: "faber.doc-v1",
                    sourceRef: ReviewArtifactRef(digest: String(repeating: "a", count: 64), mediaType: "text/markdown", bytes: 42),
                    sourceTitle: "notes.md",
                    checkReceipts: []
                )
                return ReviewV2Receipt(message: "Opened", packet: pkt)
            case .packet:
                return ReviewV2Receipt(message: "OK")
            case .promoteScar:
                return ReviewV2Receipt(message: "Promoted scar (applied)")
            default:
                return ReviewV2Receipt(message: "OK")
            }
        }
        func startMediaStreamListener() {}
        func stopMediaStreamListener() {}
    }

    @Test("HealthDoctorModel reflects live project URL and running targets before doctor scan")
    func liveProjectContextPreventsFalseNoProjectOpen() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (defaults, suite) = Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let health = HealthDoctorModel(
            daemonPaths: DaemonPaths(rootURL: dir),
            initialReport: nil,
            isFixtureBacked: true,
            errorStateStore: nil
        )
        let vm = WorkbenchViewModel(
            manifest: try Self.makeSampleManifest(),
            daemonClient: SpyBridge(),
            userDefaults: defaults,
            healthModel: health,
            errorStateStore: nil
        )
        vm.projectURL = dir
        vm.targets[0].sessionId = "sess-mac-1"
        vm.syncHealthLiveContext()

        #expect(!health.checklistSummaryLine.contains("No project open"))
        #expect(health.checklistSummaryLine.contains("Project opened"))
        #expect(health.checklistSummaryLine.contains("1 live"))
        #expect(health.readinessCounts.ready == 1)
        #expect(health.toolbarLabel == "Live (1)")
    }

    @Test("needsProvisioning is suppressed for lan_ssh and verified_remote targets")
    func needsProvisioningGuardedForRemoteTargets() throws {
        var target = WorkbenchTargetState(
            id: "macos",
            platform: .macos,
            deviceClass: .desktop,
            posture: nil,
            declaredFoldablePostures: [],
            viewport: [1440, 900],
            sessionId: nil,
            epoch: 0,
            captureKind: .continuousVideo,
            statusWord: .offline,
            isApplying: false,
            isAsleep: false,
            lastGoodFrame: nil,
            fallbackImagePath: nil,
            frameGeneration: 0,
            frameSeq: 0,
            latestObservation: nil,
            contrastReport: nil,
            auditReceipt: nil,
            runtimeStatus: "UNKNOWN"
        )
        #expect(target.needsProvisioning == true)

        target.isRemoteConfigured = true
        #expect(target.needsProvisioning == false)

        target.isRemoteConfigured = false
        target.runtimeStatus = AttestationStatus.verifiedRemote.rawValue
        #expect(target.needsProvisioning == false)
    }

    @Test("MissingPlatformEra message clearly names platforms: and target key example")
    func platformEraErrorCopyIsClear() {
        let webErr = MissingPlatformEra(platform: .web).errorDescription ?? ""
        #expect(webErr.contains("platforms:"))
        #expect(webErr.contains("platforms.web.baseline"))
        let nilErr = MissingPlatformEra(platform: nil).errorDescription ?? ""
        #expect(nilErr.contains("faber.yaml"))
    }

    @Test("RunLedgerEntry coalesces consecutive identical items and formats relative timestamps")
    func runLedgerCoalescesAndFormatsTimestamps() throws {
        let (defaults, suite) = Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let vm = WorkbenchViewModel(
            manifest: try Self.makeSampleManifest(),
            daemonClient: SpyBridge(),
            userDefaults: defaults,
            errorStateStore: nil
        )
        vm.recordLedgerEntry(kind: "audit.run", verdict: "PASS", detail: "Web: 0 finding(s)")
        vm.recordLedgerEntry(kind: "audit.run", verdict: "PASS", detail: "Web: 0 finding(s)")
        vm.recordLedgerEntry(kind: "audit.run", verdict: "FAIL", detail: "Web: 1 finding(s)")

        #expect(vm.runLedger.count == 2)
        #expect(vm.runLedger[0].verdict == "FAIL")
        #expect(vm.runLedger[0].count == 1)
        #expect(vm.runLedger[1].verdict == "PASS")
        #expect(vm.runLedger[1].count == 2)

        let now = Date(timeIntervalSince1970: 1_766_700_000)
        let iso = ISO8601DateFormatter()
        #expect(HIGInspectorCard.relativeTimestamp(for: iso.string(from: now), now: now) == "just now")
        let twoMinAgo = iso.string(from: now.addingTimeInterval(-120))
        #expect(!HIGInspectorCard.relativeTimestamp(for: twoMinAgo, now: now).isEmpty)
    }

    @Test("Review baseline save writes to VisualBaselineStore and filters narrow cells")
    func reviewBaselineAndFilters() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (defaults, suite) = Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let candidatePNG = dir.appendingPathComponent("candidate.png")
        try Self.makeMinimalPNG(at: candidatePNG)

        let vm = WorkbenchViewModel(
            manifest: try Self.makeSampleManifest(),
            daemonClient: SpyBridge(),
            userDefaults: defaults,
            errorStateStore: nil
        )
        vm.baselineStoreRootURL = dir.appendingPathComponent("baselines")
        vm.reviewCells = [
            ReviewScenarioCell(
                id: "cell-web",
                targetId: "web",
                platform: .web,
                screenId: "home",
                screenTitle: "Home",
                scenarioName: "Typical",
                appearance: .light,
                beforeImagePath: nil,
                afterImagePath: candidatePNG.path,
                passed: false,
                evidenceStatus: "INCOMPARABLE",
                incomparableReason: "Missing Baseline (A)"
            ),
            ReviewScenarioCell(
                id: "cell-mac",
                targetId: "macos",
                platform: .macos,
                screenId: "settings",
                screenTitle: "Settings",
                scenarioName: "Empty",
                appearance: .dark,
                passed: false,
                evidenceStatus: "INCOMPARABLE"
            ),
        ]

        vm.reviewTargetFilter = "web"
        #expect(vm.filteredReviewCells.map(\.id) == ["cell-web"])
        vm.reviewTargetFilter = ""
        vm.reviewScenarioFilter = "Empty"
        #expect(vm.filteredReviewCells.map(\.id) == ["cell-mac"])

        let receipt = try #require(vm.saveReviewCellBaseline("cell-web"))
        #expect(receipt.ok == true)
        #expect(FileManager.default.fileExists(atPath: receipt.baseline.imagePath))
        let updated = try #require(vm.reviewCells.first { $0.id == "cell-web" })
        // Saving a baseline must never fabricate a formal A/B PASS or SSIM 1.0.
        #expect(updated.passed == false)
        #expect(updated.ssim == nil)
        #expect(updated.afterImagePath == nil)
        #expect(updated.evidenceStatus == "BASELINE_SAVED")
        #expect(updated.beforeImagePath == receipt.baseline.imagePath)

        // Distinct scenario IDs whose lossy slug collides must produce distinct baseline files.
        let cellDot = ReviewScenarioCell(
            id: "cell-dot", targetId: "web", platform: .web, screenId: "home", screenTitle: "Home",
            scenarioName: "home.empty", appearance: .light, afterImagePath: candidatePNG.path,
            passed: false, evidenceStatus: "INCOMPARABLE"
        )
        let cellFlat = ReviewScenarioCell(
            id: "cell-flat", targetId: "web", platform: .web, screenId: "home", screenTitle: "Home",
            scenarioName: "homeempty", appearance: .light, afterImagePath: candidatePNG.path,
            passed: false, evidenceStatus: "INCOMPARABLE"
        )
        let rDot = try #require(vm.saveReviewCellBaseline(cell: cellDot))
        let rFlat = try #require(vm.saveReviewCellBaseline(cell: cellFlat))
        #expect(rDot.baseline.imagePath != rFlat.baseline.imagePath)

        // Baseline-only cell (no candidate afterImagePath) must be rejected cleanly.
        let baselineOnlyID = "cell-baseline-only"
        vm.reviewCells.append(
            ReviewScenarioCell(
                id: baselineOnlyID,
                targetId: "web",
                platform: .web,
                screenId: "about",
                screenTitle: "About",
                scenarioName: "Typical",
                appearance: .light,
                beforeImagePath: receipt.baseline.imagePath,
                afterImagePath: nil,
                passed: false,
                evidenceStatus: "INCOMPARABLE"
            )
        )
        #expect(vm.saveReviewCellBaseline(baselineOnlyID) == nil)
        #expect(vm.reviewError != nil)
    }

    @Test("UniversalReviewModel promoteScar sends apply=true and persists sourcePathsByOutputId")
    func universalReviewPromoteScarAndPersistence() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("source-paths.json")
        let bridge = SpyBridge()

        let model1 = UniversalReviewModel(
            transport: bridge,
            projectRootURL: dir,
            sourcePathsStoreURL: storeURL,
            errorStateStore: nil
        )
        let modelConcurrent = UniversalReviewModel(
            transport: bridge,
            projectRootURL: dir,
            sourcePathsStoreURL: storeURL,
            errorStateStore: nil
        )
        await model1.openArtifact(at: dir.appendingPathComponent("notes.md"))
        #expect(model1.sourcePathsByOutputId["out-1"] == dir.appendingPathComponent("notes.md").path)

        // Concurrent save from a second pre-initialized instance must merge rather than wipe out-1.
        await modelConcurrent.openArtifact(at: dir.appendingPathComponent("other.md"))
        #expect(modelConcurrent.sourcePathsByOutputId["out-1"] == dir.appendingPathComponent("other.md").path)

        await model1.promoteScar()
        let scarReq = try #require(bridge.reviewV2Calls.first { $0.op == .promoteScar })
        #expect(scarReq.apply == true)

        // Simulate restart: new model reads persisted sourcePathsByOutputId.
        let model2 = UniversalReviewModel(
            transport: bridge,
            projectRootURL: dir,
            sourcePathsStoreURL: storeURL,
            errorStateStore: nil
        )
        #expect(model2.sourcePathsByOutputId["out-1"] == dir.appendingPathComponent("other.md").path)
    }

    @Test("hostWindowOptIn is never sticky across launches and revertToIsolatedVM cleans legacy config")
    func nonStickyHostWindowOptIn() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let machinesURL = dir.appendingPathComponent("machines.json")

        let legacy = try MachinesRegistry.usePlatformMode(
            platform: .macos,
            mode: .hostWindowOptIn,
            at: machinesURL
        )

        let model = HealthDoctorModel(
            daemonPaths: DaemonPaths(rootURL: dir),
            machinesConfigURL: machinesURL,
            initialMachines: legacy.document,
            allowHostWindow: false,
            isFixtureBacked: true,
            errorStateStore: nil
        )
        #expect(model.allowHostWindow == false)
        #expect(model.hasPersistedHostWindowMode == true)

        model.reloadMachines()
        #expect(model.allowHostWindow == false)

        model.revertToIsolatedVM()
        #expect(model.allowHostWindow == false)
        #expect(model.hasPersistedHostWindowMode == false)

        model.setPlatformMode(.macos, mode: .hostWindowOptIn)
        #expect(model.allowHostWindow == true)
        let persisted = try MachinesRegistry.load(from: machinesURL)
        #expect(persisted.document.platformConfig(for: .macos).activeMode == .localVM)
    }

    @Test("FaberProjectCLIClient inspects project in-process without shelling out")
    func inProcessProjectInspection() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try "{}".write(to: dir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)

        let report = try FaberProjectCLIClient.runProject(
            repoPath: dir.path,
            repair: false,
            daemonPaths: DaemonPaths(rootURL: dir.appendingPathComponent("daemon"))
        )
        #expect(report.repoPath == dir.standardizedFileURL.path)
        #expect(report.exists == false)
        #expect(report.hasChanges == true)
        #expect(report.proposedYaml.contains("version: 1"))
    }

    @Test("Idle daemon health check leaves daemonError nil when daemon is stopped")
    func idleLaunchDoesNotSetDaemonError() async throws {
        let (defaults, suite) = Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let bridge = SpyBridge()
        bridge.healthError = DaemonClientError.daemonUnavailable(socketPath: "/tmp/none.sock", reason: "offline")
        let vm = WorkbenchViewModel(
            manifest: try Self.makeSampleManifest(),
            daemonClient: bridge,
            userDefaults: defaults,
            errorStateStore: nil
        )
        await vm.checkLocalDaemonHealthIfIdle()
        #expect(vm.daemonConnected == false)
        #expect(vm.daemonError == nil)
    }

    @Test("Target lifecycle checkpoints, PNG diff, and Design Contract v1 viewer wire to bridge")
    func lifecycleDiffAndDesignContractWiring() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (defaults, suite) = Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let beforePNG = dir.appendingPathComponent("a.png")
        let afterPNG = dir.appendingPathComponent("b.png")
        try Self.makeMinimalPNG(at: beforePNG)
        try Self.makeMinimalPNG(at: afterPNG)

        let bridge = SpyBridge()
        bridge.activeSessions = [
            DaemonSessionSummary(
                session: "sess-mac",
                targetId: "macos",
                platform: "macos",
                posture: .desktop,
                status: "live",
                captureKind: .continuousVideo,
                epoch: 1
            ),
        ]
        let vm = WorkbenchViewModel(
            manifest: try Self.makeSampleManifest(),
            daemonClient: bridge,
            userDefaults: defaults,
            errorStateStore: nil
        )
        let macIdx = try #require(vm.targets.firstIndex(where: { $0.id == "macos" }))
        vm.targets[macIdx].sessionId = "sess-mac"
        vm.targets[macIdx].mediaTicket = UUID()

        await vm.snapshotTarget("macos")
        await vm.restoreTarget("macos")
        await vm.suspendTarget("macos")
        #expect(vm.targets[macIdx].isAsleep == true)

        // Refreshing a suspended session from daemon must keep isAsleep == true so Resume stays enabled.
        bridge.activeSessions = [
            DaemonSessionSummary(
                session: "sess-mac",
                targetId: "macos",
                platform: "macos",
                posture: .desktop,
                status: "suspended",
                captureKind: .continuousVideo,
                epoch: 2
            ),
        ]
        _ = await vm.refreshSessionsFromDaemon(preservingErrors: true)
        #expect(vm.targets[macIdx].isAsleep == true)

        bridge.activeSessions = [
            DaemonSessionSummary(
                session: "sess-mac",
                targetId: "macos",
                platform: "macos",
                posture: .desktop,
                status: "live",
                captureKind: .continuousVideo,
                epoch: 2
            ),
        ]
        await vm.resumeTarget("macos")
        #expect(vm.targets[macIdx].isAsleep == false)
        #expect(bridge.subscribeCalls.contains("sess-mac"))

        #expect(bridge.snapshotCalls == ["sess-mac"])
        #expect(bridge.restoreCalls == ["sess-mac"])
        #expect(bridge.suspendCalls == ["sess-mac"])
        #expect(bridge.resumeCalls == ["sess-mac"])

        await vm.compareTwoPNGs(beforeURL: beforePNG, afterURL: afterPNG)
        #expect(bridge.diffCalls.count == 1)
        let diffBefore = bridge.diffCalls[0].0
        let diffAfter = bridge.diffCalls[0].1
        #expect(diffBefore != beforePNG.path)
        #expect(diffAfter != afterPNG.path)
        #expect(FileManager.default.fileExists(atPath: diffBefore))
        #expect(FileManager.default.fileExists(atPath: diffAfter))
        #expect(vm.activeDiffState?.cell.beforeImagePath == diffBefore)
        #expect(vm.activeDiffState?.cell.afterImagePath == diffAfter)
        #expect(vm.activeDiffState?.cell.passed == false)
        #expect(vm.activeDiffState?.cell.ssim == 0.88)
        #expect(vm.reviewKeepsDiffInline == true)

        // Mutating/deleting the external source files must not affect the immutable snapshot.
        try FileManager.default.removeItem(at: beforePNG)
        try FileManager.default.removeItem(at: afterPNG)
        #expect(FileManager.default.fileExists(atPath: diffBefore))
        #expect(FileManager.default.fileExists(atPath: diffAfter))

        await vm.refreshDesignContractStatus()
        #expect(bridge.designRequests.map(\.op) == [.describe, .status])
        #expect(bridge.designRequests[1].session == nil)
        #expect(bridge.designRequests[1].projectId == "wave2-demo")
        #expect(vm.designDescribeReceipt?.profile == .macDesignEnabled)
        #expect(vm.designStatusReceipt?.ownerId == "agent-1")
    }

    @Test("GUI errors mirror into LiveWallStateStore without clobbering CLI errors")
    func guiErrorsMirrorSafely() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wallURL = dir.appendingPathComponent("live-wall-state.json")
        let store = LiveWallStateStore(fileURL: wallURL)
        let (defaults, suite) = Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let health = HealthDoctorModel(
            daemonPaths: DaemonPaths(rootURL: dir),
            isFixtureBacked: true,
            errorStateStore: store
        )
        let vm = WorkbenchViewModel(
            manifest: try Self.makeSampleManifest(),
            daemonClient: SpyBridge(),
            userDefaults: defaults,
            healthModel: health,
            errorStateStore: store
        )
        let review = UniversalReviewModel(
            transport: SpyBridge(),
            sourcePathsStoreURL: dir.appendingPathComponent("src.json"),
            errorStateStore: LocalGUIErrorMirror(store: store)
        )

        vm.daemonError = "Daemon socket lost"
        #expect(store.loadIfExists()?.lastBannerError?.source == "gui")
        #expect(store.loadIfExists()?.lastBannerError?.action == "workbench.daemonError")

        vm.projectLoadError = "Broken YAML"
        #expect(store.loadIfExists()?.lastBannerError?.action == "workbench.projectLoadError")

        health.errorMessage = "Probe failed"
        #expect(store.loadIfExists()?.lastBannerError?.action == "health-doctor.error")

        review.lastError = "Artifact unavailable"
        #expect(store.loadIfExists()?.lastBannerError?.action == "universal-review.error")

        // Clearing the newest GUI error must restore the previous unresolved GUI error.
        review.lastError = nil
        #expect(store.loadIfExists()?.lastBannerError?.source == "gui")
        #expect(store.loadIfExists()?.lastBannerError?.action == "health-doctor.error")

        // Clearing an unrelated CLI error must not be clobbered.
        _ = try store.update { state in
            state.recordError(platform: nil, source: "cli", action: "matrix", message: "CLI fail", updateFrameError: false)
        }
        vm.daemonError = nil
        #expect(store.loadIfExists()?.lastBannerError?.source == "cli")
        #expect(store.loadIfExists()?.lastBannerError?.message == "CLI fail")
    }

    @Test("Stage exports real SwiftUI file, opens mock JSON, and removes duplicate Cmd-6")
    func stageExportOpenAndShortcut() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = StageStudioViewModel()
        let exportURL = dir.appendingPathComponent("ExportedView.swift")
        try vm.exportSwiftUIToFile(exportURL)
        let written = try String(contentsOf: exportURL, encoding: .utf8)
        #expect(written.contains("SwiftUI"))

        let plugin = StageStudioPluginUI(viewModel: vm)
        let host = FaberPluginHostActions(
            projectDisplayName: { "" },
            projectURL: { nil },
            primaryBundleIdentifier: { nil },
            canReplaceReview: { true },
            openProjectImporter: {},
            activateHostLens: { _ in },
            switchToWorkbenchMode: {}
        )
        let items = plugin.makeCommandSections(host: host).flatMap(\.items)
        let openItem = try #require(items.first { $0.id == "stage.open-lens" })
        #expect(openItem.shortcutKey == nil)
    }

    @Test("Icon Studio shortcuts are strictly scoped to the Icon lens")
    func iconStudioShortcutsScoped() {
        let plugin = IconStudioPluginUI(fixtureMode: true)
        let scopedIDs: Set<String> = [
            "icon.import-foreground",
            "icon.sample-background",
            "icon.export-all",
            "icon.compare",
            "icon.keyline-grid",
        ]

        let outsideHost = FaberPluginHostActions(
            projectDisplayName: { "Demo" },
            projectURL: { nil },
            primaryBundleIdentifier: { nil },
            canReplaceReview: { true },
            openProjectImporter: {},
            activateHostLens: { _ in },
            switchToWorkbenchMode: {},
            activeLensID: { "focus" }
        )
        let outsideItems = plugin.makeCommandSections(host: outsideHost)
            .flatMap(\.items)
            .filter { scopedIDs.contains($0.id) }
        #expect(outsideItems.count == 5)
        #expect(outsideItems.allSatisfy { $0.isDisabled && $0.shortcutKey == nil })

        // Switching to Design Atlas while activeLensID still remembers "icon" must also disable Icon shortcuts.
        let atlasHost = FaberPluginHostActions(
            projectDisplayName: { "Demo" },
            projectURL: { nil },
            primaryBundleIdentifier: { nil },
            canReplaceReview: { true },
            openProjectImporter: {},
            activateHostLens: { _ in },
            switchToWorkbenchMode: {},
            activeLensID: { IconStudioPlugin.lensID },
            activeWorkspaceID: { "designAtlas" }
        )
        let atlasItems = plugin.makeCommandSections(host: atlasHost)
            .flatMap(\.items)
            .filter { scopedIDs.contains($0.id) }
        #expect(atlasItems.count == 5)
        #expect(atlasItems.allSatisfy { $0.isDisabled && $0.shortcutKey == nil })

        let iconHost = FaberPluginHostActions(
            projectDisplayName: { "Demo" },
            projectURL: { nil },
            primaryBundleIdentifier: { nil },
            canReplaceReview: { true },
            openProjectImporter: {},
            activateHostLens: { _ in },
            switchToWorkbenchMode: {},
            activeLensID: { IconStudioPlugin.lensID },
            activeWorkspaceID: { "workbench" }
        )
        let iconItems = plugin.makeCommandSections(host: iconHost)
            .flatMap(\.items)
            .filter { scopedIDs.contains($0.id) }
        #expect(iconItems.count == 5)
        #expect(iconItems.allSatisfy { !$0.isDisabled && $0.shortcutKey != nil })
    }
}
