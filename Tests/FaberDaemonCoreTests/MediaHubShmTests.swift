import CryptoKit
@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("MediaHub review-shm Integration Tests")
struct MediaHubShmTests {
    @Test("MediaHub routes >256 KiB frames into review-shm CAS and serves digest-verified reads")
    func routesLargeFramesOverReviewShm() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-mediahub-shm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let channel = try ReviewShmChannel(rootURL: dir)
        let hub = MediaHub(allowsListeners: false, shmChannel: channel)
        let sessionID = "sess-shm-live"

        let largeSize = MediaHub.shmFrameThresholdBytes + 8192
        let payload = Data((0..<largeSize).map { UInt8(($0 * 19 + 5) & 0xFF) })
        let expectedHex = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()

        let header = try MediaFrameHeader(
            codec: .png,
            captureKind: .continuousVideo,
            flags: [.keyframe],
            sessionHash: MediaFrameHeader.sessionHash(sessionID),
            generation: 3,
            seq: 9,
            ptsNs: 99_000_000,
            width: 1280,
            height: 720,
            payloadLen: UInt32(payload.count)
        )
        try hub.publish(MediaFrame(header: header, payload: payload))

        let ref = try #require(hub.shmFrameRef(session: sessionID, generation: 3))
        #expect(ref.sha256Hex == expectedHex)
        #expect(ref.payloadLength == UInt64(largeSize))
        #expect(ref.width == 1280)
        #expect(ref.height == 720)

        let roundTripped = try #require(try hub.readShmFrame(session: sessionID, generation: 3))
        #expect(roundTripped == payload)

        // Small frames stay off review-shm unless preferShm is explicitly requested.
        let smallSession = "sess-small"
        let smallPayload = Data(repeating: 0x7E, count: 1024)
        let smallHeader = try MediaFrameHeader(
            codec: .png,
            captureKind: .continuousVideo,
            flags: [.keyframe],
            sessionHash: MediaFrameHeader.sessionHash(smallSession),
            generation: 1,
            seq: 1,
            ptsNs: 1,
            width: 16,
            height: 16,
            payloadLen: UInt32(smallPayload.count)
        )
        try hub.publish(MediaFrame(header: smallHeader, payload: smallPayload))
        #expect(hub.shmFrameRef(session: smallSession, generation: 1) == nil)
    }
}
