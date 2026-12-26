import CoreGraphics
import CryptoKit
import Darwin
@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("MediaHub SHM End-to-End Transport Tests", .serialized)
struct MediaHubShmEndToEndTests {
    /// Generates a real decodable PNG strictly larger than `minBytes` (512 KiB default).
    private static func makeRealPNG(minBytes: Int = 512 * 1024) throws -> Data {
        let width = 512
        let height = 512
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var seed: UInt64 = 0x5A17_C0DE_1234_5678
        for i in stride(from: 0, to: pixels.count, by: 4) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            pixels[i] = UInt8((seed >> 33) & 0xFF)
            pixels[i + 1] = UInt8((seed >> 41) & 0xFF)
            pixels[i + 2] = UInt8((seed >> 49) & 0xFF)
            pixels[i + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let cgImage = try #require(
            pixels.withUnsafeMutableBytes { buf -> CGImage? in
                guard let ctx = CGContext(
                    data: buf.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) else { return nil }
                return ctx.makeImage()
            }
        )
        let mutable = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        try #require(CGImageDestinationFinalize(dest))
        let data = mutable as Data
        try #require(data.count >= minBytes, "Expected PNG >= \(minBytes) bytes, got \(data.count)")
        return data
    }

    private struct SocketFixture {
        let directory: URL
        let shmDir: URL
        let control: URL
        let media: URL
        let channel: ReviewShmChannel
        let hub: MediaHub
        let server: DaemonServer

        init() throws {
            directory = URL(fileURLWithPath: "/tmp/faber-shm-e2e-\(UUID().uuidString.prefix(12))")
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            shmDir = directory.appendingPathComponent("review-shm", isDirectory: true)
            control = directory.appendingPathComponent("control.sock")
            media = directory.appendingPathComponent("media.sock")
            channel = try ReviewShmChannel(rootURL: shmDir)
            hub = MediaHub(
                allowsListeners: true,
                logsDirectory: directory.appendingPathComponent("logs", isDirectory: true),
                shmChannel: channel
            )
            let capturedHub = hub
            server = DaemonServer(controlURL: control, mediaURL: media, mediaHub: capturedHub) { method, params in
                switch method {
                case "media.subscribe":
                    guard case .object(let fields) = params, case .string(let session) = fields["session"] else {
                        throw JSONRPCError(code: -32602, message: "Invalid params")
                    }
                    let shmCapable: Bool
                    if case .bool(let flag) = fields["shmCapable"] {
                        shmCapable = flag
                    } else {
                        shmCapable = false
                    }
                    return try capturedHub.subscribe(
                        session: session,
                        generation: 2,
                        maxFps: nil,
                        peer: DaemonServer.requestPeer,
                        dedicated: true,
                        shmCapable: shmCapable
                    )
                default:
                    throw JSONRPCError(code: -32601, message: "Method not found")
                }
            }
            try server.start()
        }

        func subscribe(session: String, shmCapable: Bool) throws -> String {
            let client = try UnixSocket.connect(to: control, timeout: 15)
            var params: [String: JSONValue] = ["session": .string(session)]
            if shmCapable {
                params["shmCapable"] = .bool(true)
            }
            try client.write(JSONRPCCodec.encode(.request(
                id: .integer(1), method: "media.subscribe", params: .object(params)
            )))
            guard case .result(.integer(1), .object(let fields)) = try client.readRPC(),
                  case .string(let token) = fields["streamToken"] else {
                throw POSIXError(.EPROTO)
            }
            return token
        }

        func attach(_ token: String) throws -> UnixSocket {
            let socket = try UnixSocket.connect(to: media, timeout: 15)
            try socket.sendToken(token)
            return socket
        }

        func stop() {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test("512 KiB PNG over SHM sends only 112-byte descriptor on media.sock and matches SHA-256 end-to-end")
    func endToEndShmDescriptorNoDualSend() throws {
        let fixture = try SocketFixture()
        defer { fixture.stop() }

        let sessionID = "sess-shm-e2e"
        let png = try Self.makeRealPNG(minBytes: 512 * 1024)
        let expectedSha = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()

        let shmToken = try fixture.subscribe(session: sessionID, shmCapable: true)
        let shmSocket = try fixture.attach(shmToken)
        defer { shmSocket.close() }

        let header = try MediaFrameHeader(
            codec: .png,
            captureKind: .continuousVideo,
            flags: [.keyframe],
            sessionHash: MediaFrameHeader.sessionHash(sessionID),
            generation: 2,
            seq: 11,
            ptsNs: 42_000_000,
            width: 512,
            height: 512,
            payloadLen: UInt32(png.count)
        )
        try fixture.hub.publish(MediaFrame(header: header, payload: png))

        // Measure exact raw bytes sent over media.sock: 48B FBM1 + 64B FBC2 = 112B (< 256B!).
        let rawHeaderBytes = try shmSocket.readExactly(MediaFrameHeader.byteCount)
        let decodedHeader = try MediaFrameHeader.decode(rawHeaderBytes)
        let rawPayloadBytes = try shmSocket.readExactly(Int(decodedHeader.payloadLen))
        let totalWireBytes = rawHeaderBytes.count + rawPayloadBytes.count

        #expect(totalWireBytes < 256, "Expected SHM descriptor < 256B on socket, got \(totalWireBytes)B")
        #expect(decodedHeader.flags.contains(.shmRef))
        #expect(rawPayloadBytes.count == Fbc2FrameCodec.headerBytes)
        print("SHM_E2E_PROOF pngBytes=\(png.count) wireBytes=\(totalWireBytes) sha256=\(expectedSha)")

        let wireFrame = MediaFrame(header: decodedHeader, payload: rawPayloadBytes)
        let consumer = ReviewShmFrameConsumer(
            rootURL: fixture.shmDir,
            logsDirectory: fixture.directory.appendingPathComponent("logs", isDirectory: true)
        )
        guard case .resolved(let fullFrame) = consumer.resolve(wireFrame, liveViewEpoch: 2) else {
            Issue.record("Expected ReviewShmFrameConsumer to resolve SHM frame")
            return
        }
        #expect(!fullFrame.header.flags.contains(.shmRef))
        #expect(fullFrame.payload.count == png.count)
        let actualSha = SHA256.hash(data: fullFrame.payload).map { String(format: "%02x", $0) }.joined()
        #expect(actualSha == expectedSha)

        // Confirm resolved bytes decode as a real 512x512 PNG image.
        let imageSource = try #require(CGImageSourceCreateWithData(fullFrame.payload as CFData, nil))
        let cgImage = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        #expect(cgImage.width == 512 && cgImage.height == 512)

        // Telemetry assertions.
        let producerStats = fixture.hub.shmTelemetry
        #expect(producerStats.shmFramesSent >= 1)
        #expect(producerStats.shmBytesAvoidedOnSocket >= UInt64(png.count - Fbc2FrameCodec.headerBytes))
        let consumerStats = consumer.stats
        #expect(consumerStats.shmFramesRead >= 1)
        #expect(consumerStats.shmDigestMismatches == 0)
        #expect(consumerStats.shmStaleEpochDrops == 0)

        // Stale epoch rejection via Rust Zone-1 Fbc2FrameCodec.validate.
        guard case .droppedStaleEpoch = consumer.resolve(wireFrame, liveViewEpoch: 3) else {
            Issue.record("Expected stale epoch descriptor to be dropped")
            return
        }
        #expect(consumer.stats.shmStaleEpochDrops == 1)
    }

    @Test("Non-SHM subscriber falls back seamlessly to inline bytes")
    func nonShmSubscriberReceivesInlineBytes() throws {
        let fixture = try SocketFixture()
        defer { fixture.stop() }

        let sessionID = "sess-inline-fallback"
        let png = try Self.makeRealPNG(minBytes: 512 * 1024)
        let expectedSha = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()

        let inlineToken = try fixture.subscribe(session: sessionID, shmCapable: false)
        let inlineSocket = try fixture.attach(inlineToken)
        defer { inlineSocket.close() }

        let header = try MediaFrameHeader(
            codec: .png,
            captureKind: .settledStill,
            flags: [.keyframe, .settled],
            sessionHash: MediaFrameHeader.sessionHash(sessionID),
            generation: 2,
            seq: 1,
            ptsNs: 1_000_000,
            width: 512,
            height: 512,
            payloadLen: UInt32(png.count)
        )
        try fixture.hub.publish(MediaFrame(header: header, payload: png))

        let received = try inlineSocket.readFrame()
        #expect(!received.header.flags.contains(.shmRef))
        #expect(received.payload.count == png.count)
        let actualSha = SHA256.hash(data: received.payload).map { String(format: "%02x", $0) }.joined()
        #expect(actualSha == expectedSha)
        #expect(fixture.hub.shmTelemetry.socketFallbackFrames >= 1)
        #expect(fixture.hub.shmTelemetry.shmFramesSent == 0)
    }

    @Test("Missing CAS blob and corrupted blob trigger clean inline fallback with counters")
    func missingAndCorruptCasBlobFallBackCleanly() throws {
        let dir = URL(fileURLWithPath: "/tmp/faber-shm-fault-\(UUID().uuidString.prefix(12))")
        let shmDir = dir.appendingPathComponent("review-shm", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let channel = try ReviewShmChannel(rootURL: shmDir)
        let payload = Data((0..<(300 * 1024)).map { UInt8(($0 * 13 + 7) & 0xFF) })
        let ref = try channel.publishFrame(payload, viewEpoch: 4, fenceValue: 9, width: 64, height: 64)
        let fbc2 = try Fbc2FrameCodec.encode(
            sha256Bytes: ref.sha256Bytes,
            viewEpoch: ref.viewEpoch,
            seekEpoch: ref.seekEpoch,
            payloadLength: ref.payloadLength,
            flags: UInt16(MediaFrameFlags.keyframe.rawValue)
        )
        let header = try MediaFrameHeader(
            codec: .png,
            captureKind: .continuousVideo,
            flags: [.keyframe, .shmRef],
            sessionHash: MediaFrameHeader.sessionHash("sess-fault"),
            generation: 4,
            seq: 9,
            ptsNs: 9,
            width: 64,
            height: 64,
            payloadLen: UInt32(fbc2.count)
        )
        let descriptor = MediaFrame(header: header, payload: fbc2)
        let consumer = ReviewShmFrameConsumer(rootURL: shmDir, logsDirectory: dir.appendingPathComponent("logs"))

        // 1. Corrupt one byte on disk -> digest mismatch fallback.
        let prefix = String(ref.sha256Hex.prefix(2))
        let blobURL = shmDir.appendingPathComponent("sha256").appendingPathComponent(prefix).appendingPathComponent(ref.sha256Hex)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: blobURL.path)
        var corrupted = try Data(contentsOf: blobURL)
        corrupted[0] ^= 0xFF
        try corrupted.write(to: blobURL)

        guard case .requestInlineFallback = consumer.resolve(descriptor, liveViewEpoch: 4) else {
            Issue.record("Expected digest mismatch to request inline fallback")
            return
        }
        #expect(consumer.stats.shmDigestMismatches == 1)

        // 2. Delete blob -> missing blob fallback.
        try FileManager.default.removeItem(at: blobURL)
        guard case .requestInlineFallback = consumer.resolve(descriptor, liveViewEpoch: 4) else {
            Issue.record("Expected missing CAS blob to request inline fallback")
            return
        }
        #expect(consumer.stats.shmMissingBlobFallbacks == 1)

        // 3. Current FBM1 generation (4) carrying a mismatched FBC2 epoch (9) requests inline fallback
        // instead of dropping silently.
        let mismatchedFbc2 = try Fbc2FrameCodec.encode(
            sha256Bytes: ref.sha256Bytes,
            viewEpoch: 9,
            seekEpoch: ref.seekEpoch,
            payloadLength: ref.payloadLength,
            flags: UInt16(MediaFrameFlags.keyframe.rawValue)
        )
        let mismatchedDescriptor = MediaFrame(header: header, payload: mismatchedFbc2)
        guard case .requestInlineFallback = consumer.resolve(mismatchedDescriptor, liveViewEpoch: 4) else {
            Issue.record("Expected current FBM1 generation with mismatched FBC2 epoch to request inline fallback")
            return
        }
        #expect(consumer.stats.shmDigestMismatches == 2)
    }

    @Test("daemon.health surfaces live SHM telemetry counters")
    func daemonHealthSurfacesShmTelemetry() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-shm-health-\(UUID().uuidString.prefix(12))")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        defer { router.media.stop() }

        let health = try router.handle("daemon.health", nil)
        guard case .object(let fields) = health,
              let shmVal = fields["shm"] else {
            Issue.record("Expected daemon.health to include shm telemetry object")
            return
        }
        let shm = try shmVal.decode(ShmTelemetrySnapshot.self)
        #expect(shm.shmFramesSent == 0)
        #expect(shm.shmBytesAvoidedOnSocket == 0)
        #expect(shm.socketFallbackFrames == 0)
    }
}
