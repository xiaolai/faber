import Foundation

// MARK: - Portable Guideline Rule Model

public struct GuidelineRule: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let platform: String
    public let tier: String
    public let severity: String
    public let confidence: String
    public let title: String
    public let description: String
    public let appliesWhen: String
    public let skipWhen: String
    public let officialCitation: String
    public let nativeFix: String
    public let legacyAliases: [String]
    public let engineID: String?
    public let since, until, threshold, goldenSnippet: String?

    public init(
        id: String,
        platform: String,
        tier: String,
        severity: String,
        confidence: String,
        title: String,
        description: String,
        appliesWhen: String = "",
        skipWhen: String = "",
        officialCitation: String = "",
        nativeFix: String = "",
        legacyAliases: [String] = [],
        engineID: String? = nil,
        since: String? = nil,
        until: String? = nil,
        threshold: String? = nil,
        goldenSnippet: String? = nil
    ) {
        self.id = id
        self.platform = platform
        self.tier = tier
        self.severity = severity
        self.confidence = confidence
        self.title = title
        self.description = description
        self.appliesWhen = appliesWhen
        self.skipWhen = skipWhen
        self.officialCitation = officialCitation
        self.nativeFix = nativeFix
        self.legacyAliases = legacyAliases
        self.engineID = engineID
        self.since = since
        self.until = until
        self.threshold = threshold
        self.goldenSnippet = goldenSnippet
    }
}

public struct CompactGuidelineRule: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let platform: String
    public let severity: String
    public let title: String

    public init(id: String, platform: String, severity: String, title: String) {
        self.id = id
        self.platform = platform
        self.severity = severity
        self.title = title
    }
}

// MARK: - Portable Stdlib-Only YAML 1.2 Reader

public enum PortableYAMLError: Error, LocalizedError, Equatable, Sendable {
    case invalidYAML(path: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .invalidYAML(let path, let detail):
            "Invalid YAML at '\(path)': \(detail)"
        }
    }
}

public enum PortableYAMLValue: Equatable, Sendable {
    case string(String)
    case bool(Bool)
    case int(Int)
    case double(Double)
    case null
    case array([PortableYAMLValue])
    case map([String: PortableYAMLValue])

    public var stringValue: String? {
        switch self {
        case .string(let s): s
        case .int(let i): String(i)
        case .double(let d): String(d)
        case .bool(let b): b ? "true" : "false"
        default: nil
        }
    }

    public var arrayValue: [PortableYAMLValue]? {
        if case .array(let arr) = self { return arr }
        return nil
    }

    public var mapValue: [String: PortableYAMLValue]? {
        if case .map(let dict) = self { return dict }
        return nil
    }
}

public enum PortableYAMLParser {
    private struct Line {
        let number: Int
        let indent: Int
        let content: String
    }

    public static func parse(_ text: String, path: String) throws -> PortableYAMLValue {
        var lines: [Line] = []
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (idx, rawLine) in rawLines.enumerated() {
            let lineNo = idx + 1
            let leadingPrefix = rawLine.prefix { $0 == " " || $0 == "\t" }
            if leadingPrefix.contains("\t") {
                throw PortableYAMLError.invalidYAML(path: path, detail: "Tab indentation at line \(lineNo)")
            }
            let stripped = stripComment(rawLine)
            let trimmed = stripped.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let indent = stripped.prefix { $0 == " " }.count
            lines.append(Line(number: lineNo, indent: indent, content: trimmed))
        }
        guard !lines.isEmpty else { return .map([:]) }
        var index = 0
        return try parseNode(lines: lines, index: &index, path: path)
    }

    private static func parseNode(lines: [Line], index: inout Int, path: String) throws -> PortableYAMLValue {
        let line = lines[index]
        if line.content == "-" || line.content.hasPrefix("- ") {
            return try parseSeq(lines: lines, index: &index, seqIndent: line.indent, path: path)
        }
        return try parseMap(lines: lines, index: &index, mapIndent: line.indent, path: path)
    }

    private static func parseSeq(
        lines: [Line],
        index: inout Int,
        seqIndent: Int,
        path: String
    ) throws -> PortableYAMLValue {
        var items: [PortableYAMLValue] = []
        while index < lines.count {
            let line = lines[index]
            if line.indent < seqIndent || line.indent != seqIndent { break }
            guard line.content == "-" || line.content.hasPrefix("- ") else { break }

            let rest = line.content.count > 1 ? String(line.content.dropFirst()).trimmingCharacters(in: .whitespaces) : ""
            index += 1
            if rest.isEmpty {
                if index < lines.count && lines[index].indent > seqIndent {
                    items.append(try parseNode(lines: lines, index: &index, path: path))
                } else {
                    items.append(.null)
                }
                continue
            }

            if let (kRaw, vRaw) = splitKeyValue(rest) {
                var itemMap: [String: PortableYAMLValue] = [:]
                let key = parseScalar(kRaw).stringValue ?? kRaw
                let itemIndent = seqIndent + 2
                if !vRaw.isEmpty {
                    itemMap[key] = parseScalar(vRaw)
                } else if index < lines.count && lines[index].indent >= itemIndent {
                    itemMap[key] = try parseNode(lines: lines, index: &index, path: path)
                } else {
                    itemMap[key] = .null
                }

                while index < lines.count {
                    let next = lines[index]
                    if next.indent < itemIndent { break }
                    if next.indent == seqIndent && (next.content == "-" || next.content.hasPrefix("- ")) { break }
                    if next.indent > itemIndent { break }
                    guard let (nkRaw, nvRaw) = splitKeyValue(next.content) else { break }
                    let nk = parseScalar(nkRaw).stringValue ?? nkRaw
                    index += 1
                    if !nvRaw.isEmpty {
                        itemMap[nk] = parseScalar(nvRaw)
                    } else if index < lines.count && lines[index].indent > next.indent {
                        itemMap[nk] = try parseNode(lines: lines, index: &index, path: path)
                    } else if index < lines.count && lines[index].indent == next.indent
                        && (lines[index].content == "-" || lines[index].content.hasPrefix("- "))
                    {
                        itemMap[nk] = try parseSeq(lines: lines, index: &index, seqIndent: next.indent, path: path)
                    } else {
                        itemMap[nk] = .null
                    }
                }
                items.append(.map(itemMap))
            } else {
                items.append(parseScalar(rest))
            }
        }
        return .array(items)
    }

    private static func parseMap(
        lines: [Line],
        index: inout Int,
        mapIndent: Int,
        path: String
    ) throws -> PortableYAMLValue {
        var dict: [String: PortableYAMLValue] = [:]
        while index < lines.count {
            let line = lines[index]
            if line.indent < mapIndent || line.indent != mapIndent { break }
            if line.content == "-" || line.content.hasPrefix("- ") { break }
            guard let (kRaw, vRaw) = splitKeyValue(line.content) else {
                throw PortableYAMLError.invalidYAML(path: path, detail: "Expected key: value at line \(line.number)")
            }
            let key = parseScalar(kRaw).stringValue ?? kRaw
            if dict[key] != nil {
                throw PortableYAMLError.invalidYAML(path: path, detail: "Duplicate key '\(key)' at line \(line.number)")
            }
            index += 1
            if !vRaw.isEmpty {
                dict[key] = parseScalar(vRaw)
            } else if index < lines.count && lines[index].indent > line.indent {
                dict[key] = try parseNode(lines: lines, index: &index, path: path)
            } else if index < lines.count && lines[index].indent == line.indent
                && (lines[index].content == "-" || lines[index].content.hasPrefix("- "))
            {
                dict[key] = try parseSeq(lines: lines, index: &index, seqIndent: line.indent, path: path)
            } else {
                dict[key] = .null
            }
        }
        return .map(dict)
    }

    private static func stripComment(_ line: String) -> String {
        var inQuote: Character?
        var escaped = false
        var prevSpace = true
        var result = ""
        for ch in line {
            if let q = inQuote {
                result.append(ch)
                if escaped {
                    escaped = false
                    continue
                }
                if q == "\"" && ch == "\\" {
                    escaped = true
                    continue
                }
                if ch == q {
                    inQuote = nil
                }
            } else {
                if ch == "\"" || ch == "'" {
                    inQuote = ch
                    result.append(ch)
                } else if ch == "#" && prevSpace {
                    break
                } else {
                    result.append(ch)
                }
            }
            prevSpace = ch.isWhitespace
        }
        return result
    }

    private static func splitKeyValue(_ text: String) -> (String, String)? {
        let chars = Array(text)
        var inQuote: Character?
        var escaped = false
        for i in chars.indices {
            let ch = chars[i]
            if let q = inQuote {
                if escaped {
                    escaped = false
                    continue
                }
                if q == "\"" && ch == "\\" {
                    escaped = true
                    continue
                }
                if ch == q {
                    inQuote = nil
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                inQuote = ch
                continue
            }
            if ch == ":" && (i + 1 == chars.count || chars[i + 1].isWhitespace) {
                let key = String(chars[0..<i]).trimmingCharacters(in: .whitespaces)
                let val = i + 1 < chars.count
                    ? String(chars[(i + 1)...]).trimmingCharacters(in: .whitespaces)
                    : ""
                return (key, val)
            }
        }
        return nil
    }

    private static func parseScalar(_ raw: String) -> PortableYAMLValue {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s == "null" || s == "~" || s == "Null" || s == "NULL" {
            return .null
        }
        if s == "true" || s == "True" || s == "TRUE" { return .bool(true) }
        if s == "false" || s == "False" || s == "FALSE" { return .bool(false) }
        if s.count >= 2 && s.first == "\"" && s.last == "\"" {
            let inner = String(s.dropFirst().dropLast())
            return .string(
                inner
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            )
        }
        if s.count >= 2 && s.first == "'" && s.last == "'" {
            let inner = String(s.dropFirst().dropLast())
            return .string(inner.replacingOccurrences(of: "''", with: "'"))
        }
        if s.hasPrefix("[") && s.hasSuffix("]") {
            let inner = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            if inner.isEmpty { return .array([]) }
            return .array(splitFlow(inner).map { parseScalar($0) })
        }
        if s.hasPrefix("{") && s.hasSuffix("}") {
            let inner = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            if inner.isEmpty { return .map([:]) }
            var map: [String: PortableYAMLValue] = [:]
            for item in splitFlow(inner) {
                if let (k, v) = splitKeyValue(item) {
                    map[parseScalar(k).stringValue ?? k] = parseScalar(v)
                }
            }
            return .map(map)
        }
        if let i = Int(s) { return .int(i) }
        if let d = Double(s) { return .double(d) }
        return .string(s)
    }

    private static func splitFlow(_ text: String) -> [String] {
        var out: [String] = []
        var buf = ""
        var depth = 0
        var inQuote: Character?
        var escaped = false
        for ch in text {
            if let q = inQuote {
                buf.append(ch)
                if escaped {
                    escaped = false
                    continue
                }
                if q == "\"" && ch == "\\" {
                    escaped = true
                    continue
                }
                if ch == q {
                    inQuote = nil
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                inQuote = ch
                buf.append(ch)
            } else if ch == "[" || ch == "{" {
                depth += 1
                buf.append(ch)
            } else if ch == "]" || ch == "}" {
                depth = max(0, depth - 1)
                buf.append(ch)
            } else if ch == "," && depth == 0 {
                let item = buf.trimmingCharacters(in: .whitespaces)
                if !item.isEmpty { out.append(item) }
                buf = ""
            } else {
                buf.append(ch)
            }
        }
        let tail = buf.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { out.append(tail) }
        return out
    }
}
