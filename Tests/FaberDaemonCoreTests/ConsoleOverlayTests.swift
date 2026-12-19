#if !FABER_APP_STORE
import FaberProtocol
@testable import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

struct ConsoleOverlayTests {
    @Test("A console without an AX tree freezes immutable pixels, blocks input and replays after shutdown")
    func frozenEvidence() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let transport = InMemoryWebTransport()
        let runtime = RuntimeSessions(paths: paths, webTransportFactory: { transport })
        let router = try DaemonRouter(paths: paths, runtime: runtime)
        let session = try router.ledger.startSession(targetId: "no-manifest", platform: .android)
        let id = session.session
        let epoch = session.epoch
        func send(_ method: String, token: String? = nil, seq: UInt64? = nil, text: String? = nil,
                  width: Double = 0, height: Double = 0) throws -> ConsoleOverlayState {
            let request = ConsoleOverlayRequest(session: id, epoch: epoch, token: token, seq: seq,
                x: 0.25, y: 0.5, width: width, height: height, note: text)
            return try router.handle(method, JSONValue(encoding: request)).decode(ConsoleOverlayState.self)
        }
        func publish(_ seq: UInt64, _ bytes: Data, codec: MediaCodec = .png) throws {
            let header = try MediaFrameHeader(codec: codec, captureKind: .sampledPreview, flags: [.keyframe],
                sessionHash: MediaFrameHeader.sessionHash(id), generation: epoch, seq: seq, ptsNs: seq,
                width: 320, height: 240, payloadLen: UInt32(bytes.count))
            try router.media.publish(MediaFrame(header: header, payload: bytes))
        }
        #expect(try send("overlay.status").token == nil)
        #expect(throws: JSONRPCError.self) { try send("overlay.activate") }
        let first = InMemoryWebTransport.solidPNG(width: 320, height: 240)
        try publish(1, first, codec: .h264AnnexB)
        #expect(throws: JSONRPCError.self) { try send("overlay.activate") }
        try publish(2, first)
        #expect(throws: JSONRPCError.self) { try send("overlay.activate", seq: 1) }
        let state = try send("overlay.activate", seq: 2)
        let token = try #require(state.token)
        #expect(state.image == first)
        #expect(throws: JSONRPCError.self) { try send("overlay.activate") }
        try publish(3, first + Data([0]))
        struct Inventory: Decodable {
            struct Row: Decodable { let frozen: Bool; let liveSeq: UInt64; let frozenSeq: UInt64; let verified: Bool }
            let sessions: [Row]
        }
        let report = try router.handle("console.inventory", nil).decode(Inventory.self)
        let row = try #require(report.sessions.first)
        #expect(row.frozen && !row.verified && row.liveSeq == 3 && row.frozenSeq == 2)
        #expect(try send("overlay.status").image == first)
        #expect(try send("overlay.status", token: token).image == nil)
        let tap = try PreviewInputRequest(session: id, epoch: epoch, width: 320, height: 240,
                                           action: .init(op: .tap, norm: [0.25, 0.5]))
        for method in ["preview.input", "console.input"] {
            #expect(throws: JSONRPCError.self) { try router.handle(method, JSONValue(encoding: tap)) }
        }
        #expect(throws: JSONRPCError.self) { try send("annotation.create", token: "other", text: "wrong frame") }
        #expect(throws: JSONRPCError.self) { try send("annotation.create", token: token, text: "  ") }
        #expect(throws: JSONRPCError.self) { try send("annotation.create", token: token, text: "bad", width: 1, height: 1) }
        let saved = try send("annotation.create", token: token, text: "  名称  ", width: 0.1, height: 0.2)
        #expect(saved.notes.first?.note == "名称")
        #expect(saved.notes.first?.digest == ArtifactStore.sha256(first))
        #expect(try router.ledger.latestSnapshot(session: id) == nil)
        #expect(throws: JSONRPCError.self) { try send("overlay.dismiss", token: "other") }
        #expect(try send("overlay.dismiss", token: token).token == nil)
        #expect(throws: JSONRPCError.self) { try send("annotation.create", token: token, text: "too late") }
        try publish(4, first)
        _ = try send("overlay.activate")
        _ = try router.ledger.advanceEpoch(id)
        #expect(throws: JSONRPCError.self) { try send("overlay.status") }
        try router.ledger.stopSession(id)
        let restarted = try DaemonRouter(paths: paths, runtime: runtime)
        let query = try JSONValue(encoding: ConsoleOverlayRequest(session: id, epoch: epoch, token: token))
        let replay = try restarted.handle("annotation.replay", query).decode(ConsoleOverlayState.self)
        #expect(replay.image == first && replay.notes == saved.notes && replay.seq == 2)
        #expect(try restarted.handle("annotation.list", query).decode(ConsoleOverlayState.self).notes == saved.notes)
    }
}
#endif
