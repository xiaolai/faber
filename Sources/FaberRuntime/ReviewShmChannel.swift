import CryptoKit
import FaberProtocol
import FaberShm
import Foundation
import Synchronization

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

/// Decoded 64-byte `FBC2` frame header payload carried inside `.shmRef` `FBM1` media frames.
public struct Fbc2DecodedHeader: Equatable, Sendable {
    public let sha256Bytes: [UInt8]
    public let sha256Hex: String
    public let viewEpoch: UInt64
    public let seekEpoch: UInt64
    public let payloadLength: UInt64
    public let flags: UInt16

    public init(
        sha256Bytes: [UInt8],
        sha256Hex: String,
        viewEpoch: UInt64,
        seekEpoch: UInt64,
        payloadLength: UInt64,
        flags: UInt16
    ) {
        self.sha256Bytes = sha256Bytes
        self.sha256Hex = sha256Hex
        self.viewEpoch = viewEpoch
        self.seekEpoch = seekEpoch
        self.payloadLength = payloadLength
        self.flags = flags
    }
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

    public static func decode(_ headerBytes: Data) throws -> Fbc2DecodedHeader {
        var header = FaberShmFbc2Header()
        let decodeRc = headerBytes.withUnsafeBytes { raw in
            faber_shm_fbc2_decode_v1(
                raw.bindMemory(to: UInt8.self).baseAddress,
                raw.count,
                &header
            )
        }
        guard decodeRc == 0 else { throw ReviewShmError.invalidHeader(decodeRc) }
        let sha = withUnsafeBytes(of: header.artifact_sha256) { Array($0) }
        let hex = sha.map { String(format: "%02x", $0) }.joined()
        return Fbc2DecodedHeader(
            sha256Bytes: sha,
            sha256Hex: hex,
            viewEpoch: header.view_epoch,
            seekEpoch: header.seek_epoch,
            payloadLength: header.payload_len,
            flags: header.flags
        )
    }

    /// Validates a 64-byte `FBC2` frame header against `liveViewEpoch` and, when supplied,
    /// an external `expectedSha256Bytes` digest.
    ///
    /// When `expectedSha256Bytes` is `nil`, the header's embedded SHA-256 is forwarded solely
    /// so `faber_shm_fbc2_validate_v1` enforces non-zero SHA and live-epoch checks without
    /// implying digest authenticity; callers resolving a frame must still verify the CAS blob
    /// bytes against `decoded.sha256Bytes` (see `ReviewShmFrameConsumer.resolve`).
    public static func validate(
        headerBytes: Data,
        expectedSha256Bytes: [UInt8]? = nil,
        liveViewEpoch: UInt64
    ) throws -> Fbc2AcceptDecision {
        if let expectedSha256Bytes, expectedSha256Bytes.count != 32 {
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
        let shaToCheck = expectedSha256Bytes ?? withUnsafeBytes(of: header.artifact_sha256) { Array($0) }
        let verdict = shaToCheck.withUnsafeBufferPointer { expPtr in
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
    /// Configured `review-shm` CAS cap (`FABER_REVIEW_SHM_MAX_BYTES`, default 512 MiB).
    public static var configuredMaxBytes: UInt64 { faber_shm_cas_default_max_bytes_v1() }

    public let rootURL: URL
    private let ring: OpaquePointer?
    private let cas: OpaquePointer
    private let ringLock = Mutex(())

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

    /// Opens an existing `review-shm` CAS root for consumer reads without allocating a writer ring
    /// or creating a missing directory tree.
    public init(readOnlyRootURL: URL) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: readOnlyRootURL.path, isDirectory: &isDir),
              isDir.boolValue,
              FileManager.default.fileExists(
                  atPath: readOnlyRootURL.appendingPathComponent("sha256", isDirectory: true).path,
                  isDirectory: &isDir
              ),
              isDir.boolValue else {
            throw ReviewShmError.openFailed(readOnlyRootURL.path)
        }
        guard let openedCas = readOnlyRootURL.path.withCString({ faber_shm_cas_open_v1($0) }) else {
            throw ReviewShmError.openFailed(readOnlyRootURL.path)
        }
        self.rootURL = readOnlyRootURL
        self.cas = openedCas
        self.ring = nil
    }

    deinit {
        if let ring {
            faber_shm_ring_destroy_v1(ring)
        }
        faber_shm_cas_close_v1(cas)
    }

    @discardableResult
    public func advanceSeek(to epoch: UInt64) -> UInt64 {
        guard let ring else { return epoch }
        return ringLock.withLock { _ in faber_shm_ring_advance_seek_v1(ring, epoch) }
    }

    /// Publishes frame bytes into the immutable CAS (`.b3t` Merkle sidecar and `fsync` optional)
    /// and commits a 128-byte `Fbm2Slot` entry into the SPSC ring.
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
        writeB3t: Bool = true,
        durable: Bool = true
    ) throws -> ReviewShmFrameRef {
        var sha = [UInt8](repeating: 0, count: 32)
        var dedup: UInt8 = 0
        let pubRc = payload.withUnsafeBytes { raw in
            sha.withUnsafeMutableBufferPointer { shaPtr in
                faber_shm_cas_publish_frame_ext_v1(
                    cas,
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    raw.count,
                    writeB3t,
                    durable,
                    shaPtr.baseAddress,
                    &dedup
                )
            }
        }
        guard pubRc == 0 else {
            throw ReviewShmError.publishFailed(pubRc)
        }

        guard let ring else {
            throw ReviewShmError.openFailed(rootURL.path)
        }
        let slot: FaberShmSlotSnapshot = try ringLock.withLock { _ in
            let committedEpoch = faber_shm_ring_advance_seek_v1(ring, viewEpoch)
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
            var snapshot = FaberShmSlotSnapshot()
            _ = faber_shm_ring_read_latest_v1(ring, &snapshot)
            return snapshot
        }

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
            deduplicated: dedup != 0,
            slotIndex: slot.slot_index
        )
    }

    public func latestFrameRef() -> ReviewShmFrameRef? {
        guard let ring else { return nil }
        var slot = FaberShmSlotSnapshot()
        let rc = ringLock.withLock { _ in faber_shm_ring_read_latest_v1(ring, &slot) }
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

    public func readFullFrame(
        sha256Bytes: [UInt8],
        offset: UInt64 = 0,
        length: UInt64,
        verifyDigest: Bool = true
    ) throws -> Data {
        let data = try readRange(sha256Bytes: sha256Bytes, offset: offset, length: length)
        if verifyDigest {
            let expectedHex = sha256Bytes.map { String(format: "%02x", $0) }.joined()
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if actual != expectedHex {
                throw ReviewShmError.digestMismatch(expected: expectedHex, actual: actual)
            }
        }
        return data
    }

    public func readFullFrame(ref: ReviewShmFrameRef, verifyDigest: Bool = true) throws -> Data {
        try readFullFrame(
            sha256Bytes: ref.sha256Bytes,
            offset: ref.payloadOffset,
            length: ref.payloadLength,
            verifyDigest: verifyDigest
        )
    }

    /// Pins `sha256Bytes` (32 bytes) so CAS GC never evicts its blob or `.b3t` sidecar.
    public func pin(_ sha256Bytes: [UInt8]) {
        guard sha256Bytes.count == 32 else { return }
        _ = sha256Bytes.withUnsafeBufferPointer { ptr in
            faber_shm_cas_pin_v1(cas, ptr.baseAddress)
        }
    }

    /// Releases one pin reference on `sha256Bytes` (32 bytes).
    public func unpin(_ sha256Bytes: [UInt8]) {
        guard sha256Bytes.count == 32 else { return }
        _ = sha256Bytes.withUnsafeBufferPointer { ptr in
            faber_shm_cas_unpin_v1(cas, ptr.baseAddress)
        }
    }

    /// Prunes oldest unpinned `sha256/*` blobs and matching `.b3t` sidecars down to `maxBytes`,
    /// preserving both internal `pin()` entries and `protectedDigests`.
    /// Returns the number of reclaimed bytes.
    @discardableResult
    public func prune(
        maxBytes: UInt64 = ReviewShmChannel.configuredMaxBytes,
        protectedDigests: [[UInt8]] = []
    ) throws -> UInt64 {
        let validDigests = protectedDigests.filter { $0.count == 32 }
        var packed = [UInt8]()
        packed.reserveCapacity(validDigests.count * 32)
        for digest in validDigests {
            packed.append(contentsOf: digest)
        }
        var reclaimed: UInt64 = 0
        let rc: Int32
        if packed.isEmpty {
            rc = faber_shm_cas_prune_v1(cas, maxBytes, &reclaimed)
        } else {
            rc = packed.withUnsafeBufferPointer { ptr in
                faber_shm_cas_prune_protected_v1(cas, maxBytes, ptr.baseAddress, validDigests.count, &reclaimed)
            }
        }
        guard rc == 0 else {
            throw ReviewShmError.readFailed(rc)
        }
        return reclaimed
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

/// Resolution outcome when a local media consumer decodes an `.shmRef` `FBM1` frame.
public enum ShmFrameResolution: Sendable {
    case resolved(MediaFrame)
    case droppedStaleEpoch
    case requestInlineFallback(reason: String)
}

/// Consumer-side resolver reusing a read-only `ReviewShmChannel` handle over `<daemon>/review-shm`
/// and tracking read/mismatch/stale-epoch/fallback telemetry.
public final class ReviewShmFrameConsumer: @unchecked Sendable {
    public let rootURL: URL
    public let logsDirectory: URL?

    private struct State {
        var channel: ReviewShmChannel?
        var shmFramesRead: UInt64 = 0
        var shmDigestMismatches: UInt64 = 0
        var shmStaleEpochDrops: UInt64 = 0
        var shmMissingBlobFallbacks: UInt64 = 0
    }

    private let state = Mutex(State())

    public init(rootURL: URL, logsDirectory: URL? = nil) {
        self.rootURL = rootURL
        self.logsDirectory = logsDirectory
    }

    public var stats: ShmTelemetrySnapshot {
        state.withLock {
            ShmTelemetrySnapshot(
                shmFramesRead: $0.shmFramesRead,
                shmDigestMismatches: $0.shmDigestMismatches,
                shmStaleEpochDrops: $0.shmStaleEpochDrops,
                shmMissingBlobFallbacks: $0.shmMissingBlobFallbacks
            )
        }
    }

    public func resolve(_ frame: MediaFrame, liveViewEpoch: UInt64) -> ShmFrameResolution {
        guard frame.header.flags.contains(.shmRef) else {
            return .resolved(frame)
        }
        let decoded: Fbc2DecodedHeader
        do {
            decoded = try Fbc2FrameCodec.decode(frame.payload)
            // Omit expectedSha256Bytes so validate checks zero-SHA and liveViewEpoch only;
            // CAS blob SHA-256 verification runs against `decoded.sha256Bytes` below.
            let decision = try Fbc2FrameCodec.validate(
                headerBytes: frame.payload,
                expectedSha256Bytes: nil,
                liveViewEpoch: liveViewEpoch
            )
            switch decision {
            case .accept:
                break
            case .rejectStaleEpoch:
                if frame.header.generation < liveViewEpoch {
                    state.withLock { $0.shmStaleEpochDrops &+= 1 }
                    return .droppedStaleEpoch
                }
                // Current FBM1 generation carrying a mismatched FBC2 epoch is corrupt/out-of-sync;
                // recover via inline keyframe fallback instead of stalling silently.
                state.withLock { $0.shmDigestMismatches &+= 1 }
                let msg = "FBC2 epoch mismatch on current FBM1 generation=\(frame.header.generation) (descriptor=\(decoded.viewEpoch), live=\(liveViewEpoch))"
                FaberErrorLog.log(level: .warn, source: .app, component: "review.shm", message: msg, directory: logsDirectory)
                return .requestInlineFallback(reason: msg)
            case .rejectZeroSha, .rejectStaleRevision:
                state.withLock { $0.shmDigestMismatches &+= 1 }
                let msg = "FBC2 descriptor validation rejected (\(decision)) for session frame seq=\(frame.header.seq)"
                FaberErrorLog.log(level: .warn, source: .app, component: "review.shm", message: msg, directory: logsDirectory)
                return .requestInlineFallback(reason: msg)
            }
        } catch {
            state.withLock { $0.shmDigestMismatches &+= 1 }
            let msg = "Failed to decode FBC2 SHM descriptor: \(error.localizedDescription)"
            FaberErrorLog.log(level: .warn, source: .app, component: "review.shm", message: msg, directory: logsDirectory)
            return .requestInlineFallback(reason: msg)
        }

        let payloadLength = decoded.payloadLength
        guard payloadLength > 0, payloadLength <= UInt64(MediaFrameHeader.maxPayloadSize) else {
            state.withLock { $0.shmDigestMismatches &+= 1 }
            let msg = "Invalid SHM descriptor payload length (\(payloadLength))."
            FaberErrorLog.log(level: .warn, source: .app, component: "review.shm", message: msg, directory: logsDirectory)
            return .requestInlineFallback(reason: msg)
        }

        let payload: Data
        do {
            let channel = try openOrReuseChannel()
            payload = try channel.readFullFrame(
                sha256Bytes: decoded.sha256Bytes,
                offset: 0,
                length: payloadLength,
                verifyDigest: true
            )
        } catch let shmErr as ReviewShmError {
            switch shmErr {
            case .digestMismatch:
                state.withLock { $0.shmDigestMismatches &+= 1 }
            case .openFailed, .readFailed, .publishFailed, .ringCommitRejected, .invalidHeader:
                state.withLock { $0.shmMissingBlobFallbacks &+= 1 }
            }
            let msg = "SHM CAS read fallback triggered for \(decoded.sha256Hex.prefix(12)): \(shmErr.localizedDescription)"
            FaberErrorLog.log(level: .warn, source: .app, component: "review.shm", message: msg, directory: logsDirectory)
            return .requestInlineFallback(reason: msg)
        } catch {
            state.withLock { $0.shmMissingBlobFallbacks &+= 1 }
            let msg = "SHM CAS read fallback triggered for \(decoded.sha256Hex.prefix(12)): \(error.localizedDescription)"
            FaberErrorLog.log(level: .warn, source: .app, component: "review.shm", message: msg, directory: logsDirectory)
            return .requestInlineFallback(reason: msg)
        }

        do {
            let inlineHeader = try MediaFrameHeader(
                codec: frame.header.codec,
                captureKind: frame.header.captureKind,
                flags: frame.header.flags.subtracting(.shmRef),
                sessionHash: frame.header.sessionHash,
                generation: frame.header.generation,
                seq: frame.header.seq,
                ptsNs: frame.header.ptsNs,
                width: frame.header.width,
                height: frame.header.height,
                payloadLen: UInt32(payload.count)
            )
            state.withLock { $0.shmFramesRead &+= 1 }
            return .resolved(MediaFrame(header: inlineHeader, payload: payload))
        } catch {
            state.withLock { $0.shmDigestMismatches &+= 1 }
            let msg = "Resolved SHM frame header invalid: \(error.localizedDescription)"
            FaberErrorLog.log(level: .warn, source: .app, component: "review.shm", message: msg, directory: logsDirectory)
            return .requestInlineFallback(reason: msg)
        }
    }

    private func openOrReuseChannel() throws -> ReviewShmChannel {
        try state.withLock { state in
            if let existing = state.channel {
                return existing
            }
            let opened = try ReviewShmChannel(readOnlyRootURL: rootURL)
            state.channel = opened
            return opened
        }
    }
}
