struct ProtocolField: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

extension Decoder {
    /// Codable normally ignores misspelled options. Closed v1 objects must
    /// instead reject every unrecognized or null property.
    func strictFields<Key: CodingKey>(_ type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        let all = try container(keyedBy: ProtocolField.self)
        for key in all.allKeys {
            guard Key(stringValue: key.stringValue) != nil, try !all.decodeNil(forKey: key) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: all, debugDescription: "Unknown or null field '\(key.stringValue)'")
            }
        }
        return try container(keyedBy: type)
    }
}
