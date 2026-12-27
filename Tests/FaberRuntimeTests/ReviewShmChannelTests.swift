import CryptoKit
@testable import FaberRuntime
import Foundation
import Testing

@Suite("review-shm Zero-Copy Frame Channel & FBC2 Header Tests")
struct ReviewShmChannelTests {
    private static func makeTempDir(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-shm-swift-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Round-trips >256 KiB frame via BLAKE3 Merkle CAS + 128B Fbm2Slot SPSC ring")
    func roundTripLargeFrameAndMerkleLeafVerification() throws {
        let dir = try Self.makeTempDir("roundtrip")
        defer { try? FileManager.default.removeItem(at: dir) }

        let channel = try ReviewShmChannel(rootURL: dir)
        let payloadSize = ReviewShmChannel.defaultThresholdBytes + 17_321
        let frameData = Data((0..<payloadSize).map { UInt8(($0 * 37 + 13) & 0xFF) })
        let expectedHex = SHA256.hash(data: frameData).map { String(format: "%02x", $0) }.joined()

        let ref = try channel.publishFrame(
            frameData,
            viewEpoch: 1,
            fenceValue: 42,
            width: 1920,
            height: 1080,
            pixelFormat: 1,
            flags: 0x1,
            timestampNs: 123_456_789
        )
        #expect(ref.sha256Hex == expectedHex)
        #expect(ref.payloadLength == UInt64(payloadSize))
        #expect(ref.viewEpoch == 1)
        #expect(ref.fenceValue == 42)
        #expect(ref.width == 1920)
        #expect(ref.height == 1080)
        #expect(!ref.deduplicated)

        // Deduplicating the exact same frame keeps canonical SHA-256 identity intact.
        let ref2 = try channel.publishFrame(
            frameData,
            viewEpoch: 2,
            fenceValue: 43,
            width: 1920,
            height: 1080
        )
        #expect(ref2.deduplicated)
        #expect(ref2.sha256Hex == expectedHex)
        #expect(ref2.viewEpoch == 2)

        let latest = try #require(channel.latestFrameRef())
        #expect(latest.sha256Hex == expectedHex)
        #expect(latest.viewEpoch == 2)
        #expect(latest.fenceValue == 43)

        let restored = try channel.readFullFrame(ref: latest, verifyDigest: true)
        #expect(restored == frameData)

        // Partial byte-range read across 64 KiB Merkle leaf boundary.
        let leafSize = ReviewShmChannel.leafBytes
        let midSlice = try channel.readRange(
            sha256Bytes: latest.sha256Bytes,
            offset: UInt64(leafSize - 16),
            length: 64
        )
        #expect(midSlice == frameData[(leafSize - 16)..<(leafSize + 48)])

        // BLAKE3 Merkle leaf check passes on original chunk and rejects 1-bit tamper.
        let leaf0 = frameData.subdata(in: 0..<leafSize)
        #expect(channel.verifyLeaf(sha256Bytes: latest.sha256Bytes, leafIndex: 0, bytes: leaf0))
        var tampered = leaf0
        tampered[128] ^= 0x01
        #expect(!channel.verifyLeaf(sha256Bytes: latest.sha256Bytes, leafIndex: 0, bytes: tampered))
    }

    @Test("Enforces monotonic seek epoch and rejects stale ring commits fail-closed")
    func rejectsStaleEpochCommit() throws {
        let dir = try Self.makeTempDir("stale")
        defer { try? FileManager.default.removeItem(at: dir) }

        let channel = try ReviewShmChannel(rootURL: dir)
        #expect(channel.advanceSeek(to: 10) == 10)
        #expect(channel.advanceSeek(to: 4) == 10)

        let payload = Data("stale-frame".utf8)
        #expect(throws: ReviewShmError.self) {
            _ = try channel.publishFrame(payload, viewEpoch: 4, fenceValue: 1)
        }
    }

    @Test("Encodes and validates 64-byte FBC2 frame headers")
    func fbc2HeaderValidation() throws {
        let sha = Array(repeating: UInt8(0xAB), count: 32)
        let otherSha = Array(repeating: UInt8(0xCD), count: 32)
        let zeroSha = Array(repeating: UInt8(0x00), count: 32)

        let headerData = try Fbc2FrameCodec.encode(
            sha256Bytes: sha,
            viewEpoch: 7,
            seekEpoch: 7,
            payloadLength: 4096,
            flags: 1
        )
        #expect(headerData.count == Fbc2FrameCodec.headerBytes)
        #expect(headerData.starts(with: Data("FBC2".utf8)))

        #expect(try Fbc2FrameCodec.validate(headerBytes: headerData, expectedSha256Bytes: sha, liveViewEpoch: 7) == .accept)
        #expect(try Fbc2FrameCodec.validate(headerBytes: headerData, expectedSha256Bytes: otherSha, liveViewEpoch: 7) == .rejectStaleRevision)
        #expect(try Fbc2FrameCodec.validate(headerBytes: headerData, expectedSha256Bytes: sha, liveViewEpoch: 8) == .rejectStaleEpoch)
        #expect(try Fbc2FrameCodec.validate(headerBytes: headerData, expectedSha256Bytes: zeroSha, liveViewEpoch: 7) == .rejectZeroSha)

        // Optional expectedSha256Bytes: checks non-zero header SHA and live epoch only.
        #expect(try Fbc2FrameCodec.validate(headerBytes: headerData, liveViewEpoch: 7) == .accept)
        #expect(try Fbc2FrameCodec.validate(headerBytes: headerData, expectedSha256Bytes: nil, liveViewEpoch: 8) == .rejectStaleEpoch)
        let zeroHeaderData = try Fbc2FrameCodec.encode(
            sha256Bytes: zeroSha,
            viewEpoch: 7,
            seekEpoch: 7,
            payloadLength: 4096,
            flags: 1
        )
        #expect(try Fbc2FrameCodec.validate(headerBytes: zeroHeaderData, expectedSha256Bytes: nil, liveViewEpoch: 7) == .rejectZeroSha)
        #expect(throws: ReviewShmError.self) {
            _ = try Fbc2FrameCodec.validate(headerBytes: headerData, expectedSha256Bytes: [0x01, 0x02], liveViewEpoch: 7)
        }
    }
}
