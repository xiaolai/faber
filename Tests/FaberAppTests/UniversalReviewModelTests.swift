import FaberProtocol
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

private final class MockReviewV2Bridge: AppDaemonBridgeProtocol, @unchecked Sendable {
    var mediaFrames: AsyncStream<MediaFrame> { AsyncStream { $0.finish() } }
    var handler: (ReviewV2Request) -> ReviewV2Receipt
    var calls: [ReviewV2Request] = []

    init(handler: @escaping (ReviewV2Request) -> ReviewV2Receipt) {
        self.handler = handler
    }

    func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt {
        calls.append(request)
        return handler(request)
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
        #expect(bridge.calls.map(\.op) == [.open, .packet, .mark, .packet, .approve, .packet])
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
}
