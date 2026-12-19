import Foundation

/// Source coordinates are one-based, measured in Swift characters.
public struct YAMLParseError: Error, LocalizedError, Equatable, Sendable {
    public let line: Int
    public let column: Int
    public let message: String

    public var errorDescription: String? { "Line \(line), column \(column): \(message)" }
}

/// The JSON-compatible YAML 1.2 profile used by Faber manifests. One document,
/// string keys, finite numbers, no tags, anchors, aliases or merge keys.
public enum YAMLParser {
    public static func parse(_ source: String) throws -> JSONValue {
        #if FABER_RUST_CORE
        return try ParsedDocument().read(source)
        #else
        return try Reader(source).document()
        #endif
    }
}

#if FABER_RUST_CORE
import FaberRust

/// Materialize the Rust tree without re-parsing JSON or losing numeric types.
private final class ParsedDocument {
    var stack = [JSONValue]()
    var failure: YAMLParseError?

    func read(_ source: String) throws -> JSONValue {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let ok = source.utf8CString.withUnsafeBufferPointer { buffer in
            faber_project_parse_v1(UnsafeRawPointer(buffer.baseAddress!).assumingMemoryBound(to: UInt8.self),
                                   buffer.count - 1, context) { ctx, kind, integer, number, ptr, count, line, column in
                let doc = Unmanaged<ParsedDocument>.fromOpaque(ctx!).takeUnretainedValue()
                guard doc.failure == nil else { return }
                func text() -> String { String(decoding: UnsafeBufferPointer(start: ptr, count: count), as: UTF8.self) }
                switch kind {
                case 0: doc.stack.append(.null)
                case 1: doc.stack.append(.bool(integer != 0))
                case 2: doc.stack.append(.integer(integer))
                case 3: doc.stack.append(.number(number))
                case 4: doc.stack.append(.string(text()))
                case 5:
                    let items = Array(doc.stack.suffix(Int(integer)))
                    doc.stack.removeLast(items.count)
                    doc.stack.append(.array(items))
                case 6:
                    var object = [String: JSONValue]()
                    for _ in 0..<integer {
                        let value = doc.stack.removeLast()
                        guard case .string(let key) = doc.stack.removeLast() else { return }
                        // Swift dictionary equality also folds canonically equivalent Unicode.
                        guard object.updateValue(value, forKey: key) == nil else {
                            doc.failure = YAMLParseError(line: 1, column: 1, message: "Duplicate key '\(key)'")
                            return
                        }
                    }
                    doc.stack.append(.object(object))
                default: doc.failure = YAMLParseError(line: line, column: column, message: text())
                }
            }
        }
        if let failure {
            let lines = source.drop(while: { $0 == "\u{feff}" }).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            guard lines.indices.contains(failure.line - 1) else { throw failure }
            let prefix = lines[failure.line - 1].unicodeScalars.prefix(failure.column - 1)
            throw YAMLParseError(line: failure.line, column: String(prefix).count + 1, message: failure.message)
        }
        guard ok == 1, stack.count == 1 else {
            throw YAMLParseError(line: 1, column: 1, message: "Invalid YAML parser response")
        }
        return stack[0]
    }
}
#else
private final class Reader {
    private let lines: [[Character]]
    private var row = 0
    private var column = 0

    init(_ source: String) throws {
        var text = source[...]
        if text.first == "\u{FEFF}" { text.removeFirst() }
        lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).map(Array.init)
        for (index, line) in lines.enumerated() {
            if let offset = line.firstIndex(where: { $0.isASCII && ($0.asciiValue ?? 0) < 32 }) {
                throw YAMLParseError(line: index + 1, column: offset + 1,
                                     message: "Tabs and control characters are not allowed")
            }
        }
    }

    private var eof: Bool { row == lines.count }
    private var line: [Character] { eof ? [] : lines[row] }
    private var current: Character? { column < line.count ? line[column] : nil }
    private var atEnd: Bool { current == nil || current == "#" }
    private var isItem: Bool { current == "-" && separated(after: column) }

    private func error(_ message: String, at start: Int? = nil) -> YAMLParseError {
        if eof {
            return YAMLParseError(line: lines.count, column: (lines.last?.count ?? 0) + 1, message: message)
        }
        return YAMLParseError(line: row + 1, column: (start ?? column) + 1, message: message)
    }

    private func separated(after index: Int) -> Bool {
        index + 1 == line.count || line[index + 1] == " "
    }

    private func spaces() {
        while current == " " { column += 1 }
    }

    private func nextLine() {
        row += 1
        column = 0
    }

    private func skipBlanks() {
        while !eof {
            spaces()
            guard atEnd else { break }
            nextLine()
        }
    }

    private func finishLine() throws {
        if current == "#" { throw error("A comment requires a separating space") }
        spaces()
        guard atEnd else { throw error("Unexpected content after value") }
        nextLine()
        skipBlanks()
    }

    private func marker(_ value: String) -> Bool {
        column == 0 && line.starts(with: value) && separated(after: 2)
    }

    func document() throws -> JSONValue {
        skipBlanks()
        if marker("---") {
            column += 3
            skipBlanks()
        }
        if eof { return .null }
        let value = try block(depth: 0)
        if marker("...") {
            column += 3
            try finishLine()
        }
        guard eof else { throw error("Unexpected indentation or additional document") }
        return value
    }

    /// Block routines consume all lines of a value, leaving the cursor on the
    /// first non-blank token of the following block.
    private func block(depth: Int) throws -> JSONValue {
        guard depth < 64 else { throw error("Nesting limit exceeded") }
        let indent = column
        if isItem {
            var values = [JSONValue]()
            while column == indent && isItem {
                column += 1
                spaces()
                if !atEnd {
                    values.append(try block(depth: depth + 1))
                } else {
                    skipBlanks()
                    values.append(column > indent ? try block(depth: depth + 1) : .null)
                }
            }
            return .array(values)
        }
        if try startsMapping() {
            var values = [String: JSONValue]()
            while !eof && column == indent && !isItem && !marker("...") && !marker("---") {
                let name = try key(in: values, flow: false)
                spaces()
                if atEnd {
                    skipBlanks()
                    if column > indent || (column == indent && isItem) {
                        values[name] = try block(depth: depth + 1)
                    } else {
                        values[name] = .null
                    }
                } else {
                    values[name] = try inline(flow: false, depth: depth + 1)
                    try finishLine()
                }
            }
            return .object(values)
        }
        let result = try inline(flow: false, depth: depth)
        try finishLine()
        return result
    }

    private func startsMapping() throws -> Bool {
        guard current != "{", current != "[" else { return false }
        if current == "'" || current == "\"" {
            let start = column
            defer { column = start }
            _ = try quoted()
            spaces()
            return current == ":" && separated(after: column)
        }
        for offset in column..<line.count {
            if line[offset] == "#" && (offset == column || line[offset - 1] == " ") { return false }
            if line[offset] == ":" && separated(after: offset) { return true }
        }
        return false
    }

    private func key(in values: [String: JSONValue], flow: Bool) throws -> String {
        let start = column
        let name: String
        if current == "'" || current == "\"" {
            name = try quoted()
            spaces()
        } else {
            try checkIndicator()
            while let char = current {
                if char == ":" && (separated(after: column) || (flow && ",{}[]".contains(line[column + 1]))) {
                    break
                }
                if (flow && ",[]{}".contains(char)) || (char == "#" && (column == start || line[column - 1] == " ")) {
                    throw error("Expected ':' after key")
                }
                column += 1
            }
            name = String(line[start..<column]).trimmingCharacters(in: .whitespaces)
        }
        guard !name.isEmpty, current == ":", flow || separated(after: column) else {
            throw error("Expected a mapping key followed by ':'", at: start)
        }
        guard name != "<<" else { throw error("Merge keys are not supported", at: start) }
        guard values[name] == nil else { throw error("Duplicate key '\(name)'", at: start) }
        column += 1
        return name
    }

    private func inline(flow: Bool, depth: Int) throws -> JSONValue {
        guard depth < 64 else { throw error("Nesting limit exceeded") }
        switch current {
        case "{", "[":
            let object = current == "{"
            let end: Character = object ? "}" : "]"
            var values = [String: JSONValue]()
            var items = [JSONValue]()
            column += 1
            try flowSpace()
            while current != end {
                if object {
                    let name = try key(in: values, flow: true)
                    try flowSpace()
                    values[name] = current == "," || current == end ? .null : try inline(flow: true, depth: depth + 1)
                } else {
                    items.append(try inline(flow: true, depth: depth + 1))
                }
                try flowSpace()
                if current == end { break }
                guard current == "," else { throw error("Expected ',' or '\(end)'") }
                column += 1
                try flowSpace()
            }
            column += 1
            return object ? .object(values) : .array(items)
        case "'", "\"": return .string(try quoted())
        default: return try plain(flow: flow)
        }
    }

    private func flowSpace() throws {
        if current == "#" { throw error("A comment requires a separating space") }
        skipBlanks()
        if eof { throw error("Unterminated flow collection") }
    }

    private func checkIndicator() throws {
        guard let char = current, !",[]{}&*!|>%@\u{0060}#".contains(char) else {
            throw error("Expected a value without anchors, aliases, tags or reserved indicators")
        }
        if "-?:".contains(char) && separated(after: column) { throw error("Unexpected YAML indicator") }
    }

    private func plain(flow: Bool) throws -> JSONValue {
        let start = column
        try checkIndicator()
        while let char = current {
            if flow && ",[]{}".contains(char) { break }
            if char == "#" && (column == start || line[column - 1] == " ") { break }
            if char == ":" && separated(after: column) { throw error("Unexpected ':' in plain scalar") }
            column += 1
        }
        while column > start && line[column - 1] == " " { column -= 1 }
        guard start < column else { throw error("Missing scalar") }
        let text = String(line[start..<column])
        switch text {
        case "null", "Null", "NULL", "~": return .null
        case "true", "True", "TRUE": return .bool(true)
        case "false", "False", "FALSE": return .bool(false)
        default: break
        }
        if text.wholeMatch(of: /[+-]?[0-9]+|0x[0-9a-fA-F]+|0o[0-7]+/) != nil {
            let base = text.hasPrefix("0x") ? 16 : (text.hasPrefix("0o") ? 8 : 10)
            guard let value = Int64(text.dropFirst(base == 10 ? 0 : 2), radix: base) else {
                throw error("Integer exceeds Int64 range", at: start)
            }
            return .integer(value)
        }
        if text.wholeMatch(of: /[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?/) != nil {
            guard let value = Double(text), value.isFinite else { throw error("Invalid number", at: start) }
            return .number(value)
        }
        if [".nan", ".inf", "+.inf", "-.inf"].contains(text.lowercased()) {
            throw error("Non-finite numbers are not supported", at: start)
        }
        return .string(text)
    }

    private func quoted() throws -> String {
        let start = column
        let quote = line[column]
        column += 1
        var result = ""
        while let char = current {
            column += 1
            if char == quote {
                guard quote == "'", current == "'" else { return result }
                column += 1
                result.append("'")
            } else if char == "\\" && quote == "\"" {
                result.append(try escape())
            } else {
                result.append(char)
            }
        }
        throw error("Unterminated quoted string", at: start)
    }

    private func escape() throws -> Character {
        guard let char = current else { throw error("Missing escape character") }
        column += 1
        switch char {
        case "0": return "\0"
        case "a": return "\u{7}"
        case "b": return "\u{8}"
        case "t": return "\t"
        case "n": return "\n"
        case "v": return "\u{B}"
        case "f": return "\u{C}"
        case "r": return "\r"
        case "e": return "\u{1B}"
        case "N": return "\u{85}"
        case "_": return "\u{A0}"
        case "L": return "\u{2028}"
        case "P": return "\u{2029}"
        case " ", "\"", "/", "\\": return char
        case "x", "u", "U":
            let length = char == "x" ? 2 : (char == "u" ? 4 : 8)
            let end = column + length
            guard end <= line.count, let code = UInt32(String(line[column..<end]), radix: 16),
                  let scalar = Unicode.Scalar(code) else { throw error("Invalid Unicode escape") }
            column = end
            return Character(scalar)
        default: throw error("Unknown escape", at: column - 2)
        }
    }
}
#endif
