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
        return try ParsedDocument().read(source)
    }
}

import FaberRust

/// Materialize the Rust tree without re-parsing JSON or losing numeric types.
final class ParsedDocument {
    var stack = [JSONValue]()
    var failure: YAMLParseError?

    func read(_ source: String, upgrading: Bool = false) throws -> JSONValue {
        let parse = upgrading ? faber_project_upgrade_v1 : faber_project_parse_v1
        let context = Unmanaged.passUnretained(self).toOpaque()
        let ok = source.utf8CString.withUnsafeBufferPointer { buffer in
            parse(UnsafeRawPointer(buffer.baseAddress!).assumingMemoryBound(to: UInt8.self),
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
            if upgrading { throw ManifestError(failure.message) }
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
