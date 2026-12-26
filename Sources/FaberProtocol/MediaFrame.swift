import Foundation

public enum MediaCodec: UInt8, Hashable, Sendable {
    case png = 1
    case jpeg = 2
    case h264AnnexB = 3
}

/// JSON uses the descriptive name. The binary media channel uses one byte.
public enum CaptureKind: String, Codable, Hashable, Sendable {
    case continuousVideo, sampledPreview, settledStill

    fileprivate var wireValue: UInt8 {
        switch self {
        case .continuousVideo: 1
        case .sampledPreview: 2
        case .settledStill: 3
        }
    }

    fileprivate init?(wireValue: UInt8) {
        switch wireValue {
        case 1: self = .continuousVideo
        case 2: self = .sampledPreview
        case 3: self = .settledStill
        default: return nil
        }
    }
}

public struct MediaFrameFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let keyframe = Self(rawValue: 0x01)
    public static let settled = Self(rawValue: 0x02)
    /// Payload contains a 64-byte `FBC2` shared-memory CAS descriptor instead of raw media bytes.
    public static let shmRef = Self(rawValue: 0x04)
}

/// A validated FBM1 v1 header. The magic is a literal ASCII FourCC.
/// All multi-byte numeric fields after it are little endian.
public struct MediaFrameHeader: Hashable, Sendable {
    public static let magic: UInt32 = 0x46424D31
    public static let version: UInt8 = 1
    public static let byteCount = 48
    public static let shmDescriptorByteCount = 64
    public static let maxPayloadSize = 32 * 1_024 * 1_024

    public let codec: MediaCodec
    public let captureKind: CaptureKind
    public let flags: MediaFrameFlags
    public let sessionHash: UInt64
    public let generation: UInt64
    public let seq: UInt64
    public let ptsNs: UInt64
    public let width: UInt16
    public let height: UInt16
    public let payloadLen: UInt32

    public init(
        codec: MediaCodec, captureKind: CaptureKind, flags: MediaFrameFlags = [],
        sessionHash: UInt64, generation: UInt64, seq: UInt64, ptsNs: UInt64,
        width: UInt16, height: UInt16, payloadLen: UInt32
    ) throws {
        guard width != 0, height != 0, flags.isSubset(of: [.keyframe, .settled, .shmRef])
        else { throw WireCodecError.invalidMediaHeader }
        guard payloadLen > 0 else { throw WireCodecError.invalidLength }
        guard !flags.contains(.shmRef) || payloadLen == UInt32(Self.shmDescriptorByteCount)
        else { throw WireCodecError.invalidMediaHeader }
        guard payloadLen <= Self.maxPayloadSize else { throw WireCodecError.payloadTooLarge }
        self.codec = codec
        self.captureKind = captureKind
        self.flags = flags
        self.sessionHash = sessionHash
        self.generation = generation
        self.seq = seq
        self.ptsNs = ptsNs
        self.width = width
        self.height = height
        self.payloadLen = payloadLen
    }

    /// FNV-1a over the exact UTF-8 bytes of the session ID.
    public static func sessionHash(_ sessionID: String) -> UInt64 {
        sessionID.utf8.reduce(0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
    }

    public func encoded() -> Data {
        var data = Data(capacity: Self.byteCount)
        func append<T: FixedWidthInteger>(_ bits: T) {
            withUnsafeBytes(of: bits) { data.append(contentsOf: $0) }
        }
        append(Self.magic.bigEndian)
        data.append(contentsOf: [Self.version, codec.rawValue, captureKind.wireValue, flags.rawValue])
        append(sessionHash.littleEndian)
        append(generation.littleEndian)
        append(seq.littleEndian)
        append(ptsNs.littleEndian)
        append(width.littleEndian)
        append(height.littleEndian)
        append(payloadLen.littleEndian)
        return data
    }

    public static func decode(_ header: Data) throws -> Self {
        guard header.count >= byteCount else { throw WireCodecError.incompleteFrame }
        guard header.count == byteCount else { throw WireCodecError.trailingBytes }
        return try header.withUnsafeBytes { bytes in
            guard bytes.loadUnaligned(as: UInt32.self).bigEndian == magic, bytes[4] == version,
                  let codec = MediaCodec(rawValue: bytes[5]), let kind = CaptureKind(wireValue: bytes[6])
            else { throw WireCodecError.invalidMediaHeader }
            func read<T: FixedWidthInteger>(_ offset: Int) -> T {
                bytes.loadUnaligned(fromByteOffset: offset, as: T.self).littleEndian
            }
            return try Self(
                codec: codec, captureKind: kind, flags: MediaFrameFlags(rawValue: bytes[7]),
                sessionHash: read(8), generation: read(16), seq: read(24), ptsNs: read(32),
                width: read(40), height: read(42), payloadLen: read(44)
            )
        }
    }
}

public struct MediaFrame: Equatable, Sendable {
    public let header: MediaFrameHeader
    public let payload: Data

    public init(header: MediaFrameHeader, payload: Data) {
        self.header = header
        self.payload = payload
    }
}

public enum MediaFrameCodec: WireCodec {
    public static let headerSize = MediaFrameHeader.byteCount

    public static func encode(_ frame: MediaFrame) throws -> Data {
        guard frame.header.payloadLen == frame.payload.count else { throw WireCodecError.invalidLength }
        var data = frame.header.encoded()
        data.append(frame.payload)
        return data
    }

    public static func decode(_ frame: Data) throws -> MediaFrame {
        try decodeExact(frame)
    }

    public static func decodeNext(from buffer: inout Data) throws -> MediaFrame? {
        guard buffer.count >= headerSize else { return nil }
        let header = try MediaFrameHeader.decode(buffer.prefix(headerSize))
        let count = Int(header.payloadLen)
        guard buffer.count >= headerSize + count else { return nil }
        let payload = Data(buffer.dropFirst(headerSize).prefix(count))
        buffer.removeFirst(headerSize + count)
        return MediaFrame(header: header, payload: payload)
    }
}
