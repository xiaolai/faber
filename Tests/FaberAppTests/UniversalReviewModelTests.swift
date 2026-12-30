import FaberProtocol
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

private final class MockReviewV2Bridge: AppDaemonBridgeProtocol, @unchecked Sendable {
    var mediaFrames: AsyncStream<MediaFrame> { AsyncStream { $0.finish() } }
    var handler: (ReviewV2Request) -> ReviewV2Receipt
    var asyncHandler: ((ReviewV2Request) async -> ReviewV2Receipt)?
    var artifactDataByDigest: [String: Data] = [:]
    var calls: [ReviewV2Request] = []

    init(handler: @escaping (ReviewV2Request) -> ReviewV2Receipt) {
        self.handler = handler
    }

    func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt {
        calls.append(request)
        if let asyncHandler {
            return await asyncHandler(request)
        }
        return handler(request)
    }

    func fetchArtifactData(digest: String) async throws -> Data? {
        artifactDataByDigest[digest]
    }

    func health() async throws -> DaemonHealthStatus { fatalError("unused") }
    func listSessions(targetId: String?, platform: FaberPlatform?) async throws -> [DaemonSessionSummary] { [] }
    func startSession(
        targetId: String,
        platform: FaberPlatform,
        manifestPath: String?,
        posture: FaberPosture?,
        viewport: [Int]?,
        baseURL: String?,
        bundleId: String?,
        device: String?
    ) async throws -> DaemonSessionSummary { fatalError("unused") }
    func stopSession(session: String) async throws -> Bool { true }
    func resumeSession(session: String) async throws -> Bool { true }
    func runtimeCapabilities() async throws -> [FaberPlatform: DaemonRuntimeCapability] { [:] }
    func provisionTarget(platform: FaberPlatform, name: String?, dryRun: Bool) async throws -> TargetProvisionReceipt { fatalError("unused") }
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
    ) async throws -> [String: TargetSetSessionResult] { [:] }
    func inspect(request: InspectRequest) async throws -> InspectObservation { fatalError("unused") }
    func act(request: ActRequest) async throws -> ActReceipt { fatalError("unused") }
    func previewInput(_ request: PreviewInputRequest) async throws {}
    func runMatrix(manifestPath: String, targets: [String]?, scenarios: [String]?, routes: [String]?) async throws -> MatrixRunResult { fatalError("unused") }
    func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult { fatalError("unused") }
    func runAudit(targetPath: String?, session: String?, snapshot: String?, platform: FaberPlatform) async throws -> FaberProtocol.AuditReceipt { fatalError("unused") }
    func subscribeMedia(
        session: String,
        codecPref: String,
        maxFps: Int,
        disconnected: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> MediaSubscribeReceipt { fatalError("unused") }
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
    ) async throws -> PinRecord { fatalError("unused") }
    func listPins(projectId: String?) async throws -> [PinRecord] { [] }
    func verifyPin(pinId: String) async throws -> PinRecord? { nil }
    func resolvePin(pinId: String) async throws -> PinRecord? { nil }
    func startMediaStreamListener() {}
    func stopMediaStreamListener() {}
}

@Suite("UniversalReviewModel live ReviewV2 wiring")
struct UniversalReviewModelTests {
    @MainActor
    @Test("Starts honestly empty with zero hardcoded samples and lists real blades")
    func emptyStateIsHonest() async {
        let docBlade = BladeManifestV1(
            id: "faber.doc-v1",
            version: "1.0.0",
            displayName: "Document",
            transport: .init(kind: "stdio-jsonrpc", command: ["python3", "blade.py"]),
            match: .init(extensions: [".md"], priority: 100),
            anchorSchemes: ["doc.v1"],
            capabilities: .init(inspect: true, edit: true, scar: true, stream: false),
            quotaPolicy: .init(maxArtifactBytes: 4096, maxFolderBytes: 8192),
            permissions: .init(fs: "read-packet-only", network: false, exec: false),
            uiTier: .tier0IR
        )
        let bridge = MockReviewV2Bridge { req in
            switch req.op {
            case .blades: return ReviewV2Receipt(blades: [docBlade])
            case .list: return ReviewV2Receipt(packets: [])
            default: return .failure("unexpected", "Unexpected op \(req.op.rawValue)")
            }
        }
        let model = UniversalReviewModel(transport: bridge)
        await model.refreshAll()
        #expect(model.engineSource == .daemon)
        #expect(model.packets.isEmpty)
        #expect(model.activePacket == nil)
        #expect(model.blades.map(\.id) == ["faber.doc-v1"])
    }

    @MainActor
    @Test("Opens real artifact, loads live IR & anchors, pins note, and records decision")
    func liveArtifactLifecycle() async {
        let pkt = ReviewPacketV2(
            packetId: "pkt_live_1",
            outputId: "out_live_1",
            revisionId: "rev_1_deadbeef",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: String(repeating: "a", count: 64), mediaType: "text/markdown", bytes: 42),
            sourceTitle: "notes.md",
            checkReceipts: [ReviewCheckReceiptV2(source: "faber.doc-v1", status: .pass, blocking: 0, advisory: 0, digest: String(repeating: "b", count: 64))]
        )
        let view = ReviewViewIR(
            bladeId: "faber.doc-v1",
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            surface: "document",
            compareMode: "structural",
            title: "notes.md",
            items: [["kind": .string("heading"), "text": .string("Live Heading"), "anchor": .string("doc.v1:sec-1#aa")]],
            overlays: []
        )
        let anchor = ReviewAnchorRecord(
            anchorId: "anc_1",
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            scheme: "doc.v1",
            uri: "doc.v1:sec-1#aa",
            note: "Verify claim"
        )
        var savedAnchors: [ReviewAnchorRecord] = []
        let bridge = MockReviewV2Bridge { req in
            switch req.op {
            case .blades:
                return ReviewV2Receipt(blades: [])
            case .open:
                return ReviewV2Receipt(message: "Opened notes.md", packet: pkt, view: view)
            case .packet:
                return ReviewV2Receipt(packet: pkt, view: view, anchors: savedAnchors)
            case .mark:
                savedAnchors = [anchor]
                let chip = MochieAnchorChip(packetId: pkt.packetId, revisionId: pkt.revisionId, bladeId: pkt.bladeId, anchor: anchor.uri, excerpt: anchor.note)
                return ReviewV2Receipt(message: "Pinned", packet: pkt, anchors: [anchor], anchorChip: chip)
            case .approve:
                return ReviewV2Receipt(message: "Approved", packet: pkt)
            default:
                return ReviewV2Receipt(packets: [pkt])
            }
        }
        let model = UniversalReviewModel(transport: bridge)
        await model.openArtifact(at: URL(fileURLWithPath: "/tmp/notes.md"))
        #expect(model.packets.count == 1)
        #expect(model.activeView?.title == "notes.md")

        model.selectedAnchor = "doc.v1:sec-1#aa"
        model.composerNote = "Verify claim"
        await model.pinNote()
        #expect(model.anchors.count == 1)
        #expect(model.lastChipJSON?.contains("doc.v1:sec-1#aa") == true)

        await model.recordDecision(.approve)
        #expect(model.statusBanner == "Approved")
        #expect(bridge.calls.map(\.op) == [.open, .packet, .attention, .mark, .packet, .attention, .approve, .packet, .attention])
    }

    @MainActor
    @Test("Connected daemon reporting 0 blades falls back gracefully to local bundled blades with honest notice")
    func staleDaemonZeroBladesFallsBackToLocal() async {
        let bundledDoc = BladeManifestV1(
            id: "faber.doc-v1",
            version: "1.0.0",
            displayName: "Document",
            transport: .init(kind: "stdio-jsonrpc", command: ["python3", "blade.py"]),
            match: .init(extensions: [".md"], priority: 100),
            anchorSchemes: ["doc.v1"],
            capabilities: .init(inspect: true, edit: true, scar: true, stream: false),
            quotaPolicy: .init(maxArtifactBytes: 4096, maxFolderBytes: 8192),
            permissions: .init(fs: "read-packet-only", network: false, exec: false),
            uiTier: .tier0IR
        )
        let staleBridge = MockReviewV2Bridge { req in
            switch req.op {
            case .blades: return ReviewV2Receipt(blades: [])
            case .list: return ReviewV2Receipt(packets: [])
            default: return .failure("unexpected", "Unexpected op \(req.op.rawValue)")
            }
        }
        let model = UniversalReviewModel(
            transport: staleBridge,
            localBladesFallbackProvider: { _ in [bundledDoc] }
        )
        await model.refreshAll()
        #expect(model.engineSource == .daemon)
        #expect(model.blades.map(\.id) == ["faber.doc-v1"])
        #expect(model.daemonBladesFallbackNotice == "Daemon reports 0 blades — showing local bundled blades.")
    }

    @MainActor
    @Test("Declarative inspectorSchema supports all 8 kinds, flags unknown kind, and stages editable params dry-run only")
    func inspectorSchemaAllEightKindsAndUnknown() {
        let fields: [BladeInspectorField] = [
            .init(key: "titleText", label: "Title", kind: "text", readOnly: false),
            .init(key: "scale", label: "Scale", kind: "number", readOnly: false, min: 0.2, max: 1.5),
            .init(key: "enabled", label: "Enabled", kind: "boolean", readOnly: false),
            .init(key: "mode", label: "Mode", kind: "enum", readOnly: false, options: ["light", "dark"]),
            .init(key: "tint", label: "Tint", kind: "color", readOnly: false),
            .init(key: "status", label: "Status", kind: "badge", readOnly: true),
            .init(key: "anchor", label: "Anchor", kind: "anchor", readOnly: true),
            .init(key: "path", label: "Path", kind: "path", readOnly: true),
            .init(key: "weird", label: "Weird", kind: "matrix3d", readOnly: false),
        ]
        let bridge = MockReviewV2Bridge { _ in ReviewV2Receipt(packets: []) }
        let model = UniversalReviewModel(transport: bridge)

        for field in fields.dropLast() {
            #expect(model.inspectorFieldDiagnostic(for: field) == nil)
        }
        #expect(model.inspectorFieldDiagnostic(for: fields.last!) == "Unsupported field kind: matrix3d")

        #expect(model.stageInspectorValue(.number(99.0), for: fields[1]) == nil)
        #expect(model.stagedPatchParams["scale"] == .number(1.5))
        #expect(model.stageInspectorValue(.string("dark"), for: fields[3]) == nil)
        #expect(model.stagedPatchParams["mode"] == .string("dark"))
        #expect(model.stageInspectorValue(.string("nope"), for: fields[5]) != nil)
        #expect(model.stageInspectorValue(.string("nope"), for: fields.last!) == "Unsupported field kind: matrix3d")
    }

    @MainActor
    @Test("Declarative actions honor dryRunDefault and destructive confirmation alert")
    func declarativeActionsDryRunAndDestructive() async {
        let pkt = ReviewPacketV2(
            packetId: "pkt_act_1",
            outputId: "out_act_1",
            revisionId: "rev_1",
            sequence: 1,
            bladeId: "acme.custom",
            sourceRef: ReviewArtifactRef(digest: String(repeating: "c", count: 64), mediaType: "text/plain", bytes: 10),
            sourceTitle: "demo.txt"
        )
        let previewPatch = ReviewPatchRecord(
            patchId: "ptc_1",
            outputId: pkt.outputId,
            baseRevisionId: pkt.revisionId,
            baseDigest: pkt.sourceRef.digest,
            anchorUri: "ext:acme.custom:root",
            opName: "nudge",
            dryRun: true,
            committed: false,
            mutatedSource: false,
            previewSummary: "Preview ready"
        )
        let bridge = MockReviewV2Bridge { req in
            switch req.op {
            case .open: return ReviewV2Receipt(packet: pkt)
            case .patchPreview: return ReviewV2Receipt(packet: pkt, patch: previewPatch)
            default: return ReviewV2Receipt(packet: pkt)
            }
        }
        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("wavec-action-\(UUID().uuidString).txt")
        let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("wavec-action-store-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: storeURL) }
        let model = UniversalReviewModel(transport: bridge, sourcePathsStoreURL: storeURL)
        await model.openArtifact(at: tmpFile)
        bridge.calls.removeAll()

        let editAction = BladeActionDescriptor(id: "acme.custom.nudge", label: "Nudge", hook: "edit", dryRunDefault: true, destructive: false)
        await model.triggerAction(editAction)
        let firstCall = bridge.calls.first
        #expect(firstCall?.op == .patchPreview)
        #expect(firstCall?.dryRun == true)
        #expect(firstCall?.confirm == false)
        #expect(model.showPatchSheet == true)

        bridge.calls.removeAll()
        let destructiveAction = BladeActionDescriptor(id: "acme.custom.purge", label: "Purge", hook: "edit", dryRunDefault: true, destructive: true)
        await model.triggerAction(destructiveAction)
        #expect(model.showDestructiveConfirmAlert == true)
        #expect(bridge.calls.isEmpty)

        await model.confirmDestructiveAction()
        #expect(model.showDestructiveConfirmAlert == false)
        #expect(bridge.calls.first?.op == .patchPreview)
        #expect(bridge.calls.first?.dryRun == true)
        #expect(bridge.calls.first?.confirm == false)
    }

    @MainActor
    @Test("Image surface fetches verified CAS bytes (never title path), parses overlays, and filters findings[]")
    func imageSurfaceCASAndFindingsFiltering() async {
        // Minimal valid 1x1 PNG bytes.
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let pngData = Data(base64Encoded: pngBase64)!
        let digest = String(repeating: "d", count: 64)
        let pkt = ReviewPacketV2(
            packetId: "pkt_img_1",
            outputId: "out_img_1",
            revisionId: "rev_1",
            sequence: 1,
            bladeId: "faber.ui-visual",
            sourceRef: ReviewArtifactRef(digest: digest, mediaType: "image/png", bytes: pngData.count),
            sourceTitle: "/nonexistent/should-never-open.png",
            checkReceipts: [
                ReviewCheckReceiptV2(
                    source: "faber.ui-visual",
                    status: .fail,
                    blocking: 1,
                    advisory: 1,
                    digest: digest,
                    findings: [
                        ReviewFindingV2(id: "UI-1", severity: "blocking", ruleId: "UI-TINY", message: "Too small", anchor: "ui:host:frame@0.1,0.2,0.5,0.4"),
                        ReviewFindingV2(id: "UI-2", severity: "advisory", ruleId: "UI-DRIFT", message: "Minor drift", anchor: "ui:host:frame@0.0,0.0,1.0,1.0"),
                    ],
                    truncated: true
                ),
            ]
        )
        let view = ReviewViewIR(
            bladeId: "faber.ui-visual",
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            surface: "image",
            compareMode: "side-by-side",
            title: "/nonexistent/should-never-open.png",
            items: [["kind": .string("image"), "digest": .string(digest)]],
            overlays: [
                ReviewViewOverlay(id: "ov1", anchor: "ui:host:frame@0.1,0.2,0.5,0.4", label: "Box", severity: "blocking"),
            ]
        )
        let bridge = MockReviewV2Bridge { req in
            switch req.op {
            case .blades: return ReviewV2Receipt(blades: [])
            case .list: return ReviewV2Receipt(packets: [pkt])
            case .packet: return ReviewV2Receipt(packet: pkt, view: view)
            default: return ReviewV2Receipt(packet: pkt)
            }
        }
        bridge.artifactDataByDigest[digest] = pngData
        let model = UniversalReviewModel(transport: bridge)
        await model.refreshAll()

        #expect(model.imageState == .loaded(digest: digest, width: 1, height: 1, data: pngData))
        let rect = UniversalReviewModel.parseNormalizedRect(fromAnchor: "ui:host:frame@0.1,0.2,0.5,0.4")
        #expect(rect != nil)
        #expect(abs((rect?.origin.x ?? 0) - 0.1) < 0.0001)
        #expect(abs((rect?.size.height ?? 0) - 0.4) < 0.0001)

        #expect(model.allFindings(for: pkt).count == 2)
        #expect(model.findingsTruncated(for: pkt) == true)
        model.findingsSeverityFilter = "blocking"
        #expect(model.filteredFindings(for: pkt).map(\.id) == ["UI-1"])
        model.findingsSeverityFilter = "advisory"
        #expect(model.filteredFindings(for: pkt).map(\.id) == ["UI-2"])
    }

    @MainActor
    @Test("Numeric bounds, huge/non-finite numbers, and frozen preview commit snapshot prevent crashes & drift")
    func p0SafetyGuardsForNumbersSlidersAndFrozenCommit() async {
        // 1. Huge & non-finite numbers never trap in jsonDouble or formatNumber.
        #expect(UniversalReviewModel.jsonDouble(.string("inf")) == nil)
        #expect(UniversalReviewModel.jsonDouble(.string("nan")) == nil)
        #expect(UniversalReviewView.formatNumber(1e20, unit: nil) != "—")
        #expect(UniversalReviewView.formatNumber(.infinity, unit: nil) == "—")

        // 2. Optional/reversed numeric bounds never trap in slider range construction.
        #expect(UniversalReviewModel.safeSliderRange(min: nil, max: -1, current: nil) == nil)
        #expect(UniversalReviewModel.safeSliderRange(min: nil, max: -1, current: -5) == (-5.0)...(-1.0))
        #expect(UniversalReviewModel.safeSliderRange(min: 10, max: 2, current: 5) == nil)
        let badField = BladeInspectorField(key: "k", label: "K", kind: "number", readOnly: false, min: 10, max: 2)
        let bridge = MockReviewV2Bridge { _ in ReviewV2Receipt(packets: []) }
        let model = UniversalReviewModel(transport: bridge)
        #expect(model.inspectorFieldDiagnostic(for: badField) != nil)

        // 3. Editing stagedPatchParams after preview does NOT alter frozen CAS commit snapshot or operationId.
        let pkt = ReviewPacketV2(
            packetId: "pkt_frz",
            outputId: "out_frz",
            revisionId: "rev_1",
            sequence: 1,
            bladeId: "acme.custom",
            sourceRef: ReviewArtifactRef(digest: String(repeating: "e", count: 64), mediaType: "text/plain", bytes: 10),
            sourceTitle: "freeze.txt"
        )
        let preview = ReviewPatchRecord(
            patchId: "ptc_frz",
            outputId: pkt.outputId,
            baseRevisionId: pkt.revisionId,
            baseDigest: pkt.sourceRef.digest,
            anchorUri: "ext:acme.custom:root",
            opName: "edit",
            dryRun: true,
            committed: false,
            mutatedSource: false,
            previewSummary: "Frozen"
        )
        var failCommitOnce = true
        let frzBridge = MockReviewV2Bridge { req in
            switch req.op {
            case .open: return ReviewV2Receipt(packet: pkt)
            case .patchPreview: return ReviewV2Receipt(packet: pkt, patch: preview)
            case .patch:
                if failCommitOnce {
                    failCommitOnce = false
                    return .failure("retryable", "Simulated transient failure")
                }
                return ReviewV2Receipt(packet: pkt, patch: preview)
            default: return ReviewV2Receipt(packet: pkt)
            }
        }
        let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("frz-store-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: storeURL) }
        let frzModel = UniversalReviewModel(transport: frzBridge, sourcePathsStoreURL: storeURL)
        await frzModel.openArtifact(at: FileManager.default.temporaryDirectory.appendingPathComponent("freeze.txt"))
        frzModel.stagedPatchParams = ["scale": .number(0.8)]
        await frzModel.previewPatch(patchOp: "setScale", extraParams: ["layerName": .string("fg")])
        // Mutate staged params after preview; commit must still send frozen preview snapshot!
        frzModel.stagedPatchParams = ["scale": .number(9.9)]
        frzBridge.calls.removeAll()
        await frzModel.commitPendingPatch()
        let attempt1 = frzBridge.calls.first
        #expect(attempt1?.op == .patch)
        #expect(attempt1?.patchParams?["scale"] == .number(0.8))
        #expect(attempt1?.patchParams?["layerName"] == .string("fg"))
        let opId1 = attempt1?.operationId
        #expect(opId1?.isEmpty == false)
        // Retry must reuse identical operationId & frozen params.
        await frzModel.commitPendingPatch()
        let attempt2 = frzBridge.calls.dropFirst().first
        #expect(attempt2?.operationId == opId1)
        #expect(attempt2?.patchParams?["scale"] == .number(0.8))
    }

    @MainActor
    @Test("Wave F1 P0: inspect/render/match actions pass actionHook/actionId and image overlay mapping handles letterboxing & Retina 1:1")
    func readOnlyActionDispatchAndFittedOverlayGeometry() async throws {
        let pkt = ReviewPacketV2(
            packetId: "pkt_f1",
            outputId: "out_f1",
            revisionId: "rev_1",
            sequence: 1,
            bladeId: "faber.ui-visual",
            sourceRef: ReviewArtifactRef(digest: String(repeating: "a", count: 64), mediaType: "image/png", bytes: 12),
            sourceTitle: "capture.png"
        )
        let initialView = ReviewViewIR(
            bladeId: "faber.ui-visual",
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            surface: "image",
            compareMode: "side-by-side",
            title: "capture.png",
            subtitle: "initial-cached-view",
            items: []
        )
        let updatedView = ReviewViewIR(
            bladeId: "faber.ui-visual",
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            surface: "image",
            compareMode: "side-by-side",
            title: "capture.png",
            subtitle: "live-render-ok",
            items: []
        )
        let bridge = MockReviewV2Bridge { req in
            switch req.op {
            case .open:
                return ReviewV2Receipt(packet: pkt, view: initialView)
            case .packet where req.actionHook == "inspect":
                return ReviewV2Receipt(message: "Inspected via ui.inspect: PASS (0 blocking, 0 advisory).", packet: pkt)
            case .packet where req.actionHook == "render":
                return ReviewV2Receipt(message: "Re-rendered 'capture.png' via ui.compare.", packet: pkt, view: updatedView)
            case .packet where req.actionHook == "match":
                return .failure("gap", "No unique trusted blade matched.")
            default:
                return ReviewV2Receipt(packet: pkt, view: initialView)
            }
        }
        let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("f1-store-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: storeURL) }
        let model = UniversalReviewModel(transport: bridge, sourcePathsStoreURL: storeURL)
        await model.openArtifact(at: FileManager.default.temporaryDirectory.appendingPathComponent("capture.png"))
        bridge.calls.removeAll()
        #expect(model.activeView?.subtitle == "initial-cached-view")

        await model.triggerAction(BladeActionDescriptor(id: "ui.inspect", label: "Inspect", hook: "inspect"))
        #expect(bridge.calls.last?.actionHook == "inspect")
        #expect(bridge.calls.last?.actionId == "ui.inspect")
        #expect(model.statusIsError == false)
        #expect(model.statusBanner?.contains("Inspected via ui.inspect") == true)

        await model.triggerAction(BladeActionDescriptor(id: "ui.compare", label: "Compare", hook: "render"))
        #expect(bridge.calls.last?.actionHook == "render")
        #expect(bridge.calls.last?.actionId == "ui.compare")
        #expect(model.activeView?.subtitle == "live-render-ok")

        await model.triggerAction(BladeActionDescriptor(id: "ui.match", label: "Match", hook: "match"))
        #expect(bridge.calls.last?.actionHook == "match")
        #expect(bridge.calls.last?.actionId == "ui.match")
        #expect(model.statusIsError == true)
        #expect(model.statusBanner?.contains("No unique trusted blade") == true)

        // Fitted-rect letterbox mapping for square 100x100 inside 800x400 container -> centered x=200, w=400, h=400.
        let fitted = UniversalReviewModel.fittedImageRect(
            imageSize: CGSize(width: 100, height: 100),
            in: CGSize(width: 800, height: 400)
        )
        #expect(abs(fitted.origin.x - 200) < 0.001)
        #expect(abs(fitted.origin.y - 0) < 0.001)
        #expect(abs(fitted.width - 400) < 0.001)
        #expect(abs(fitted.height - 400) < 0.001)

        let mapped = UniversalReviewModel.overlayFrame(
            normalizedRect: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25),
            fittedRect: fitted
        )
        #expect(abs(mapped.origin.x - 300) < 0.001)
        #expect(abs(mapped.origin.y - 200) < 0.001)
        #expect(abs(mapped.width - 200) < 0.001)
        #expect(abs(mapped.height - 100) < 0.001)

        // Retina 2x display renders 1000x800 physical pixels at 500x400 points in 1:1 mode.
        let retinaPoints = UniversalReviewModel.actualPixelPointSize(pixelWidth: 1000, pixelHeight: 800, displayScale: 2.0)
        #expect(retinaPoints == CGSize(width: 500, height: 400))
        let fallbackPoints = UniversalReviewModel.actualPixelPointSize(pixelWidth: 100, pixelHeight: 50, displayScale: 0)
        #expect(fallbackPoints == CGSize(width: 100, height: 50))

        // P0-3 regression: directory bundles must match canonical bundle manifest digest.
        let bundleDir = FileManager.default.temporaryDirectory.appendingPathComponent("f1-bundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundleDir) }
        try "alpha\n".write(to: bundleDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        if let computed = ReviewBundleManifestDigest.compute(directoryURL: bundleDir) {
            let bundlePkt = ReviewPacketV2(
                packetId: "pkt_bnd",
                outputId: "out_bnd",
                revisionId: "rev_1",
                sequence: 1,
                bladeId: "faber.icon-asset",
                sourceRef: ReviewArtifactRef(digest: computed.digest, mediaType: "application/vnd.apple.icon", bytes: computed.totalBytes),
                derivedArtifacts: [ReviewDerivedArtifact(role: "bundle_manifest", digest: computed.digest, mediaType: "application/vnd.faber.bundle-manifest.v1+json", bytes: 10)]
            )
            let bBridge = MockReviewV2Bridge { _ in ReviewV2Receipt(packet: bundlePkt) }
            let bStore = FileManager.default.temporaryDirectory.appendingPathComponent("f1-bstore-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: bStore) }
            let bModel = UniversalReviewModel(
                transport: bBridge,
                sourcePathsStoreURL: bStore,
                fallbackProvider: LocalReviewV2FallbackProvider()
            )
            await bModel.openArtifact(at: bundleDir)
            #expect(bModel.verifiedLocalSourcePath(for: bundlePkt) == bundleDir.path)
            // Equal-length replacement (6 bytes -> 6 bytes) proves digest check, not size check.
            try "bravo\n".write(to: bundleDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            #expect(bModel.verifiedLocalSourcePath(for: bundlePkt) == nil)
        } else {
            Issue.record("Failed to compute canonical bundle manifest digest")
        }
    }

    @MainActor
    @Test("GUI source-path persistence uses daemon RPC first without pre-writing, and enforces 1024-entry cap offline")
    func daemonFirstSourcePathPersistenceAndCap() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("urv-daemon-first-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let doc = dir.appendingPathComponent("sample.md")
        try "hello\n".write(to: doc, atomically: true, encoding: .utf8)
        let pkt = ReviewPacketV2(
            packetId: "pkt_df",
            outputId: "out_df",
            revisionId: "rev_df",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: String(repeating: "a", count: 64), mediaType: "text/markdown", bytes: 6)
        )
        let liveStore = dir.appendingPathComponent("never-prewritten.json")
        final class LiveSourcePathBridge: FaberReviewV2Transport, @unchecked Sendable {
            let packet: ReviewPacketV2
            var persistedCalls: [(String, String)] = []
            let prewrittenPath: String
            var fileExistedAtRPCTime = true
            init(packet: ReviewPacketV2, prewrittenPath: String) {
                self.packet = packet
                self.prewrittenPath = prewrittenPath
            }
            var usesLiveDaemonSocket: Bool { true }
            var controlSocketExists: Bool { true }
            func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt {
                ReviewV2Receipt(packet: packet)
            }
            func fetchArtifactData(digest: String) async throws -> Data? { nil }
            func loadSourcePaths() async throws -> [String: String]? { [:] }
            func persistSourcePath(outputId: String, path: String) async throws -> [String: String]? {
                fileExistedAtRPCTime = FileManager.default.fileExists(atPath: prewrittenPath)
                persistedCalls.append((outputId, path))
                return [outputId: path]
            }
        }
        let liveBridge = LiveSourcePathBridge(packet: pkt, prewrittenPath: liveStore.path)
        let liveModel = UniversalReviewModel(transport: liveBridge, sourcePathsStoreURL: liveStore)
        await liveModel.openArtifact(at: doc)
        #expect(liveBridge.persistedCalls.count == 1)
        #expect(liveBridge.fileExistedAtRPCTime == false)
        #expect(!FileManager.default.fileExists(atPath: liveStore.path))
        #expect(liveModel.sourcePathsByOutputId["out_df"] == doc.path)

        // Offline fallback enforces 1,024-entry cap and never admits a 1,025th entry.
        let cappedURL = dir.appendingPathComponent("capped.json")
        var fullMap: [String: String] = [:]
        for i in 0..<1024 { fullMap["out_\(i)"] = "/tmp/item_\(i).md" }
        try JSONEncoder().encode(fullMap).write(to: cappedURL)
        let offlineBridge = MockReviewV2Bridge { _ in ReviewV2Receipt(packet: pkt) }
        let offlineModel = UniversalReviewModel(transport: offlineBridge, sourcePathsStoreURL: cappedURL)
        await offlineModel.openArtifact(at: doc)
        #expect(offlineModel.sourcePathsByOutputId["out_df"] == nil)
        #expect(offlineModel.sourcePathsByOutputId.count == 1024)
        #expect(offlineModel.lastError?.contains("1024") == true)
    }

    @MainActor
    @Test("Track 4: Founder priority layout, Attention Queue sidebar filter, 1-ID trace popover, and zero core imports in FaberApp")
    func founderSurfacePriorityAttentionTraceAndBoundaries() async throws {
        // 1. Non-visual/document surfaces place actionable founder info above raw view.items.
        let docOrder = UniversalReviewView.sectionOrder(for: "document")
        #expect(docOrder == [
            .packetHeader,
            .metricsStrip,
            .checkFindings,
            .inspectorSummary,
            .bladeActions,
            .anchoredNotes,
            .surfaceItems,
        ])
        #expect(UniversalReviewView.sectionOrder(for: "diff-hunks") == docOrder)
        #expect(UniversalReviewView.sectionOrder(for: "custom-generic") == docOrder)
        #expect(UniversalReviewView.sectionOrder(for: nil) == docOrder)

        // 2. Visual surfaces remain hero-first at the top.
        for surface in ["image", "icon-layers", "score-staves", "timeline-lanes", "waveform"] {
            let order = UniversalReviewView.sectionOrder(for: surface)
            #expect(order.prefix(3) == [.packetHeader, .metricsStrip, .surfaceHero])
            #expect(!order.contains(.surfaceItems))
        }

        // 3. Attention Queue filter preserves server severity order, supports selecting packets outside `packets`,
        //    and trace handles both success and failure honestly.
        let sha = String(repeating: "f", count: 64)
        let cleanPkt = ReviewPacketV2(
            packetId: "pkt_clean",
            outputId: "out_clean",
            revisionId: "rev_clean",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 10),
            sourceTitle: "clean.md",
            checkReceipts: [ReviewCheckReceiptV2(source: "faber.doc-v1", status: .pass, blocking: 0, advisory: 0, digest: sha)]
        )
        let blockPkt = ReviewPacketV2(
            packetId: "pkt_block",
            outputId: "out_block",
            revisionId: "rev_block",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 20),
            sourceTitle: "blocked.md",
            checkReceipts: [ReviewCheckReceiptV2(source: "faber.doc-v1", status: .fail, blocking: 2, advisory: 0, digest: sha)]
        )
        // Old packet present in attentionQueue (>50 cap) but omitted from `packets` list.
        let overflowPkt = ReviewPacketV2(
            packetId: "pkt_overflow_51",
            outputId: "out_overflow_51",
            revisionId: "rev_overflow_51",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 30),
            sourceTitle: "overflow.md",
            checkReceipts: [ReviewCheckReceiptV2(source: "faber.doc-v1", status: .fail, blocking: 5, advisory: 0, digest: sha)]
        )
        let queue = ReviewAttentionQueueV2(
            totalPackets: 3,
            attentionCount: 2,
            blockingTotal: 7,
            openIssuesTotal: 0,
            items: [
                ReviewAttentionItemV2(
                    packet: overflowPkt,
                    blockingCount: 5,
                    advisoryCount: 0,
                    checkStatus: .fail,
                    checkFailed: true,
                    approved: false,
                    openIssuesCount: 0,
                    reasons: ["blocking", "check_failed", "unapproved"],
                    createdAtMs: 1_000
                ),
                ReviewAttentionItemV2(
                    packet: blockPkt,
                    blockingCount: 2,
                    advisoryCount: 0,
                    checkStatus: .fail,
                    checkFailed: true,
                    approved: false,
                    openIssuesCount: 0,
                    reasons: ["blocking", "check_failed", "unapproved"],
                    createdAtMs: 2_000
                ),
            ]
        )
        let trace = ReviewTraceV2(
            queryId: "pkt_overflow_51",
            matchedBy: "packetId",
            outputId: "out_overflow_51",
            packetId: "pkt_overflow_51",
            revisionId: "rev_overflow_51",
            bladeId: "faber.doc-v1",
            sourceTitle: "overflow.md",
            packet: overflowPkt,
            revisions: [overflowPkt],
            timeline: [
                ReviewTraceEventV2(id: "packet:pkt_overflow_51", stage: "packet", title: "overflow.md", referenceId: "pkt_overflow_51"),
                ReviewTraceEventV2(id: "check:0", stage: "check", title: "Check faber.doc-v1", status: "FAIL"),
            ]
        )
        var failTrace = false
        var lastApprovedPacketId: String?
        var overflowRemovedFromQueue = false
        let bridge = MockReviewV2Bridge { req in
            switch req.op {
            case .blades:
                return ReviewV2Receipt(blades: [])
            case .list:
                return ReviewV2Receipt(packets: [cleanPkt, blockPkt])
            case .attention:
                if overflowRemovedFromQueue {
                    return ReviewV2Receipt(attention: ReviewAttentionQueueV2(
                        totalPackets: 3,
                        attentionCount: 1,
                        blockingTotal: 2,
                        openIssuesTotal: 0,
                        items: [queue.items[1]]
                    ))
                }
                return ReviewV2Receipt(attention: queue)
            case .packet:
                let matched: ReviewPacketV2
                if req.packetId == "pkt_overflow_51" {
                    matched = overflowPkt
                } else if req.packetId == "pkt_block" {
                    matched = blockPkt
                } else {
                    matched = cleanPkt
                }
                return ReviewV2Receipt(packet: matched)
            case .trace:
                if failTrace {
                    return .failure("notFound", "Trace missing")
                }
                return ReviewV2Receipt(packet: overflowPkt, trace: trace)
            case .approve:
                lastApprovedPacketId = req.packetId
                overflowRemovedFromQueue = true
                return ReviewV2Receipt(message: "Approved", packet: overflowPkt)
            default:
                return .failure("unexpected", "Unexpected \(req.op.rawValue)")
            }
        }
        let model = UniversalReviewModel(transport: bridge)
        await model.refreshAll()
        #expect(model.displayedPackets.map(\.packetId) == ["pkt_clean", "pkt_block"])
        #expect(model.attentionCount == 2)

        model.sidebarFilter = .attention
        #expect(model.displayedPackets.map(\.packetId) == ["pkt_overflow_51", "pkt_block"])

        // Select the overflow packet absent from `packets`; approving removes it from refreshed queue,
        // yet activePacket MUST remain pinned to pkt_overflow_51 rather than silently redirecting to packets.first.
        await model.selectPacket(overflowPkt)
        #expect(model.activePacket?.packetId == "pkt_overflow_51")
        await model.recordDecision(.approve)
        #expect(lastApprovedPacketId == "pkt_overflow_51")
        #expect(model.attentionCount == 1)
        #expect(model.activePacket?.packetId == "pkt_overflow_51")

        // Trace success path
        await model.openTrace()
        #expect(model.showTracePopover == true)
        #expect(model.activeTrace?.matchedBy == "packetId")
        #expect(model.activeTrace?.packetId == "pkt_overflow_51")
        #expect(model.activeTrace?.timeline.count == 2)
        #expect(model.traceError == nil)

        // Trace failure path stays honest
        failTrace = true
        await model.openTrace()
        #expect(model.activeTrace == nil)
        #expect(model.traceError == "Trace missing")

        // Switching packets closes stale trace popover and clears active trace.
        await model.selectPacket(cleanPkt)
        #expect(model.showTracePopover == false)
        #expect(model.activeTrace == nil)
        #expect(model.traceError == nil)

        // 4. Zero import FaberDaemonCore / import FaberRuntime anywhere in Sources/FaberApp.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appDir = repoRoot.appendingPathComponent("Sources/FaberApp", isDirectory: true)
        let enumerator = try #require(FileManager.default.enumerator(at: appDir, includingPropertiesForKeys: nil))
        let swiftFiles = enumerator.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!swiftFiles.isEmpty)
        var forbiddenImports: [String] = []
        for fileURL in swiftFiles {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            for line in text.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed == "import FaberDaemonCore" || trimmed == "import FaberRuntime" {
                    forbiddenImports.append("\(fileURL.lastPathComponent): \(trimmed)")
                }
            }
        }
        #expect(forbiddenImports.isEmpty, "Forbidden imports in Sources/FaberApp: \(forbiddenImports)")
    }

    @MainActor
    @Test("Wave 5: stagedPatchParams are strictly scoped per anchor and commit clears only originating anchor")
    func crossAnchorStagedEditIsolation() async {
        let sha = String(repeating: "1", count: 64)
        let pkt = ReviewPacketV2(
            packetId: "pkt_layers",
            outputId: "out_layers",
            revisionId: "rev_1",
            sequence: 1,
            bladeId: "faber.icon-asset",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "application/vnd.apple.icon", bytes: 42),
            sourceTitle: "App.icon"
        )
        let view = ReviewViewIR(
            bladeId: "faber.icon-asset",
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            surface: "icon-layers",
            compareMode: "single",
            title: "App.icon",
            items: [
                ["anchor": .string("icon:layer:A"), "layerName": .string("LayerA"), "scale": .number(1.0), "opacity": .number(1.0)],
                ["anchor": .string("icon:layer:B"), "layerName": .string("LayerB"), "scale": .number(0.9), "opacity": .number(1.0)],
            ]
        )
        let preview = ReviewPatchRecord(
            patchId: "ptc_layer",
            outputId: pkt.outputId,
            baseRevisionId: pkt.revisionId,
            baseDigest: pkt.sourceRef.digest,
            anchorUri: "icon:layer:A",
            opName: "icon.set-scale",
            dryRun: true,
            committed: false,
            mutatedSource: false,
            previewSummary: "Scale LayerA"
        )
        let bridge = MockReviewV2Bridge { req in
            switch req.op {
            case .open: return ReviewV2Receipt(packet: pkt, view: view)
            case .patchPreview: return ReviewV2Receipt(packet: pkt, patch: preview)
            case .patch: return ReviewV2Receipt(packet: pkt, patch: preview)
            default: return ReviewV2Receipt(packet: pkt, view: view)
            }
        }
        let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("wave5-anchor-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: storeURL) }
        let model = UniversalReviewModel(transport: bridge, sourcePathsStoreURL: storeURL)
        await model.openArtifact(at: FileManager.default.temporaryDirectory.appendingPathComponent("App.icon"))

        let scaleField = BladeInspectorField(key: "scale", label: "Scale", kind: "number", readOnly: false, min: 0.1, max: 2.0)
        let opacityField = BladeInspectorField(key: "opacity", label: "Opacity", kind: "number", readOnly: false, min: 0.0, max: 1.0)

        model.selectedAnchor = "icon:layer:A"
        #expect(model.stageInspectorValue(.number(0.7), for: scaleField) == nil)
        #expect(model.stagedPatchParams["scale"] == .number(0.7))

        // Switching to Layer B hides Layer A's staged edits and never submits them onto Layer B.
        model.selectedAnchor = "icon:layer:B"
        #expect(model.stagedPatchParams.isEmpty)
        #expect(model.resolvedInspectorValue(for: scaleField, packet: pkt) == .number(0.9))
        bridge.calls.removeAll()
        await model.previewPatch(patchOp: "icon.set-scale")
        #expect(bridge.calls.last?.op == .patchPreview)
        #expect(bridge.calls.last?.patchParams?["layerName"] == .string("LayerB"))
        #expect(bridge.calls.last?.patchParams?["scale"] == nil)

        // Switching back to Layer A retains Layer A's staged edits; committing Layer A must not clear Layer B.
        model.selectedAnchor = "icon:layer:A"
        #expect(model.stagedPatchParams["scale"] == .number(0.7))
        await model.previewPatch(patchOp: "icon.set-scale")
        #expect(bridge.calls.last?.patchParams?["scale"] == .number(0.7))
        #expect(bridge.calls.last?.patchParams?["layerName"] == .string("LayerA"))

        model.selectedAnchor = "icon:layer:B"
        #expect(model.stageInspectorValue(.number(0.5), for: opacityField) == nil)
        await model.commitPendingPatch()
        #expect(model.stagedPatchParams["opacity"] == .number(0.5))
        model.selectedAnchor = "icon:layer:A"
        #expect(model.stagedPatchParams.isEmpty)
    }

    @MainActor
    @Test("Wave 5: composerNote is preserved across async packet switches and concurrent typing")
    func composerNoteAsyncPreservation() async {
        let sha = String(repeating: "2", count: 64)
        let pktA = ReviewPacketV2(
            packetId: "pkt_note_a",
            outputId: "out_note_a",
            revisionId: "rev_a",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 10),
            sourceTitle: "a.md"
        )
        let pktB = ReviewPacketV2(
            packetId: "pkt_note_b",
            outputId: "out_note_b",
            revisionId: "rev_b",
            sequence: 2,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 10),
            sourceTitle: "b.md"
        )
        var markContinuation: CheckedContinuation<Void, Never>?
        var markEntered: CheckedContinuation<Void, Never>?
        var decisionContinuation: CheckedContinuation<Void, Never>?
        var decisionEntered: CheckedContinuation<Void, Never>?

        let bridge = MockReviewV2Bridge { _ in ReviewV2Receipt(packets: [pktA, pktB]) }
        bridge.asyncHandler = { req in
            switch req.op {
            case .blades:
                return ReviewV2Receipt(blades: [])
            case .list:
                return ReviewV2Receipt(packets: [pktA, pktB])
            case .packet:
                return ReviewV2Receipt(packet: req.packetId == pktB.packetId ? pktB : pktA)
            case .mark:
                await withCheckedContinuation { cont in
                    markContinuation = cont
                    markEntered?.resume()
                    markEntered = nil
                }
                return ReviewV2Receipt(message: "Pinned", packet: pktA)
            case .approve:
                await withCheckedContinuation { cont in
                    decisionContinuation = cont
                    decisionEntered?.resume()
                    decisionEntered = nil
                }
                return ReviewV2Receipt(message: "Approved", packet: pktB)
            default:
                return ReviewV2Receipt(packet: pktA)
            }
        }
        let model = UniversalReviewModel(transport: bridge)
        await model.refreshAll()
        await model.selectPacket(pktA)

        // 1. Switching packets while pinNote() is in flight never wipes the new packet's draft.
        model.composerNote = "Note for A"
        let markTask = Task { await model.pinNote() }
        await withCheckedContinuation { cont in
            if markContinuation != nil {
                cont.resume()
            } else {
                markEntered = cont
            }
        }
        await model.selectPacket(pktB)
        model.composerNote = "Draft for B"
        markContinuation?.resume()
        markContinuation = nil
        await markTask.value
        #expect(model.composerNote == "Draft for B")

        // 2. Typing while recordDecision() is in flight never wipes the updated draft.
        let decisionTask = Task { await model.recordDecision(.approve) }
        await withCheckedContinuation { cont in
            if decisionContinuation != nil {
                cont.resume()
            } else {
                decisionEntered = cont
            }
        }
        model.composerNote = "Draft for B v2"
        decisionContinuation?.resume()
        decisionContinuation = nil
        await decisionTask.value
        #expect(model.composerNote == "Draft for B v2")
    }

    @MainActor
    @Test("Wave 5: inline findings cap at 20 with toggle & per-packet reset, and decoded CGImage is cached per digest")
    func findingsCapToggleAndDecodedImageCache() async {
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let pngData = Data(base64Encoded: pngBase64)!
        let digest = String(repeating: "3", count: 64)
        let findings = (1...25).map { idx in
            ReviewFindingV2(id: "F-\(idx)", severity: idx % 2 == 0 ? "blocking" : "advisory", message: "Finding \(idx)")
        }
        let pkt1 = ReviewPacketV2(
            packetId: "pkt_cap_1",
            outputId: "out_cap_1",
            revisionId: "rev_1",
            sequence: 1,
            bladeId: "faber.ui-visual",
            sourceRef: ReviewArtifactRef(digest: digest, mediaType: "image/png", bytes: pngData.count),
            sourceTitle: "many.png",
            checkReceipts: [
                ReviewCheckReceiptV2(source: "faber.ui-visual", status: .fail, blocking: 12, advisory: 13, digest: digest, findings: findings),
            ]
        )
        let pkt2 = ReviewPacketV2(
            packetId: "pkt_cap_2",
            outputId: "out_cap_2",
            revisionId: "rev_2",
            sequence: 2,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: String(repeating: "4", count: 64), mediaType: "text/markdown", bytes: 4),
            sourceTitle: "other.md"
        )
        let view1 = ReviewViewIR(
            bladeId: "faber.ui-visual",
            packetId: pkt1.packetId,
            revisionId: pkt1.revisionId,
            surface: "image",
            compareMode: "single",
            title: "many.png",
            items: [["kind": .string("image"), "digest": .string(digest)]]
        )
        let bridge = MockReviewV2Bridge { req in
            switch req.op {
            case .blades: return ReviewV2Receipt(blades: [])
            case .list: return ReviewV2Receipt(packets: [pkt1, pkt2])
            case .packet:
                return req.packetId == pkt1.packetId
                    ? ReviewV2Receipt(packet: pkt1, view: view1)
                    : ReviewV2Receipt(packet: pkt2)
            default: return ReviewV2Receipt(packet: pkt1)
            }
        }
        bridge.artifactDataByDigest[digest] = pngData
        let model = UniversalReviewModel(transport: bridge)
        await model.refreshAll()

        #expect(model.visibleFindings(for: pkt1).count == UniversalReviewModel.defaultInlineFindingsLimit)
        #expect(model.visibleFindings(for: pkt1).count == 20)
        model.showAllFindings = true
        #expect(model.visibleFindings(for: pkt1).count == 25)
        model.showAllFindings = false
        #expect(model.visibleFindings(for: pkt1).count == 20)

        // Cached CGImage is populated during loadActiveImageIfNeeded() and dropped when imageState resets or digest changes.
        #expect(model.cachedImage(forDigest: digest) != nil)
        #expect(model.cachedImage(forDigest: String(repeating: "9", count: 64)) == nil)
        model.imageState = .loaded(digest: String(repeating: "9", count: 64), width: 1, height: 1, data: pngData)
        #expect(model.cachedImage(forDigest: digest) == nil)
        model.imageState = .idle
        #expect(model.cachedImage(forDigest: digest) == nil)

        // Switching packets resets showAllFindings.
        model.showAllFindings = true
        await model.selectPacket(pkt2)
        #expect(model.showAllFindings == false)
    }

    @MainActor
    @Test("Live refresh replaces stale local fallback map with daemon-authoritative source paths and bounds init load")
    func liveRefreshReplacesStaleSourcePathsAndBoundsInit() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("urv-replace-sp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Live refresh replaces stale local entry instead of merging it back in.
        let staleStore = dir.appendingPathComponent("stale.json")
        try JSONEncoder().encode(["stale_out": "/tmp/stale.md"]).write(to: staleStore)
        final class AuthoritativeSourcePathBridge: FaberReviewV2Transport, @unchecked Sendable {
            let authoritative: [String: String]
            init(authoritative: [String: String]) { self.authoritative = authoritative }
            var usesLiveDaemonSocket: Bool { true }
            var controlSocketExists: Bool { true }
            func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt {
                switch request.op {
                case .blades: ReviewV2Receipt(blades: [])
                case .list: ReviewV2Receipt(packets: [])
                default: ReviewV2Receipt()
                }
            }
            func fetchArtifactData(digest: String) async throws -> Data? { nil }
            func loadSourcePaths() async throws -> [String: String]? { authoritative }
        }
        let liveModel = UniversalReviewModel(
            transport: AuthoritativeSourcePathBridge(authoritative: ["daemon_out": "/tmp/authoritative.md"]),
            sourcePathsStoreURL: staleStore
        )
        #expect(liveModel.sourcePathsByOutputId["stale_out"] == "/tmp/stale.md")
        await liveModel.refreshAll()
        #expect(liveModel.sourcePathsByOutputId == ["daemon_out": "/tmp/authoritative.md"])
        #expect(liveModel.sourcePathsByOutputId["stale_out"] == nil)

        // 2. Oversized or invalid init store is rejected cleanly as [:].
        let oversizeStore = dir.appendingPathComponent("oversize.json")
        var tooMany: [String: String] = [:]
        for i in 0..<1025 { tooMany["out_\(i)"] = "/tmp/item_\(i).md" }
        try JSONEncoder().encode(tooMany).write(to: oversizeStore)
        let boundedModel = UniversalReviewModel(
            transport: MockReviewV2Bridge { _ in ReviewV2Receipt(packets: []) },
            sourcePathsStoreURL: oversizeStore
        )
        #expect(boundedModel.sourcePathsByOutputId.isEmpty)

        let badPathStore = dir.appendingPathComponent("bad-path.json")
        try JSONEncoder().encode(["bad": "/tmp/../escape.md"]).write(to: badPathStore)
        let badModel = UniversalReviewModel(
            transport: MockReviewV2Bridge { _ in ReviewV2Receipt(packets: []) },
            sourcePathsStoreURL: badPathStore
        )
        #expect(badModel.sourcePathsByOutputId.isEmpty)
    }

    @Test("ActiveReviewSheet unifies patch/scar sheets and handleImporterFailure ignores userCancelled")
    @MainActor
    func activeReviewSheetAndImporterFailure() {
        let model = UniversalReviewModel(
            transport: MockReviewV2Bridge { _ in ReviewV2Receipt(packets: []) }
        )
        #expect(model.activeSheet == nil)
        #expect(!model.showPatchSheet && !model.showScarSheet)

        model.showPatchSheet = true
        #expect(model.activeSheet == .patchPreview)
        #expect(model.showPatchSheet && !model.showScarSheet)

        // Switching sheets atomically replaces activeSheet instead of stacking.
        model.showScarSheet = true
        #expect(model.activeSheet == .scarPromotion)
        #expect(!model.showPatchSheet && model.showScarSheet)

        // Clearing the inactive sheet must not dismiss the active sheet.
        model.showPatchSheet = false
        #expect(model.activeSheet == .scarPromotion)

        model.showScarSheet = false
        #expect(model.activeSheet == nil)

        model.handleImporterFailure(CocoaError(.userCancelled))
        #expect(model.statusBanner == nil)
        #expect(model.statusIsError == false)

        model.handleImporterFailure(NSError(domain: "FaberTest", code: 42, userInfo: [
            NSLocalizedDescriptionKey: "Permission denied reading artifact",
        ]))
        #expect(model.statusIsError == true)
        #expect(model.statusBanner?.contains("Permission denied reading artifact") == true)
    }
}
