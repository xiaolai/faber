import Foundation

extension JSONValue {
    /// Convert a typed request, receipt or failure into a JSON-RPC member.
    /// The object is embedded directly, without stringifying JSON on the wire.
    public init(encoding value: some Encodable) throws {
        self = try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value))
    }

    /// Apply the destination model's decoding and validation at the IPC boundary.
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }
}
