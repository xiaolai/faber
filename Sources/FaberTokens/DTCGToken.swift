import Foundation

/// Supported W3C DTCG 2025.10 token `$type` kinds.
public enum DTCGTokenType: String, CaseIterable, Codable, Hashable, Sendable {
    case color
    case dimension
    case fontFamily
    case fontWeight
    case duration
    case cubicBezier
    case number
    case typography
    case shadow
    case border
}

/// Dimension unit supported in DTCG 2025.10 and multi-platform token sets.
public enum DimensionUnit: String, CaseIterable, Codable, Hashable, Sendable {
    case px
    case rem
    case em
    case pt
    case dp
    case sp
    case vp
    case fp
}

/// Resolved dimension value with explicit unit.
public struct DimensionValue: Codable, Hashable, Sendable {
    public let value: Double
    public let unit: DimensionUnit

    public init(value: Double, unit: DimensionUnit) {
        self.value = value
        self.unit = unit
    }

    /// Parses a dimension string like `"16px"`, `"1.25rem"`, `"14pt"`, `"8dp"`.
    public static func parse(_ raw: String) -> DimensionValue? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for unit in DimensionUnit.allCases {
            if trimmed.hasSuffix(unit.rawValue) {
                let numPart = String(trimmed.dropLast(unit.rawValue.count)).trimmingCharacters(in: .whitespaces)
                if let val = Double(numPart) {
                    return DimensionValue(value: val, unit: unit)
                }
            }
        }
        return nil
    }

    /// Approximate numeric value in logical points (1rem = 16pt, 1px = 1pt, 1dp/sp/vp/fp = 1pt).
    public var logicalPoints: Double {
        switch unit {
        case .rem, .em: value * 16.0
        case .px, .pt, .dp, .sp, .vp, .fp: value
        }
    }
}

/// Resolved composite typography token.
public struct TypographyValue: Codable, Hashable, Sendable {
    public let fontFamily: [String]
    public let fontSize: DimensionValue
    public let fontWeight: Int
    public let lineHeight: Double
    public let letterSpacing: DimensionValue?

    public init(
        fontFamily: [String],
        fontSize: DimensionValue,
        fontWeight: Int,
        lineHeight: Double,
        letterSpacing: DimensionValue? = nil
    ) {
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.lineHeight = lineHeight
        self.letterSpacing = letterSpacing
    }
}

/// Resolved typed value of a DTCG token after all `{alias}` references are expanded.
public enum ResolvedTokenValue: Codable, Hashable, Sendable {
    case color(SRGBColor)
    case dimension(DimensionValue)
    case fontFamily([String])
    case fontWeight(Int)
    case durationMs(Double)
    case cubicBezier([Double])
    case number(Double)
    case typography(TypographyValue)
    case string(String)
}

/// A single resolved DTCG token with canonical dot-path and metadata.
public struct ResolvedToken: Codable, Hashable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let type: DTCGTokenType
    public let value: ResolvedTokenValue
    public let description: String?
    public let extensions: [String: String]

    public init(
        path: String,
        type: DTCGTokenType,
        value: ResolvedTokenValue,
        description: String? = nil,
        extensions: [String: String] = [:]
    ) {
        self.path = path
        self.type = type
        self.value = value
        self.description = description
        self.extensions = extensions
    }
}

/// Immutable, deterministically ordered set of resolved DTCG tokens.
public struct ResolvedTokenSet: Codable, Hashable, Sendable {
    public let tokens: [ResolvedToken]
    private let indexByPath: [String: ResolvedToken]

    public init(tokens: [ResolvedToken]) {
        let sorted = tokens.sorted { $0.path < $1.path }
        self.tokens = sorted
        var map: [String: ResolvedToken] = [:]
        map.reserveCapacity(sorted.count)
        for token in sorted {
            map[token.path] = token
        }
        self.indexByPath = map
    }

    public func token(at path: String) -> ResolvedToken? {
        indexByPath[path]
    }

    public func color(at path: String) -> SRGBColor? {
        guard case .color(let color) = indexByPath[path]?.value else { return nil }
        return color
    }

    public func dimension(at path: String) -> DimensionValue? {
        guard case .dimension(let dim) = indexByPath[path]?.value else { return nil }
        return dim
    }

    public func typography(at path: String) -> TypographyValue? {
        guard case .typography(let typo) = indexByPath[path]?.value else { return nil }
        return typo
    }

    enum CodingKeys: String, CodingKey {
        case tokens
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decode([ResolvedToken].self, forKey: .tokens)
        self.init(tokens: decoded)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tokens, forKey: .tokens)
    }
}

/// Typed errors emitted while parsing or resolving W3C DTCG 2025.10 documents.
public enum DTCGError: Error, LocalizedError, Equatable, Sendable {
    case invalidJSON(String)
    case missingType(token: String)
    case unsupportedType(token: String, type: String)
    case cyclicAlias(path: [String])
    case unresolvedAlias(token: String, reference: String)
    case invalidColor(token: String, raw: String)
    case invalidDimension(token: String, raw: String)
    case invalidValue(token: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let detail):
            "Invalid DTCG JSON: \(detail)"
        case .missingType(let token):
            "Token '\(token)' is missing '$type' and has no inherited group '$type'."
        case .unsupportedType(let token, let type):
            "Token '\(token)' uses unsupported '$type': '\(type)'."
        case .cyclicAlias(let path):
            "Cyclic alias detected: \(path.joined(separator: " -> "))"
        case .unresolvedAlias(let token, let ref):
            "Token '\(token)' references unknown alias '{\(ref)}'."
        case .invalidColor(let token, let raw):
            "Token '\(token)' has invalid color value '\(raw)'."
        case .invalidDimension(let token, let raw):
            "Token '\(token)' has invalid dimension value '\(raw)'."
        case .invalidValue(let token, let detail):
            "Token '\(token)' has invalid value: \(detail)"
        }
    }
}

/// Internal Sendable JSON value representation for parsing arbitrary W3C DTCG 2025.10 trees.
private enum JSONNode: Sendable {
    case object([String: JSONNode])
    case array([JSONNode])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    static func fromAny(_ raw: Any) throws -> JSONNode {
        if raw is NSNull { return .null }
        if let dict = raw as? [String: Any] {
            var mapped: [String: JSONNode] = [:]
            mapped.reserveCapacity(dict.count)
            for (k, v) in dict {
                mapped[k] = try fromAny(v)
            }
            return .object(mapped)
        }
        if let arr = raw as? [Any] {
            return .array(try arr.map { try fromAny($0) })
        }
        if let str = raw as? String {
            return .string(str)
        }
        if let num = raw as? NSNumber {
            // Distinguish Bool from numeric NSNumber via CFBooleanGetTypeID
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            return .number(num.doubleValue)
        }
        throw DTCGError.invalidJSON("Unsupported JSON node type.")
    }
}

private struct RawTokenEntry: Sendable {
    let path: String
    let explicitType: String?
    let inheritedType: String?
    let rawValue: JSONNode
    let description: String?
    let extensions: [String: String]
}

/// W3C Design Tokens Community Group (DTCG) 2025.10 document parser and cycle-safe `{alias}` resolver.
public struct DTCGDocument: Sendable {
    private let rawTokens: [String: RawTokenEntry]
    /// Non-DTCG auxiliary mapping groups (e.g. `harmonySemanticMap`) gracefully skipped during parsing.
    public let skippedAuxiliaryGroups: [String]

    public var tokenPaths: [String] {
        rawTokens.keys.sorted()
    }

    public init(jsonData: Data) throws {
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: jsonData, options: [])
        } catch {
            throw DTCGError.invalidJSON(error.localizedDescription)
        }
        guard let rootDict = obj as? [String: Any] else {
            throw DTCGError.invalidJSON("Root DTCG document must be a JSON object.")
        }
        let rootNode = try JSONNode.fromAny(rootDict)
        var collected: [String: RawTokenEntry] = [:]
        var skipped: [String] = []
        try Self.collectTokens(
            node: rootNode,
            prefix: [],
            inheritedType: nil,
            into: &collected,
            skippedAuxiliaryGroups: &skipped
        )
        self.rawTokens = collected
        self.skippedAuxiliaryGroups = skipped.sorted()
    }

    public init(jsonString: String) throws {
        guard let data = jsonString.data(using: .utf8) else {
            throw DTCGError.invalidJSON("Input string is not valid UTF-8.")
        }
        try self.init(jsonData: data)
    }

    /// Resolves every token in the document, expanding `{alias}` references with cycle detection.
    public func resolve() throws -> ResolvedTokenSet {
        var resolvedCache: [String: ResolvedToken] = [:]
        resolvedCache.reserveCapacity(rawTokens.count)

        for path in rawTokens.keys.sorted() {
            _ = try resolveToken(at: path, visiting: [], cache: &resolvedCache)
        }

        return ResolvedTokenSet(tokens: Array(resolvedCache.values))
    }

    // MARK: - Tree Collection

    private static func collectTokens(
        node: JSONNode,
        prefix: [String],
        inheritedType: String?,
        into collected: inout [String: RawTokenEntry],
        skippedAuxiliaryGroups: inout [String]
    ) throws {
        guard case .object(let dict) = node else { return }

        let groupType: String?
        if case .string(let t) = dict["$type"] {
            groupType = t
        } else {
            groupType = inheritedType
        }

        if let rawVal = dict["$value"] {
            let path = prefix.joined(separator: ".")
            let desc: String?
            if case .string(let d) = dict["$description"] { desc = d } else { desc = nil }
            let exts = extractExtensions(from: dict["$extensions"])
            let explicitType: String?
            if case .string(let t) = dict["$type"] { explicitType = t } else { explicitType = nil }
            collected[path] = RawTokenEntry(
                path: path,
                explicitType: explicitType,
                inheritedType: inheritedType,
                rawValue: rawVal,
                description: desc,
                extensions: exts
            )
            return
        }

        for key in dict.keys.sorted() {
            if key.hasPrefix("$") { continue }
            guard let child = dict[key] else { continue }
            if groupType == nil && isAuxiliaryNonDTCGGroup(key: key, node: child) {
                skippedAuxiliaryGroups.append((prefix + [key]).joined(separator: "."))
                continue
            }
            try collectTokens(
                node: child,
                prefix: prefix + [key],
                inheritedType: groupType,
                into: &collected,
                skippedAuxiliaryGroups: &skippedAuxiliaryGroups
            )
        }
    }

    /// Identifies non-DTCG auxiliary mapping blocks (such as `harmonySemanticMap`) that contain
    /// no `$type` declarations anywhere in their subtree and should not fail DTCG validation.
    private static func isAuxiliaryNonDTCGGroup(key: String, node: JSONNode) -> Bool {
        guard case .object(let dict) = node, dict["$value"] == nil else {
            return false
        }
        guard !subtreeHasExplicitType(node) else {
            return false
        }
        let lower = key.lowercased()
        if lower.hasSuffix("map")
            || lower.hasSuffix("mapping")
            || lower.hasSuffix("mappings")
            || lower.hasSuffix("overrides")
            || lower == "metadata"
            || lower == "meta"
        {
            return true
        }
        return subtreeHasOnlyPlatformResourceValues(node)
    }

    private static func subtreeHasExplicitType(_ node: JSONNode) -> Bool {
        guard case .object(let dict) = node else { return false }
        if dict["$type"] != nil { return true }
        for (k, child) in dict where !k.hasPrefix("$") {
            if subtreeHasExplicitType(child) { return true }
        }
        return false
    }

    private static func subtreeHasOnlyPlatformResourceValues(_ node: JSONNode) -> Bool {
        var foundNonAliasLeaf = false
        func visit(_ current: JSONNode) -> Bool {
            guard case .object(let dict) = current else { return true }
            if let rawVal = dict["$value"] {
                guard case .string(let s) = rawVal else { return false }
                if extractAliasTarget(s) != nil {
                    return true
                }
                foundNonAliasLeaf = true
                return s.hasPrefix("sys.")
                    || s.hasPrefix("$r(")
                    || s.hasPrefix("@")
                    || s.hasPrefix("res.")
                    || s.hasPrefix("ohos.")
            }
            for (k, child) in dict where !k.hasPrefix("$") {
                if !visit(child) { return false }
            }
            return true
        }
        return visit(node) && foundNonAliasLeaf
    }

    private static func extractExtensions(from node: JSONNode?) -> [String: String] {
        guard case .object(let dict) = node else { return [:] }
        var flat: [String: String] = [:]
        for (k, v) in dict {
            switch v {
            case .string(let s): flat[k] = s
            case .number(let n): flat[k] = String(n)
            case .bool(let b): flat[k] = b ? "true" : "false"
            case .object(let nested):
                for (nk, nv) in nested {
                    if case .string(let s) = nv { flat["\(k).\(nk)"] = s }
                    else if case .number(let n) = nv { flat["\(k).\(nk)"] = String(n) }
                }
            default:
                break
            }
        }
        return flat
    }

    // MARK: - Cycle-Safe Alias Resolution

    private func resolveToken(
        at path: String,
        visiting: [String],
        cache: inout [String: ResolvedToken]
    ) throws -> ResolvedToken {
        if let existing = cache[path] {
            return existing
        }
        if visiting.contains(path) {
            throw DTCGError.cyclicAlias(path: visiting + [path])
        }
        guard let entry = rawTokens[path] else {
            let caller = visiting.last ?? "<root>"
            throw DTCGError.unresolvedAlias(token: caller, reference: path)
        }

        let nextVisiting = visiting + [path]

        // Direct string alias `{group.token}`
        if case .string(let str) = entry.rawValue, let aliasTarget = Self.extractAliasTarget(str) {
            let target = try resolveToken(at: aliasTarget, visiting: nextVisiting, cache: &cache)
            let tokenType: DTCGTokenType
            if let explicit = entry.explicitType ?? entry.inheritedType {
                guard let parsed = DTCGTokenType(rawValue: explicit) else {
                    throw DTCGError.unsupportedType(token: path, type: explicit)
                }
                tokenType = parsed
            } else {
                tokenType = target.type
            }
            let resolved = ResolvedToken(
                path: path,
                type: tokenType,
                value: target.value,
                description: entry.description ?? target.description,
                extensions: entry.extensions
            )
            cache[path] = resolved
            return resolved
        }

        guard let rawTypeStr = entry.explicitType ?? entry.inheritedType else {
            throw DTCGError.missingType(token: path)
        }
        guard let tokenType = DTCGTokenType(rawValue: rawTypeStr) else {
            throw DTCGError.unsupportedType(token: path, type: rawTypeStr)
        }

        let value = try parseValue(
            entry.rawValue,
            as: tokenType,
            tokenPath: path,
            visiting: nextVisiting,
            cache: &cache
        )
        let resolved = ResolvedToken(
            path: path,
            type: tokenType,
            value: value,
            description: entry.description,
            extensions: entry.extensions
        )
        cache[path] = resolved
        return resolved
    }

    private static func extractAliasTarget(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"), trimmed.count >= 3 else {
            return nil
        }
        let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inner.isEmpty, !inner.contains("{"), !inner.contains("}") else {
            return nil
        }
        return inner
    }

    // MARK: - Typed Value Parsers

    private func parseValue(
        _ node: JSONNode,
        as type: DTCGTokenType,
        tokenPath: String,
        visiting: [String],
        cache: inout [String: ResolvedToken]
    ) throws -> ResolvedTokenValue {
        switch type {
        case .color:
            return .color(try parseColor(node, tokenPath: tokenPath))
        case .dimension:
            return .dimension(try parseDimension(node, tokenPath: tokenPath))
        case .fontFamily:
            switch node {
            case .string(let s):
                return .fontFamily([s])
            case .array(let arr):
                let families = try arr.map { elem -> String in
                    guard case .string(let s) = elem else {
                        throw DTCGError.invalidValue(token: tokenPath, detail: "fontFamily array elements must be strings.")
                    }
                    return s
                }
                return .fontFamily(families)
            default:
                throw DTCGError.invalidValue(token: tokenPath, detail: "fontFamily must be string or array of strings.")
            }
        case .fontWeight:
            switch node {
            case .number(let n):
                return .fontWeight(Int(n.rounded()))
            case .string(let s):
                return .fontWeight(Self.namedFontWeight(s) ?? 400)
            default:
                throw DTCGError.invalidValue(token: tokenPath, detail: "fontWeight must be number or named weight.")
            }
        case .duration:
            switch node {
            case .string(let s):
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasSuffix("ms"), let v = Double(trimmed.dropLast(2)) {
                    return .durationMs(v)
                }
                if trimmed.hasSuffix("s"), let v = Double(trimmed.dropLast(1)) {
                    return .durationMs(v * 1000.0)
                }
                throw DTCGError.invalidValue(token: tokenPath, detail: "Invalid duration '\(s)'.")
            case .object(let dict):
                guard case .number(let v) = dict["value"], case .string(let u) = dict["unit"] else {
                    throw DTCGError.invalidValue(token: tokenPath, detail: "Duration object requires numeric value and unit.")
                }
                return .durationMs(u == "s" ? v * 1000.0 : v)
            default:
                throw DTCGError.invalidValue(token: tokenPath, detail: "Duration must be string or object.")
            }
        case .cubicBezier:
            guard case .array(let arr) = node, arr.count == 4 else {
                throw DTCGError.invalidValue(token: tokenPath, detail: "cubicBezier must be a 4-element number array.")
            }
            let nums = try arr.map { elem -> Double in
                guard case .number(let n) = elem else {
                    throw DTCGError.invalidValue(token: tokenPath, detail: "cubicBezier elements must be numbers.")
                }
                return n
            }
            return .cubicBezier(nums)
        case .number:
            guard case .number(let n) = node else {
                throw DTCGError.invalidValue(token: tokenPath, detail: "Expected numeric value.")
            }
            return .number(n)
        case .typography:
            return .typography(try parseTypography(node, tokenPath: tokenPath, visiting: visiting, cache: &cache))
        case .shadow, .border:
            return .string("\(node)")
        }
    }

    private func parseColor(_ node: JSONNode, tokenPath: String) throws -> SRGBColor {
        switch node {
        case .string(let hex):
            guard let color = SRGBColor(hex: hex) else {
                throw DTCGError.invalidColor(token: tokenPath, raw: hex)
            }
            return color
        case .object(let dict):
            // DTCG 2025.10 color object: { colorSpace: "srgb", components: [r, g, b], alpha?: 1, hex?: "#..." }
            if case .array(let comps) = dict["components"], comps.count >= 3 {
                guard
                    case .number(let r) = comps[0],
                    case .number(let g) = comps[1],
                    case .number(let b) = comps[2]
                else {
                    throw DTCGError.invalidColor(token: tokenPath, raw: "non-numeric components")
                }
                let alpha: Double
                if case .number(let a) = dict["alpha"] { alpha = a } else { alpha = 1.0 }
                return SRGBColor(r: r, g: g, b: b, a: alpha)
            }
            if case .string(let hex) = dict["hex"], let color = SRGBColor(hex: hex) {
                return color
            }
            throw DTCGError.invalidColor(token: tokenPath, raw: "missing components or hex")
        default:
            throw DTCGError.invalidColor(token: tokenPath, raw: "unsupported color node")
        }
    }

    private func parseDimension(_ node: JSONNode, tokenPath: String) throws -> DimensionValue {
        switch node {
        case .string(let str):
            guard let dim = DimensionValue.parse(str) else {
                throw DTCGError.invalidDimension(token: tokenPath, raw: str)
            }
            return dim
        case .object(let dict):
            guard
                case .number(let val) = dict["value"],
                case .string(let unitStr) = dict["unit"],
                let unit = DimensionUnit(rawValue: unitStr)
            else {
                throw DTCGError.invalidDimension(token: tokenPath, raw: "invalid dimension object")
            }
            return DimensionValue(value: val, unit: unit)
        default:
            throw DTCGError.invalidDimension(token: tokenPath, raw: "unsupported dimension node")
        }
    }

    private func parseTypography(
        _ node: JSONNode,
        tokenPath: String,
        visiting: [String],
        cache: inout [String: ResolvedToken]
    ) throws -> TypographyValue {
        guard case .object(let dict) = node else {
            throw DTCGError.invalidValue(token: tokenPath, detail: "typography token must be an object.")
        }

        // fontFamily
        let families: [String]
        if let ffNode = dict["fontFamily"] {
            if case .string(let s) = ffNode, let alias = Self.extractAliasTarget(s) {
                let target = try resolveToken(at: alias, visiting: visiting, cache: &cache)
                if case .fontFamily(let f) = target.value { families = f } else { families = ["system-ui"] }
            } else if case .string(let s) = ffNode {
                families = [s]
            } else if case .array(let arr) = ffNode {
                families = arr.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
            } else {
                families = ["system-ui"]
            }
        } else {
            families = ["system-ui"]
        }

        // fontSize
        guard let fsNode = dict["fontSize"] else {
            throw DTCGError.invalidValue(token: tokenPath, detail: "typography token missing fontSize.")
        }
        let fontSize: DimensionValue
        if case .string(let s) = fsNode, let alias = Self.extractAliasTarget(s) {
            let target = try resolveToken(at: alias, visiting: visiting, cache: &cache)
            guard case .dimension(let dim) = target.value else {
                throw DTCGError.invalidValue(token: tokenPath, detail: "fontSize alias '\(alias)' did not resolve to a dimension.")
            }
            fontSize = dim
        } else {
            fontSize = try parseDimension(fsNode, tokenPath: "\(tokenPath).fontSize")
        }

        // fontWeight
        let fontWeight: Int
        if let fwNode = dict["fontWeight"] {
            if case .string(let s) = fwNode, let alias = Self.extractAliasTarget(s) {
                let target = try resolveToken(at: alias, visiting: visiting, cache: &cache)
                if case .fontWeight(let w) = target.value { fontWeight = w } else { fontWeight = 400 }
            } else if case .number(let n) = fwNode {
                fontWeight = Int(n.rounded())
            } else if case .string(let s) = fwNode {
                fontWeight = Self.namedFontWeight(s) ?? 400
            } else {
                fontWeight = 400
            }
        } else {
            fontWeight = 400
        }

        // lineHeight
        let lineHeight: Double
        if let lhNode = dict["lineHeight"] {
            if case .string(let s) = lhNode, let alias = Self.extractAliasTarget(s) {
                let target = try resolveToken(at: alias, visiting: visiting, cache: &cache)
                if case .number(let n) = target.value { lineHeight = n } else { lineHeight = 1.5 }
            } else if case .number(let n) = lhNode {
                lineHeight = n
            } else {
                throw DTCGError.invalidValue(token: tokenPath, detail: "typography lineHeight must be numeric.")
            }
        } else {
            lineHeight = 1.5
        }

        // letterSpacing (optional)
        let letterSpacing: DimensionValue?
        if let lsNode = dict["letterSpacing"] {
            if case .string(let s) = lsNode, let alias = Self.extractAliasTarget(s) {
                let target = try resolveToken(at: alias, visiting: visiting, cache: &cache)
                if case .dimension(let d) = target.value { letterSpacing = d } else { letterSpacing = nil }
            } else {
                letterSpacing = try parseDimension(lsNode, tokenPath: "\(tokenPath).letterSpacing")
            }
        } else {
            letterSpacing = nil
        }

        return TypographyValue(
            fontFamily: families,
            fontSize: fontSize,
            fontWeight: fontWeight,
            lineHeight: lineHeight,
            letterSpacing: letterSpacing
        )
    }

    private static func namedFontWeight(_ name: String) -> Int? {
        switch name.lowercased() {
        case "thin", "hairline": 100
        case "extra-light", "ultra-light": 200
        case "light": 300
        case "normal", "regular": 400
        case "medium": 500
        case "semi-bold", "demi-bold": 600
        case "bold": 700
        case "extra-bold", "ultra-bold": 800
        case "black", "heavy": 900
        default: Int(name)
        }
    }
}
