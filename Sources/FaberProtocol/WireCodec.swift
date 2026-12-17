import Foundation

public enum WireCodecError: Error, Equatable, Sendable {
    case incompleteFrame
    case trailingBytes
    case invalidLength
    case payloadTooLarge
    case invalidRPC
    case invalidMediaHeader
}

/// Shared stream framing. A partial read leaves the entire buffer untouched.
/// Callers can reject oversized declarations as soon as the prefix arrives.
protocol WireCodec {
    associatedtype Message
    static var headerSize: Int { get }
    static func decodeNext(from buffer: inout Data) throws -> Message?
}

extension WireCodec {
    static func decodeExact(_ frame: Data) throws -> Message {
        var buffer = frame
        guard let message = try decodeNext(from: &buffer) else { throw WireCodecError.incompleteFrame }
        guard buffer.isEmpty else { throw WireCodecError.trailingBytes }
        return message
    }
}
