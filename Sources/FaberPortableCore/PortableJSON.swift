import Foundation

// MARK: - Strict Portable RFC 8259 JSON Value & Parser
// Distinguishes JSON integers (`5`) from floats (`5.0`, `5.5`), booleans (`true`/`false`),
// and strings (`"5"`) identically across macOS, Linux, and Windows with zero NSNumber/CFBoolean quirks.

public enum PortableJSONError: Error, LocalizedError, Equatable, Sendable {
    case invalidJSON(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let detail): "Invalid JSON: \(detail)"
        }
    }
}

public enum PortableJSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([PortableJSONValue])
    case object([String: PortableJSONValue])

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int? {
        if case .int(let i) = self { return Int(exactly: i) }
        return nil
    }

    public var objectValue: [String: PortableJSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [PortableJSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public static func parse(_ data: Data) throws -> PortableJSONValue {
        guard let text = String(data: data, encoding: .utf8) else {
            throw PortableJSONError.invalidJSON("Payload is not valid UTF-8.")
        }
        var parser = Parser(text)
        let value = try parser.parseValue()
        parser.skipWhitespace()
        if !parser.isAtEnd {
            throw PortableJSONError.invalidJSON("Unexpected trailing characters.")
        }
        return value
    }

    public func serialize() -> Data {
        var out = ""
        appendSerialized(to: &out)
        return Data(out.utf8)
    }

    private func appendSerialized(to out: inout String) {
        switch self {
        case .null:
            out.append("null")
        case .bool(let b):
            out.append(b ? "true" : "false")
        case .int(let i):
            out.append(String(i))
        case .double(let d):
            out.append(String(d))
        case .string(let s):
            Self.appendEscapedString(s, to: &out)
        case .array(let items):
            out.append("[")
            for (idx, item) in items.enumerated() {
                if idx > 0 { out.append(",") }
                item.appendSerialized(to: &out)
            }
            out.append("]")
        case .object(let dict):
            out.append("{")
            let keys = dict.keys.sorted()
            for (idx, key) in keys.enumerated() {
                if idx > 0 { out.append(",") }
                Self.appendEscapedString(key, to: &out)
                out.append(":")
                dict[key]!.appendSerialized(to: &out)
            }
            out.append("}")
        }
    }

    private static func appendEscapedString(_ string: String, to out: inout String) {
        out.append("\"")
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00..<0x20:
                let hex = String(scalar.value, radix: 16, uppercase: false)
                out.append("\\u" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
    }

    private struct Parser {
        let bytes: [UInt8]
        var index: Int = 0

        init(_ text: String) {
            self.bytes = Array(text.utf8)
        }

        var isAtEnd: Bool { index >= bytes.count }

        mutating func skipWhitespace() {
            while index < bytes.count {
                switch bytes[index] {
                case 0x20, 0x09, 0x0A, 0x0D:
                    index += 1
                default:
                    return
                }
            }
        }

        mutating func parseValue() throws -> PortableJSONValue {
            skipWhitespace()
            guard index < bytes.count else {
                throw PortableJSONError.invalidJSON("Unexpected end of input.")
            }
            switch bytes[index] {
            case 0x7B: return try parseObject()
            case 0x5B: return try parseArray()
            case 0x22: return .string(try parseString())
            case 0x74:
                try expectLiteral("true")
                return .bool(true)
            case 0x66:
                try expectLiteral("false")
                return .bool(false)
            case 0x6E:
                try expectLiteral("null")
                return .null
            case 0x2D, 0x30...0x39:
                return try parseNumber()
            default:
                throw PortableJSONError.invalidJSON("Unexpected byte 0x\(String(bytes[index], radix: 16)).")
            }
        }

        mutating func expectLiteral(_ literal: String) throws {
            let expected = Array(literal.utf8)
            guard index + expected.count <= bytes.count else {
                throw PortableJSONError.invalidJSON("Unexpected end of input while expecting '\(literal)'.")
            }
            for i in 0..<expected.count {
                if bytes[index + i] != expected[i] {
                    throw PortableJSONError.invalidJSON("Expected '\(literal)'.")
                }
            }
            index += expected.count
        }

        mutating func parseObject() throws -> PortableJSONValue {
            index += 1 // '{'
            skipWhitespace()
            var dict: [String: PortableJSONValue] = [:]
            if index < bytes.count && bytes[index] == 0x7D {
                index += 1
                return .object(dict)
            }
            while true {
                skipWhitespace()
                guard index < bytes.count && bytes[index] == 0x22 else {
                    throw PortableJSONError.invalidJSON("Expected string key in object.")
                }
                let key = try parseString()
                skipWhitespace()
                guard index < bytes.count && bytes[index] == 0x3A else {
                    throw PortableJSONError.invalidJSON("Expected ':' after object key '\(key)'.")
                }
                index += 1
                dict[key] = try parseValue()
                skipWhitespace()
                guard index < bytes.count else {
                    throw PortableJSONError.invalidJSON("Unterminated object.")
                }
                if bytes[index] == 0x7D {
                    index += 1
                    return .object(dict)
                }
                guard bytes[index] == 0x2C else {
                    throw PortableJSONError.invalidJSON("Expected ',' or '}' in object.")
                }
                index += 1
            }
        }

        mutating func parseArray() throws -> PortableJSONValue {
            index += 1 // '['
            skipWhitespace()
            var items: [PortableJSONValue] = []
            if index < bytes.count && bytes[index] == 0x5D {
                index += 1
                return .array(items)
            }
            while true {
                items.append(try parseValue())
                skipWhitespace()
                guard index < bytes.count else {
                    throw PortableJSONError.invalidJSON("Unterminated array.")
                }
                if bytes[index] == 0x5D {
                    index += 1
                    return .array(items)
                }
                guard bytes[index] == 0x2C else {
                    throw PortableJSONError.invalidJSON("Expected ',' or ']' in array.")
                }
                index += 1
            }
        }

        mutating func parseString() throws -> String {
            index += 1 // '"'
            var out: [UInt8] = []
            while index < bytes.count {
                let b = bytes[index]
                index += 1
                if b == 0x22 {
                    guard let str = String(bytes: out, encoding: .utf8) else {
                        throw PortableJSONError.invalidJSON("Invalid UTF-8 in string.")
                    }
                    return str
                }
                if b < 0x20 {
                    throw PortableJSONError.invalidJSON("Unescaped control character in string.")
                }
                if b == 0x5C {
                    guard index < bytes.count else {
                        throw PortableJSONError.invalidJSON("Unterminated escape sequence.")
                    }
                    let esc = bytes[index]
                    index += 1
                    switch esc {
                    case 0x22: out.append(0x22)
                    case 0x5C: out.append(0x5C)
                    case 0x2F: out.append(0x2F)
                    case 0x62: out.append(0x08)
                    case 0x66: out.append(0x0C)
                    case 0x6E: out.append(0x0A)
                    case 0x72: out.append(0x0D)
                    case 0x74: out.append(0x09)
                    case 0x75:
                        let unit = try parseHex4()
                        let scalarValue: UInt32
                        if (0xD800...0xDBFF).contains(unit) {
                            guard index + 2 <= bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
                                throw PortableJSONError.invalidJSON("Expected low surrogate after high surrogate.")
                            }
                            index += 2
                            let low = try parseHex4()
                            guard (0xDC00...0xDFFF).contains(low) else {
                                throw PortableJSONError.invalidJSON("Invalid low surrogate.")
                            }
                            scalarValue = 0x10000 + ((UInt32(unit - 0xD800) << 10) | UInt32(low - 0xDC00))
                        } else {
                            scalarValue = UInt32(unit)
                        }
                        guard let scalar = UnicodeScalar(scalarValue) else {
                            throw PortableJSONError.invalidJSON("Invalid Unicode scalar.")
                        }
                        out.append(contentsOf: String(scalar).utf8)
                    default:
                        throw PortableJSONError.invalidJSON("Invalid escape character.")
                    }
                } else {
                    out.append(b)
                }
            }
            throw PortableJSONError.invalidJSON("Unterminated string.")
        }

        mutating func parseHex4() throws -> UInt16 {
            guard index + 4 <= bytes.count else {
                throw PortableJSONError.invalidJSON("Incomplete \\uXXXX escape.")
            }
            var value: UInt16 = 0
            for _ in 0..<4 {
                let b = bytes[index]
                index += 1
                let digit: UInt16
                switch b {
                case 0x30...0x39: digit = UInt16(b - 0x30)
                case 0x61...0x66: digit = UInt16(b - 0x61 + 10)
                case 0x41...0x46: digit = UInt16(b - 0x41 + 10)
                default: throw PortableJSONError.invalidJSON("Invalid hex digit in \\uXXXX escape.")
                }
                value = (value << 4) | digit
            }
            return value
        }

        mutating func parseNumber() throws -> PortableJSONValue {
            let start = index
            if bytes[index] == 0x2D { index += 1 }
            guard index < bytes.count else {
                throw PortableJSONError.invalidJSON("Incomplete number.")
            }
            if bytes[index] == 0x30 {
                index += 1
            } else if (0x31...0x39).contains(bytes[index]) {
                while index < bytes.count && (0x30...0x39).contains(bytes[index]) {
                    index += 1
                }
            } else {
                throw PortableJSONError.invalidJSON("Invalid number.")
            }

            var isFloat = false
            if index < bytes.count && bytes[index] == 0x2E {
                isFloat = true
                index += 1
                guard index < bytes.count && (0x30...0x39).contains(bytes[index]) else {
                    throw PortableJSONError.invalidJSON("Invalid fraction in number.")
                }
                while index < bytes.count && (0x30...0x39).contains(bytes[index]) {
                    index += 1
                }
            }
            if index < bytes.count && (bytes[index] == 0x65 || bytes[index] == 0x45) {
                isFloat = true
                index += 1
                if index < bytes.count && (bytes[index] == 0x2B || bytes[index] == 0x2D) {
                    index += 1
                }
                guard index < bytes.count && (0x30...0x39).contains(bytes[index]) else {
                    throw PortableJSONError.invalidJSON("Invalid exponent in number.")
                }
                while index < bytes.count && (0x30...0x39).contains(bytes[index]) {
                    index += 1
                }
            }

            let raw = String(decoding: bytes[start..<index], as: UTF8.self)
            if isFloat {
                guard let d = Double(raw), d.isFinite else {
                    throw PortableJSONError.invalidJSON("Invalid floating-point number '\(raw)'.")
                }
                return .double(d)
            }
            guard let i = Int64(raw) else {
                throw PortableJSONError.invalidJSON("Integer out of range: '\(raw)'.")
            }
            return .int(i)
        }
    }
}
