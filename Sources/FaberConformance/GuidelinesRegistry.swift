import FaberSpecRegistry
import Foundation

// MARK: - Executable Guidelines Models (`guidelines/`)

public struct GuidelineCitation: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let source: String
    public let url: String
    public let summary: String

    public init(id: String, title: String, source: String, url: String, summary: String) {
        self.id = id
        self.title = title
        self.source = source
        self.url = url
        self.summary = summary
    }
}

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
        since: String? = nil, until: String? = nil, threshold: String? = nil, goldenSnippet: String? = nil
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

public struct GuidelinePattern: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let platform: String
    public let title: String
    public let summary: String
    public let recommendedElements: [String]
    public let antiPatterns: [String]
    public let ruleIds: [String]

    public init(
        id: String,
        platform: String,
        title: String,
        summary: String,
        recommendedElements: [String] = [],
        antiPatterns: [String] = [],
        ruleIds: [String] = []
    ) {
        self.id = id
        self.platform = platform
        self.title = title
        self.summary = summary
        self.recommendedElements = recommendedElements
        self.antiPatterns = antiPatterns
        self.ruleIds = ruleIds
    }
}

public struct CrosswalkPlatformEntry: Codable, Equatable, Hashable, Sendable {
    public let platform: String
    public let nativeConstructs: [String]
    public let keyRules: [String]
    public let antiPatterns: [String]
    public let notes: String

    public init(
        platform: String,
        nativeConstructs: [String] = [],
        keyRules: [String] = [],
        antiPatterns: [String] = [],
        notes: String = ""
    ) {
        self.platform = platform
        self.nativeConstructs = nativeConstructs
        self.keyRules = keyRules
        self.antiPatterns = antiPatterns
        self.notes = notes
    }
}

public struct CrosswalkPattern: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let intent: String
    public let sharedInvariants: [String]
    public let platforms: [String: CrosswalkPlatformEntry]

    public init(
        id: String,
        title: String,
        intent: String,
        sharedInvariants: [String] = [],
        platforms: [String: CrosswalkPlatformEntry] = [:]
    ) {
        self.id = id
        self.title = title
        self.intent = intent
        self.sharedInvariants = sharedInvariants
        self.platforms = platforms
    }
}

public enum GuidelinesRegistryError: Error, LocalizedError, Equatable, Sendable {
    case guidelinesDirectoryNotFound(searchedPaths: [String])
    case invalidYAML(path: String, detail: String)
    case invalidJSON(path: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .guidelinesDirectoryNotFound(let paths):
            "Guidelines directory not found. Searched: \(paths.joined(separator: ", "))."
        case .invalidYAML(let path, let detail):
            "Invalid YAML at '\(path)': \(detail)"
        case .invalidJSON(let path, let detail):
            "Invalid JSON at '\(path)': \(detail)"
        }
    }
}

// MARK: - Pure-Swift Guidelines Registry (Zero Process() spawns; App Store Safe)

public struct GuidelinesRegistry: Sendable {
    public let guidelinesDirectory: URL?

    public init(guidelinesDirectory: URL? = nil) {
        self.guidelinesDirectory = guidelinesDirectory
    }

    public func resolveGuidelinesDirectory() throws -> URL {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let explicit = guidelinesDirectory {
            candidates.append(explicit)
            candidates.append(explicit.appendingPathComponent("guidelines", isDirectory: true))
        }

        if let envDir = ProcessInfo.processInfo.environment["FABER_GUIDELINES_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envDir.isEmpty {
            let envURL = URL(fileURLWithPath: envDir)
            candidates.append(envURL)
            candidates.append(envURL.appendingPathComponent("guidelines", isDirectory: true))
        }

        if let mainRes = Bundle.main.resourceURL {
            candidates.append(mainRes.appendingPathComponent("guidelines", isDirectory: true))
        }
        for bundle in Bundle.allBundles {
            if let resURL = bundle.resourceURL {
                candidates.append(resURL.appendingPathComponent("guidelines", isDirectory: true))
            }
        }

        var executableURLs: [URL] = []
        if let mainExe = Bundle.main.executableURL {
            executableURLs.append(mainExe.resolvingSymlinksInPath())
        }
        if let argv0 = CommandLine.arguments.first, !argv0.isEmpty {
            executableURLs.append(URL(fileURLWithPath: argv0).resolvingSymlinksInPath())
        }
        for exe in executableURLs {
            let binDir = exe.deletingLastPathComponent()
            let parentDir = binDir.deletingLastPathComponent()
            candidates.append(binDir.appendingPathComponent("guidelines", isDirectory: true))
            candidates.append(parentDir.appendingPathComponent("Resources").appendingPathComponent("guidelines", isDirectory: true))
            candidates.append(parentDir.appendingPathComponent("share/faber/guidelines", isDirectory: true))
        }

        var cwd = URL(fileURLWithPath: fm.currentDirectoryPath).standardizedFileURL
        for _ in 0..<6 {
            candidates.append(cwd.appendingPathComponent("guidelines", isDirectory: true))
            let parent = cwd.deletingLastPathComponent()
            if parent.path == cwd.path { break }
            cwd = parent
        }

        let home = fm.homeDirectoryForCurrentUser
        candidates.append(home.appendingPathComponent(".local/share/faber/guidelines", isDirectory: true))
        candidates.append(URL(fileURLWithPath: "/Applications/Faber.app/Contents/Resources/guidelines", isDirectory: true))
        candidates.append(home.appendingPathComponent("Applications/Faber.app/Contents/Resources/guidelines", isDirectory: true))

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(repoRoot.appendingPathComponent("guidelines", isDirectory: true))

        var seen: Set<String> = []
        var unique: [URL] = []
        for url in candidates {
            let std = url.standardizedFileURL
            if seen.insert(std.path).inserted {
                unique.append(std)
            }
        }

        for candidate in unique {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                let hasCrosswalk = fm.fileExists(atPath: candidate.appendingPathComponent("crosswalk.yaml").path)
                let hasWeb = fm.fileExists(atPath: candidate.appendingPathComponent("web/rules.yaml").path)
                if hasCrosswalk || hasWeb {
                    return candidate
                }
            }
        }

        throw GuidelinesRegistryError.guidelinesDirectoryNotFound(searchedPaths: unique.map(\.path))
    }

    public func loadRules(platform: PlatformID? = nil) throws -> [GuidelineRule] {
        let root = try resolveGuidelinesDirectory()
        let fm = FileManager.default
        let targetPlatforms: [String]
        if let platform {
            targetPlatforms = [platform.guidelinesKey]
        } else {
            let contents = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            targetPlatforms = contents.compactMap { url in
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    return url.lastPathComponent
                }
                return nil
            }.sorted()
        }

        var rules: [GuidelineRule] = []
        for plat in targetPlatforms {
            let fileURL = root.appendingPathComponent(plat).appendingPathComponent("rules.yaml")
            guard fm.fileExists(atPath: fileURL.path) else { continue }
            let raw = try String(contentsOf: fileURL, encoding: .utf8)
            let parsed = try MiniYAMLParser.parse(raw, path: fileURL.path)
            guard let doc = parsed.mapValue else { continue }
            let ruleList = doc["rules"]?.arrayValue ?? []
            for item in ruleList {
                guard let m = item.mapValue, let id = m["id"]?.stringValue else { continue }
                let aliases = (m["legacy_aliases"]?.arrayValue ?? []).compactMap(\.stringValue)
                rules.append(
                    GuidelineRule(
                        id: id,
                        platform: doc["platform"]?.stringValue ?? plat,
                        tier: m["tier"]?.stringValue ?? "static",
                        severity: m["severity"]?.stringValue ?? "error",
                        confidence: m["confidence"]?.stringValue ?? "measured",
                        title: m["title"]?.stringValue ?? id,
                        description: m["description"]?.stringValue ?? "",
                        appliesWhen: m["applies_when"]?.stringValue ?? "",
                        skipWhen: m["skip_when"]?.stringValue ?? "",
                        officialCitation: m["official_citation"]?.stringValue ?? "",
                        nativeFix: m["native_fix"]?.stringValue ?? "",
                        legacyAliases: aliases,
                        engineID: m["engine_id"]?.stringValue,
                        since: m["since"]?.stringValue, until: m["until"]?.stringValue,
                        threshold: m["threshold"]?.stringValue, goldenSnippet: m["golden_snippet"]?.stringValue
                    )
                )
            }
        }
        return rules
    }

    public func rule(idOrAlias: String, platform: PlatformID? = nil) throws -> GuidelineRule? {
        let all = try loadRules(platform: platform)
        return all.first { $0.id == idOrAlias || $0.legacyAliases.contains(idOrAlias) }
            ?? (platform == nil ? nil : all.first { $0.engineID == idOrAlias })
    }

    public func searchRules(query: String, platform: PlatformID? = nil) throws -> [GuidelineRule] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = try loadRules(platform: platform)
        guard !needle.isEmpty else { return all }
        return all.filter { rule in
            rule.id.lowercased().contains(needle)
                || rule.title.lowercased().contains(needle)
                || rule.description.lowercased().contains(needle)
                || rule.nativeFix.lowercased().contains(needle)
                || rule.legacyAliases.contains { $0.lowercased().contains(needle) }
        }
    }

    public func loadCitations(platform: PlatformID) throws -> [String: GuidelineCitation] {
        let root = try resolveGuidelinesDirectory()
        let fileURL = root.appendingPathComponent(platform.guidelinesKey).appendingPathComponent("citations.json")
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return [:]
        }
        struct CitationsEnvelope: Codable {
            let citations: [String: GuidelineCitation]
        }
        let data = try Data(contentsOf: fileURL)
        do {
            let envelope = try JSONDecoder().decode(CitationsEnvelope.self, from: data)
            return envelope.citations
        } catch {
            throw GuidelinesRegistryError.invalidJSON(path: fileURL.path, detail: error.localizedDescription)
        }
    }

    public func loadPatterns(platform: PlatformID) throws -> [GuidelinePattern] {
        let root = try resolveGuidelinesDirectory()
        let fileURL = root.appendingPathComponent(platform.guidelinesKey).appendingPathComponent("patterns.yaml")
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let raw = try String(contentsOf: fileURL, encoding: .utf8)
        let parsed = try MiniYAMLParser.parse(raw, path: fileURL.path)
        guard let doc = parsed.mapValue else { return [] }
        let platName = doc["platform"]?.stringValue ?? platform.guidelinesKey
        return (doc["patterns"]?.arrayValue ?? []).compactMap { item -> GuidelinePattern? in
            guard let m = item.mapValue, let id = m["id"]?.stringValue else { return nil }
            return GuidelinePattern(
                id: id,
                platform: platName,
                title: m["title"]?.stringValue ?? id,
                summary: m["summary"]?.stringValue ?? "",
                recommendedElements: (m["recommended_elements"]?.arrayValue ?? []).compactMap(\.stringValue),
                antiPatterns: (m["anti_patterns"]?.arrayValue ?? []).compactMap(\.stringValue),
                ruleIds: (m["rule_ids"]?.arrayValue ?? []).compactMap(\.stringValue)
            )
        }
    }

    public func loadCrosswalk() throws -> [CrosswalkPattern] {
        let root = try resolveGuidelinesDirectory()
        let fileURL = root.appendingPathComponent("crosswalk.yaml")
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let raw = try String(contentsOf: fileURL, encoding: .utf8)
        let parsed = try MiniYAMLParser.parse(raw, path: fileURL.path)
        guard let doc = parsed.mapValue else { return [] }
        return (doc["patterns"]?.arrayValue ?? []).compactMap { item -> CrosswalkPattern? in
            guard let m = item.mapValue, let id = m["id"]?.stringValue else { return nil }
            var platformEntries: [String: CrosswalkPlatformEntry] = [:]
            if let platMap = m["platforms"]?.mapValue {
                for (platKey, platVal) in platMap {
                    guard let pm = platVal.mapValue else { continue }
                    platformEntries[platKey] = CrosswalkPlatformEntry(
                        platform: platKey,
                        nativeConstructs: (pm["native_constructs"]?.arrayValue ?? []).compactMap(\.stringValue),
                        keyRules: (pm["key_rules"]?.arrayValue ?? []).compactMap(\.stringValue),
                        antiPatterns: (pm["anti_patterns"]?.arrayValue ?? []).compactMap(\.stringValue),
                        notes: pm["notes"]?.stringValue ?? ""
                    )
                }
            }
            return CrosswalkPattern(
                id: id,
                title: m["title"]?.stringValue ?? id,
                intent: m["intent"]?.stringValue ?? "",
                sharedInvariants: (m["shared_invariants"]?.arrayValue ?? []).compactMap(\.stringValue),
                platforms: platformEntries
            )
        }
    }

    public func crosswalk(patternID: String) throws -> CrosswalkPattern? {
        try loadCrosswalk().first { $0.id == patternID }
    }
}

// MARK: - Internal Stdlib-Only YAML 1.2 Reader

private enum YAMLValue {
    case string(String)
    case bool(Bool)
    case int(Int)
    case double(Double)
    case null
    case array([YAMLValue])
    case map([String: YAMLValue])

    var stringValue: String? {
        switch self {
        case .string(let s): s
        case .int(let i): String(i)
        case .double(let d): String(d)
        case .bool(let b): b ? "true" : "false"
        default: nil
        }
    }

    var arrayValue: [YAMLValue]? {
        if case .array(let arr) = self { return arr }
        return nil
    }

    var mapValue: [String: YAMLValue]? {
        if case .map(let dict) = self { return dict }
        return nil
    }
}

private enum MiniYAMLParser {
    struct Line {
        let number: Int
        let indent: Int
        let content: String
    }

    static func parse(_ text: String, path: String) throws -> YAMLValue {
        var lines: [Line] = []
        let rawLines = text.components(separatedBy: .newlines)
        for (idx, rawLine) in rawLines.enumerated() {
            let lineNo = idx + 1
            let leadingPrefix = rawLine.prefix { $0 == " " || $0 == "\t" }
            if leadingPrefix.contains("\t") {
                throw GuidelinesRegistryError.invalidYAML(path: path, detail: "Tab indentation at line \(lineNo)")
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

    private static func parseNode(lines: [Line], index: inout Int, path: String) throws -> YAMLValue {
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
    ) throws -> YAMLValue {
        var items: [YAMLValue] = []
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
                var itemMap: [String: YAMLValue] = [:]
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
                        && (lines[index].content == "-" || lines[index].content.hasPrefix("- ")) {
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
    ) throws -> YAMLValue {
        var dict: [String: YAMLValue] = [:]
        while index < lines.count {
            let line = lines[index]
            if line.indent < mapIndent || line.indent != mapIndent { break }
            if line.content == "-" || line.content.hasPrefix("- ") { break }
            guard let (kRaw, vRaw) = splitKeyValue(line.content) else {
                throw GuidelinesRegistryError.invalidYAML(path: path, detail: "Expected key: value at line \(line.number)")
            }
            let key = parseScalar(kRaw).stringValue ?? kRaw
            if dict[key] != nil {
                throw GuidelinesRegistryError.invalidYAML(path: path, detail: "Duplicate key '\(key)' at line \(line.number)")
            }
            index += 1
            if !vRaw.isEmpty {
                dict[key] = parseScalar(vRaw)
            } else if index < lines.count && lines[index].indent > line.indent {
                dict[key] = try parseNode(lines: lines, index: &index, path: path)
            } else if index < lines.count && lines[index].indent == line.indent
                && (lines[index].content == "-" || lines[index].content.hasPrefix("- ")) {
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

    private static func parseScalar(_ raw: String) -> YAMLValue {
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
            var map: [String: YAMLValue] = [:]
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
