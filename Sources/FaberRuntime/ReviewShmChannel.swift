import CryptoKit
import FaberShm
import Foundation

public enum ReviewShmError: Error, Equatable, LocalizedError {
    case openFailed(String)
    case publishFailed(Int32)
    case ringCommitRejected(code: Int32)
    case readFailed(Int32)
    case digestMismatch(expected: String, actual: String)
    case invalidHeader(Int32)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let path): "Failed to open review-shm CAS at '\(path)'."
        case .publishFailed(let code): "review-shm CAS publish failed (code \(code))."
        case .ringCommitRejected(let code): "review-shm SPSC ring commit rejected (code \(code))."
        case .readFailed(let code): "review-shm CAS range read failed (code \(code))."
        case .digestMismatch(let expected, let actual):
            "review-shm frame digest mismatch (expected \(expected.prefix(12)), got \(actual.prefix(12)))."
        case .invalidHeader(let code): "Invalid FBC2 frame header (code \(code))."
        }
    }
}

/// Immutable descriptor returned when a frame is published to or read from `review-shm`.
public struct ReviewShmFrameRef: Equatable, Sendable {
    public let sha256Bytes: [UInt8]
    public let sha256Hex: String
    public let viewEpoch: UInt64
    public let seekEpoch: UInt64
    public let fenceValue: UInt64
    public let payloadOffset: UInt64
    public let payloadLength: UInt64
    public let width: UInt32
    public let height: UInt32
    public let pixelFormat: UInt32
    public let flags: UInt32
    public let timestampNs: UInt64
    public let deduplicated: Bool
    public let slotIndex: UInt8

    public init(
        sha256Bytes: [UInt8],
        sha256Hex: String,
        viewEpoch: UInt64,
        seekEpoch: UInt64,
        fenceValue: UInt64,
        payloadOffset: UInt64,
        payloadLength: UInt64,
        width: UInt32,
        height: UInt32,
        pixelFormat: UInt32,
        flags: UInt32,
        timestampNs: UInt64,
        deduplicated: Bool,
        slotIndex: UInt8
    ) {
        self.sha256Bytes = sha256Bytes
        self.sha256Hex = sha256Hex
        self.viewEpoch = viewEpoch
        self.seekEpoch = seekEpoch
        self.fenceValue = fenceValue
        self.payloadOffset = payloadOffset
        self.payloadLength = payloadLength
        self.width = width
        self.height = height
        self.pixelFormat = pixelFormat
        self.flags = flags
        self.timestampNs = timestampNs
        self.deduplicated = deduplicated
        self.slotIndex = slotIndex
    }
}

/// Outcome of validating a 64-byte `FBC2` frame header against expected digest & live view epoch.
public enum Fbc2AcceptDecision: Int32, Equatable, Sendable {
    case rejectZeroSha = 0
    case rejectStaleRevision = 1
    case rejectStaleEpoch = 2
    case accept = 3
}

/// Codec wrapping Rust Zone-1 `FBC2` 64-byte frame header rules via `FaberShm`.
public enum Fbc2FrameCodec {
    public static let headerBytes = 64

    public static func encode(
        sha256Bytes: [UInt8],
        viewEpoch: UInt64,
        seekEpoch: UInt64,
        payloadLength: UInt64,
        flags: UInt16 = 0
    ) throws -> Data {
        guard sha256Bytes.count == 32 else {
            throw ReviewShmError.invalidHeader(Int32(FABER_SHM_ERR_INVALID))
        }
        var out = [UInt8](repeating: 0, count: headerBytes)
        let rc = sha256Bytes.withUnsafeBufferPointer { shaPtr in
            out.withUnsafeMutableBufferPointer { outPtr in
                faber_shm_fbc2_encode_v1(
                    shaPtr.baseAddress,
                    viewEpoch,
                    seekEpoch,
                    payloadLength,
                    flags,
                    outPtr.baseAddress
                )
            }
        }
        guard rc == 0 else { throw ReviewShmError.invalidHeader(rc) }
        return Data(out)
    }

    public static func validate(
        headerBytes: Data,
        expectedSha256Bytes: [UInt8],
        liveViewEpoch: UInt64
    ) throws -> Fbc2AcceptDecision {
        guard expectedSha256Bytes.count == 32 else {
            throw ReviewShmError.invalidHeader(Int32(FABER_SHM_ERR_INVALID))
        }
        var header = FaberShmFbc2Header()
        let decodeRc = headerBytes.withUnsafeBytes { raw in
            faber_shm_fbc2_decode_v1(
                raw.bindMemory(to: UInt8.self).baseAddress,
                raw.count,
                &header
            )
        }
        guard decodeRc == 0 else { throw ReviewShmError.invalidHeader(decodeRc) }
        let verdict = expectedSha256Bytes.withUnsafeBufferPointer { expPtr in
            faber_shm_fbc2_validate_v1(&header, expPtr.baseAddress, liveViewEpoch)
        }
        return Fbc2AcceptDecision(rawValue: verdict) ?? .rejectZeroSha
    }
}

/// Host runtime wrapper over `runtime/review-shm`:
/// BLAKE3 64 KiB `.b3t` Merkle CAS + 128-byte aligned triple-buffered `Fbm2Slot` SPSC ring.
public final class ReviewShmChannel: @unchecked Sendable {
    /// Frames strictly larger than 256 KiB are routed through `review-shm` instead of control JSON sockets.
    public static let defaultThresholdBytes = 256 * 1024
    public static var leafBytes: Int { Int(faber_shm_b3t_leaf_bytes_v1()) }

    public let rootURL: URL
    private let ring: OpaquePointer
    private let cas: OpaquePointer

    public init(rootURL: URL) throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        guard let openedCas = rootURL.path.withCString({ faber_shm_cas_open_v1($0) }) else {
            throw ReviewShmError.openFailed(rootURL.path)
        }
        guard let createdRing = faber_shm_ring_create_v1() else {
            faber_shm_cas_close_v1(openedCas)
            throw ReviewShmError.openFailed(rootURL.path)
        }
        self.rootURL = rootURL
        self.cas = openedCas
        self.ring = createdRing
    }

    deinit {
        faber_shm_ring_destroy_v1(ring)
        faber_shm_cas_close_v1(cas)
    }

    @discardableResult
    public func advanceSeek(to epoch: UInt64) -> UInt64 {
        faber_shm_ring_advance_seek_v1(ring, epoch)
    }

    /// Publishes frame bytes into the immutable CAS (`.b3t` Merkle sidecar optional) and commits
    /// a 128-byte `Fbm2Slot` entry into the SPSC ring.
    public func publishFrame(
        _ payload: Data,
        viewEpoch: UInt64,
        fenceValue: UInt64,
        width: UInt32 = 0,
        height: UInt32 = 0,
        pixelFormat: UInt32 = 0,
        flags: UInt32 = 0,
        timestampNs: UInt64 = 0,
        fenceElapsedUs: UInt64 = 100,
        fenceTimeoutUs: UInt64 = 100_000,
        writeB3t: Bool = true
    ) throws -> ReviewShmFrameRef {
        var sha = [UInt8](repeating: 0, count: 32)
        var dedup: UInt8 = 0
        let pubRc = payload.withUnsafeBytes { raw in
            sha.withUnsafeMutableBufferPointer { shaPtr in
                faber_shm_cas_publish_frame_v1(
                    cas,
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    raw.count,
                    writeB3t,
                    shaPtr.baseAddress,
                    &dedup
                )
            }
        }
        guard pubRc == 0 else {
            throw ReviewShmError.publishFailed(pubRc)
        }

        let committedEpoch = advanceSeek(to: viewEpoch)
        let commitRc = sha.withUnsafeBufferPointer { shaPtr in
            faber_shm_ring_publish_frame_v1(
                ring,
                shaPtr.baseAddress,
                committedEpoch,
                fenceValue,
                0,
                UInt64(payload.count),
                width,
                height,
                pixelFormat,
                flags,
                timestampNs,
                fenceElapsedUs,
                fenceTimeoutUs,
                viewEpoch
            )
        }
        guard commitRc == FABER_SHM_COMMIT_SWAP_SPARE else {
            throw ReviewShmError.ringCommitRejected(code: commitRc)
        }

        let hex = sha.map { String(format: "%02x", $0) }.joined()
        var slot = FaberShmSlotSnapshot()
        _ = faber_shm_ring_read_latest_v1(ring, &slot)
        return ReviewShmFrameRef(
            sha256Bytes: sha,
            sha256Hex: hex,
            viewEpoch: slot.view_epoch,
            seekEpoch: slot.seek_epoch,
            fenceValue: slot.fence_value,
            payloadOffset: slot.payload_offset,
            payloadLength: slot.payload_len,
            width: slot.width,
            height: slot.height,
            pixelFormat: slot.pixel_format,
            flags: slot.flags,
            timestampNs: slot.timestamp_ns,
            deduplicated: dedup != 0,
            slotIndex: slot.slot_index
        )
    }

    public func latestFrameRef() -> ReviewShmFrameRef? {
        var slot = FaberShmSlotSnapshot()
        let rc = faber_shm_ring_read_latest_v1(ring, &slot)
        guard rc == 1 else { return nil }
        let sha = withUnsafeBytes(of: slot.artifact_sha256) { Array($0) }
        let hex = sha.map { String(format: "%02x", $0) }.joined()
        return ReviewShmFrameRef(
            sha256Bytes: sha,
            sha256Hex: hex,
            viewEpoch: slot.view_epoch,
            seekEpoch: slot.seek_epoch,
            fenceValue: slot.fence_value,
            payloadOffset: slot.payload_offset,
            payloadLength: slot.payload_len,
            width: slot.width,
            height: slot.height,
            pixelFormat: slot.pixel_format,
            flags: slot.flags,
            timestampNs: slot.timestamp_ns,
            deduplicated: false,
            slotIndex: slot.slot_index
        )
    }

    public func readRange(sha256Bytes: [UInt8], offset: UInt64, length: UInt64) throws -> Data {
        guard sha256Bytes.count == 32, let lenInt = Int(exactly: length) else {
            throw ReviewShmError.readFailed(Int32(FABER_SHM_ERR_BOUNDS))
        }
        var buffer = [UInt8](repeating: 0, count: lenInt)
        let rc = sha256Bytes.withUnsafeBufferPointer { shaPtr in
            buffer.withUnsafeMutableBufferPointer { bufPtr in
                faber_shm_cas_read_range_v1(
                    cas,
                    shaPtr.baseAddress,
                    offset,
                    length,
                    bufPtr.baseAddress
                )
            }
        }
        guard rc == 0 else {
            throw ReviewShmError.readFailed(rc)
        }
        return Data(buffer)
    }

    public func readFullFrame(ref: ReviewShmFrameRef, verifyDigest: Bool = true) throws -> Data {
        let data = try readRange(sha256Bytes: ref.sha256Bytes, offset: ref.payloadOffset, length: ref.payloadLength)
        if verifyDigest {
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if actual != ref.sha256Hex {
                throw ReviewShmError.digestMismatch(expected: ref.sha256Hex, actual: actual)
            }
        }
        return data
    }

    public func verifyLeaf(sha256Bytes: [UInt8], leafIndex: UInt64, bytes: Data) -> Bool {
        guard sha256Bytes.count == 32 else { return false }
        let rc = sha256Bytes.withUnsafeBufferPointer { shaPtr in
            bytes.withUnsafeBytes { raw in
                faber_shm_cas_verify_leaf_v1(
                    cas,
                    shaPtr.baseAddress,
                    leafIndex,
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    raw.count
                )
            }
        }
        return rc == 1
    }
}
