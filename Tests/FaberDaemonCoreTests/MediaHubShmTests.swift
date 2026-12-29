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

    @Test("Sampled preview skips .b3t sidecar while settled frames write .b3t, and expiry timers cancel on detach")
    func ephemeralPreviewAndCancellableExpiryTimers() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-mediahub-wb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let channel = try ReviewShmChannel(rootURL: dir)
        let hub = MediaHub(allowsListeners: false, shmChannel: channel)
        let sessionID = "sess-ephemeral"
        let size = MediaHub.shmFrameThresholdBytes + 4096
        let previewPayload = Data((0..<size).map { UInt8(($0 * 11 + 3) & 0xFF) })
        let previewHeader = try MediaFrameHeader(
            codec: .png,
            captureKind: .sampledPreview,
            flags: [.keyframe],
            sessionHash: MediaFrameHeader.sessionHash(sessionID),
            generation: 1,
            seq: 1,
            ptsNs: 100,
            width: 800,
            height: 600,
            payloadLen: UInt32(previewPayload.count)
        )
        try hub.publish(MediaFrame(header: previewHeader, payload: previewPayload))
        let previewRef = try #require(hub.shmFrameRef(session: sessionID, generation: 1))
        let prefix = String(previewRef.sha256Hex.prefix(2))
        let b3tURL = dir.appendingPathComponent("b3t").appendingPathComponent(prefix).appendingPathComponent("\(previewRef.sha256Hex).b3t")
        #expect(!FileManager.default.fileExists(atPath: b3tURL.path))

        // Settled frame writes `.b3t` sidecar cleanly.
        let settledPayload = Data((0..<size).map { UInt8(($0 * 17 + 9) & 0xFF) })
        let settledHeader = try MediaFrameHeader(
            codec: .png,
            captureKind: .settledStill,
            flags: [.keyframe, .settled],
            sessionHash: MediaFrameHeader.sessionHash(sessionID),
            generation: 2,
            seq: 2,
            ptsNs: 200,
            width: 800,
            height: 600,
            payloadLen: UInt32(settledPayload.count)
        )
        try hub.publish(MediaFrame(header: settledHeader, payload: settledPayload))
        let settledRef = try #require(hub.shmFrameRef(session: sessionID, generation: 2))
        let settledPrefix = String(settledRef.sha256Hex.prefix(2))
        let settledB3tURL = dir.appendingPathComponent("b3t").appendingPathComponent(settledPrefix).appendingPathComponent("\(settledRef.sha256Hex).b3t")
        #expect(FileManager.default.fileExists(atPath: settledB3tURL.path))

        // Cancellable expiry timers track subscribe/detach/end/stop cleanly.
        let reply1 = try hub.subscribe(session: sessionID, generation: 2, maxFps: 10)
        guard case .object(let fields1) = reply1, case .string(let token1) = fields1["streamToken"] else {
            Issue.record("Expected streamToken")
            return
        }
        #expect(hub.pendingExpiryTimerCount == 1)
        hub.detach(token1)
        #expect(hub.pendingExpiryTimerCount == 0)

        _ = try hub.subscribe(session: sessionID, generation: 2, maxFps: 10)
        #expect(hub.pendingExpiryTimerCount == 1)
        hub.end(session: sessionID)
        #expect(hub.pendingExpiryTimerCount == 0)

        // stop() also cancels any pending expiry timers and releases stream pins.
        _ = try hub.subscribe(session: "sess-stop", generation: 1, maxFps: 10)
        #expect(hub.pendingExpiryTimerCount == 1)
        hub.stop()
        #expect(hub.pendingExpiryTimerCount == 0)

        // Active stream blob is pinned against prune(maxBytes: 0) until end(session:) releases it.
        // Use generation 3 (strictly above generation 2 from settledHeader) to satisfy monotonic SPSC ring.
        let pinnedHeader = try MediaFrameHeader(
            codec: .png,
            captureKind: .sampledPreview,
            flags: [.keyframe],
            sessionHash: MediaFrameHeader.sessionHash("sess-pinned"),
            generation: 3,
            seq: 3,
            ptsNs: 300,
            width: 800,
            height: 600,
            payloadLen: UInt32(previewPayload.count)
        )
        try hub.publish(MediaFrame(header: pinnedHeader, payload: previewPayload))
        let pinnedRef = try #require(hub.shmFrameRef(session: "sess-pinned", generation: 3))
        _ = try channel.prune(maxBytes: 0)
        let stillReadable = try hub.readShmFrame(session: "sess-pinned", generation: 3)
        #expect(stillReadable == previewPayload)

        hub.end(session: "sess-pinned")
        let reclaimed = try channel.prune(maxBytes: 0)
        #expect(reclaimed >= UInt64(previewPayload.count))
        #expect(throws: ReviewShmError.self) {
            _ = try channel.readFullFrame(ref: pinnedRef, verifyDigest: false)
        }

        // Coalesced prune calls triggered while a pass is in flight run a follow-up pass on completion.
        let beforeCount = hub.shmPruneExecutionCount
        for idx in 0..<24 {
            let extra = Data(repeating: UInt8(idx & 0xFF), count: 8192)
            _ = try channel.publishFrame(extra, viewEpoch: UInt64(4 + idx), fenceValue: UInt64(4 + idx), writeB3t: false, durable: false)
        }
        hub.scheduleShmPrune(maxBytes: 1_000_000)
        hub.scheduleShmPrune(maxBytes: 0)
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline && hub.shmPruneExecutionCount < beforeCount + 1 {
            Thread.sleep(forTimeInterval: 0.01)
        }
        // Wait briefly for any queued follow-up pass to finish.
        Thread.sleep(forTimeInterval: 0.15)
        #expect(hub.shmPruneExecutionCount >= beforeCount + 1)
        let finalReclaimed = try channel.prune(maxBytes: 0)
        #expect(finalReclaimed == 0 || hub.shmPruneExecutionCount >= beforeCount + 2)
    }

    @Test("Publishing identical payload digest 3x on one stream never leaks refcounted CAS pins")
    func repeatedIdenticalDigestDoesNotLeakPin() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-mediahub-pinleak-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let channel = try ReviewShmChannel(rootURL: dir)
        let hub = MediaHub(allowsListeners: false, shmChannel: channel)
        let sessionID = "sess-repeat"
        let payload = Data((0..<(MediaHub.shmFrameThresholdBytes + 4096)).map { UInt8(($0 * 7 + 1) & 0xFF) })

        var lastRef: ReviewShmFrameRef?
        for seq in UInt64(1)...UInt64(3) {
            let header = try MediaFrameHeader(
                codec: .png,
                captureKind: .sampledPreview,
                flags: [.keyframe],
                sessionHash: MediaFrameHeader.sessionHash(sessionID),
                generation: seq,
                seq: seq,
                ptsNs: seq * 100,
                width: 800,
                height: 600,
                payloadLen: UInt32(payload.count)
            )
            try hub.publish(MediaFrame(header: header, payload: payload))
            lastRef = hub.shmFrameRef(session: sessionID, generation: seq)
        }
        let ref = try #require(lastRef)

        // While active, prune(0) retains the blob.
        _ = try channel.prune(maxBytes: 0)
        #expect(try hub.readShmFrame(session: sessionID, generation: 3) == payload)

        // After end(session:), refcount drops cleanly to 0 and prune(0) evicts the blob completely.
        hub.end(session: sessionID)
        let reclaimed = try channel.prune(maxBytes: 0)
        #expect(reclaimed >= UInt64(payload.count))
        #expect(throws: ReviewShmError.self) {
            _ = try channel.readFullFrame(ref: ref, verifyDigest: false)
        }
    }
}
