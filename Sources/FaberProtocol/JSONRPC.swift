import Foundation

public struct JSONRPCError: Error, LocalizedError, Hashable, Sendable {
    public let code: Int
    public let message: String
    public let data: JSONValue?

    public var errorDescription: String? {
        message.isEmpty ? "JSON-RPC error \(code)." : message
    }

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

/// A missing request ID indicates a notification. An explicit JSON null ID
/// or result remains `.null` and is never conflated with a missing member.
public enum JSONRPCMessage: Codable, Hashable, Sendable {
    case request(id: JSONValue? = nil, method: String, params: JSONValue? = nil)
    case result(id: JSONValue, value: JSONValue)
    case error(id: JSONValue, error: JSONRPCError)
    case batch([JSONRPCMessage])

    public init(from decoder: Decoder) throws {
        try self.init(json: JSONValue(from: decoder))
    }

    private init(json: JSONValue) throws {
        if case .array(let batch) = json {
            self = .batch(try batch.map { member in
                guard case .object = member else { throw WireCodecError.invalidRPC }
                return try Self(json: member)
            })
            try validate()
            return
        }
        guard case .object(let fields) = json, fields["jsonrpc"] == .string("2.0")
        else { throw WireCodecError.invalidRPC }
        if let method = fields["method"] {
            guard case .string(let name) = method, fields["result"] == nil, fields["error"] == nil
            else { throw WireCodecError.invalidRPC }
            self = .request(id: fields["id"], method: name, params: fields["params"])
        } else {
            guard let id = fields["id"], fields["params"] == nil else { throw WireCodecError.invalidRPC }
            if let result = fields["result"], fields["error"] == nil {
                self = .result(id: id, value: result)
            } else if fields["result"] == nil, case .object(let error) = fields["error"],
                      case .integer(let code) = error["code"], case .string(let message) = error["message"] {
                self = .error(id: id, error: .init(code: Int(code), message: message, data: error["data"]))
            } else {
                throw WireCodecError.invalidRPC
            }
        }
        try validate()
    }

    private func validate() throws {
        let id: JSONValue?
        switch self {
        case .request(let requestID, let method, let params):
            guard !method.isEmpty else { throw WireCodecError.invalidRPC }
            switch params {
            case .none, .array, .object: break
            default: throw WireCodecError.invalidRPC
            }
            id = requestID
        case .result(let responseID, _), .error(let responseID, _):
            id = responseID
        case .batch(let messages):
            guard let first = messages.first else { throw WireCodecError.invalidRPC }
            // A batch travels in just one direction: requests/notifications
            // to the server, or results/errors to the caller.
            for member in messages {
                switch (first, member) {
                case (.request, .request), (.result, .result), (.result, .error),
                     (.error, .result), (.error, .error): continue
                default: throw WireCodecError.invalidRPC
                }
            }
            return
        }
        switch id {
        case .none, .string, .integer, .unsigned, .number, .null: break
        default: throw WireCodecError.invalidRPC
        }
    }

    public func encode(to encoder: Encoder) throws {
        try validate()
        var fields: [String: JSONValue] = ["jsonrpc": .string("2.0")]
        switch self {
        case .request(let id, let method, let params):
            fields["id"] = id
            fields["method"] = .string(method)
            fields["params"] = params
        case .result(let id, let result):
            fields["id"] = id
            fields["result"] = result
        case .error(let id, let error):
            fields["id"] = id
            var detail: [String: JSONValue] = ["code": .integer(Int64(error.code)), "message": .string(error.message)]
            detail["data"] = error.data
            fields["error"] = .object(detail)
        case .batch(let messages):
            try messages.encode(to: encoder)
            return
        }
        try fields.encode(to: encoder)
    }
}

/// Control socket framing. The 4-byte prefix is a byte count, excluding itself.
public enum JSONRPCCodec: WireCodec {
    public static let headerSize = 4
    public static let maxPayloadSize = 16 * 1_024 * 1_024

    public static func encode(_ message: JSONRPCMessage) throws -> Data {
        let body = try JSONEncoder().encode(message)
        guard body.count <= maxPayloadSize else { throw WireCodecError.payloadTooLarge }
        var frame = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        frame.append(body)
        return frame
    }

    /// Validate the prefix before allocating a socket read of the advertised length.
    public static func payloadLength(from data: Data) throws -> Int {
        guard data.count >= headerSize else { throw WireCodecError.incompleteFrame }
        let count = data.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).bigEndian) }
        guard count > 0 else { throw WireCodecError.invalidLength }
        guard count <= maxPayloadSize else { throw WireCodecError.payloadTooLarge }
        return count
    }

    public static func decode(_ frame: Data) throws -> JSONRPCMessage {
        try decodeExact(frame)
    }

    public static func decodeNext(from buffer: inout Data) throws -> JSONRPCMessage? {
        guard buffer.count >= headerSize else { return nil }
        let count = try payloadLength(from: buffer)
        guard buffer.count >= headerSize + count else { return nil }
        let body = buffer.dropFirst(headerSize).prefix(count)
        // JSONDecoder also accepts UTF-16 and UTF-32. Raw NULs are illegal
        // in UTF-8 JSON and catch those encodings even when a BOM is absent.
        guard !body.contains(0), String(validating: body, as: UTF8.self) != nil else {
            throw WireCodecError.invalidRPC
        }
        let message = try JSONDecoder().decode(JSONRPCMessage.self, from: body)
        buffer.removeFirst(headerSize + count)
        return message
    }
}
