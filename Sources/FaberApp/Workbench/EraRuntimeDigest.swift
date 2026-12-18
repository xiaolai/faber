#if DirectStudio && !FABER_APP_STORE
import Foundation

/// Quiet Era & Runtime digest for `HIGAtlasWindowView`.
/// `Use these rules` never runs from this type. The atlas confirms first, then `commitEraAdoption` writes one target field.
enum FaberEraTargetEditor {
    struct Adoption: Equatable, Sendable {
        let platformKey: String
        let field: String
        let previous: String
        let proposed: String
    }

    static func resolvedKey(yaml: String, requested: String) -> String? {
        let lines = bodyLines(yaml)
        if blockIndexes(in: lines, key: requested) != nil { return requested }
        if requested == "ios" || requested == "macos", blockIndexes(in: lines, key: "apple") != nil {
            return "apple"
        }
        return nil
    }

    static func currentValue(yaml: String, platformKey: String, field: String) -> String? {
        guard let key = resolvedKey(yaml: yaml, requested: platformKey) else { return nil }
        let lines = bodyLines(yaml)
        guard let indexes = blockIndexes(in: lines, key: key) else { return nil }
        let block = lines[indexes].joined(separator: "\n")
        return readField(in: block, field: field)?.value
    }

    /// Replaces one era field inside one platform block. `minOS` and every other key stay byte-identical.
    static func apply(yaml: String, platformKey: String, field: String, proposed: String) -> (yaml: String, adoption: Adoption)? {
        guard isSafeProposed(proposed), field != "minOS" else { return nil }
        let trailingNewline = yaml.hasSuffix("\n")
        var lines = bodyLines(yaml)
        guard let indexes = blockIndexes(in: lines, key: platformKey) else { return nil }
        let block = lines[indexes].joined(separator: "\n")
        guard let edited = replaceField(in: block, field: field, proposed: proposed) else { return nil }
        lines.replaceSubrange(indexes, with: edited.block.components(separatedBy: "\n"))
        var updated = lines.joined(separator: "\n")
        if trailingNewline { updated.append("\n") }
        return (
            updated,
            Adoption(platformKey: platformKey, field: field, previous: edited.previous, proposed: proposed)
        )
    }

    static func isSafeProposed(_ value: String) -> Bool {
        value.wholeMatch(of: /[0-9]+(?:\.[0-9]+)*(?:\([0-9]+\))?/) != nil
    }

    static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        func parts(_ text: String) -> [Int] {
            let head = text.split(separator: "(", maxSplits: 1).first.map(String.init) ?? text
            return head.split(separator: ".").compactMap { Int($0) }
        }
        let left = parts(lhs)
        let right = parts(rhs)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b }
        }
        return false
    }

    private static func bodyLines(_ yaml: String) -> [String] {
        var lines = yaml.components(separatedBy: "\n")
        if yaml.hasSuffix("\n"), lines.last == "" { lines.removeLast() }
        return lines
    }

    private static func indent(of line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.count
    }

    private static func isRootKey(_ line: String) -> Bool {
        guard !line.isEmpty, !line.hasPrefix(" "), !line.hasPrefix("\t"), !line.hasPrefix("#") else { return false }
        guard let colon = line.firstIndex(of: ":") else { return false }
        let key = line[..<colon]
        return !key.isEmpty && key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func blockIndexes(in lines: [String], key: String) -> Range<Int>? {
        guard let platforms = lines.firstIndex(where: { isRootKey($0) && $0.hasPrefix("platforms:") }) else { return nil }
        var sectionEnd = lines.count
        if platforms + 1 < lines.count {
            for index in (platforms + 1)..<lines.count where isRootKey(lines[index]) {
                sectionEnd = index
                break
            }
        }
        let prefix = key + ":"
        guard let keyLine = (platforms + 1..<sectionEnd).first(where: {
            lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix(prefix)
        }) else { return nil }
        let keyIndent = indent(of: lines[keyLine])
        var last = keyLine
        var index = keyLine + 1
        while index < sectionEnd {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                last = index
                index += 1
                continue
            }
            if indent(of: line) <= keyIndent { break }
            last = index
            index += 1
        }
        return keyLine..<(last + 1)
    }

    private struct FieldRead {
        let value: String
        let tokenRange: Range<String.Index>
        let token: String
    }

    private static func readField(in block: String, field: String) -> FieldRead? {
        let pattern = "(^|[^A-Za-z0-9_])(" + NSRegularExpression.escapedPattern(for: field) + ")(\\s*:\\s*)(\"[^\"]*\"|'[^']*'|[^\\s,}#]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(block.startIndex..., in: block)
        guard let match = regex.firstMatch(in: block, range: nsRange),
              let tokenRange = Range(match.range(at: 4), in: block) else { return nil }
        let token = String(block[tokenRange])
        return FieldRead(value: unquote(token), tokenRange: tokenRange, token: token)
    }

    private static func replaceField(in block: String, field: String, proposed: String) -> (block: String, previous: String)? {
        guard let read = readField(in: block, field: field), read.value != proposed else { return nil }
        var updated = block
        updated.replaceSubrange(read.tokenRange, with: requote(original: read.token, proposed: proposed))
        return (updated, read.value)
    }

    private static func unquote(_ token: String) -> String {
        guard token.count >= 2 else { return token }
        if token.hasPrefix("\""), token.hasSuffix("\"") { return String(token.dropFirst().dropLast()) }
        if token.hasPrefix("'"), token.hasSuffix("'") { return String(token.dropFirst().dropLast()) }
        return token
    }

    private static func requote(original: String, proposed: String) -> String {
        if original.hasPrefix("\"") { return "\"\(proposed)\"" }
        if original.hasPrefix("'") { return "'\(proposed)'" }
        return proposed
    }
}

struct EraRuntimeCard: Identifiable, Equatable, Sendable {
    let platformKey: String
    let title: String
    let lines: [String]
    let designChip: String
    let toolsChip: String
    let field: String
    let proposed: String
    let current: String?
    let needsAttention: Bool

    var id: String { platformKey }

    var canAdopt: Bool {
        guard let current, current != proposed, FaberEraTargetEditor.isSafeProposed(proposed) else { return false }
        return FaberEraTargetEditor.precedes(current, proposed)
    }
}

enum FaberEraDigest {
    private struct CatalogEntry {
        let platformKey: String
        let pinsKey: String
        let folders: [String]
        let title: String
        let lines: [String]
        let field: String
        let proposed: String
        let floorField: String?
        let floor: String?
    }

    private static let catalog: [CatalogEntry] = [
        CatalogEntry(
            platformKey: "ios", pinsKey: "ios", folders: ["ios", "apple"],
            title: "What changed in iOS 27",
            lines: [
                "Keep TabView and the 44pt hit floor. Compact navigation stays a native tab bar.",
                "Liquid Glass stays on floating controls. Nested glass and fake bezels stay out.",
                "Adopting 27.0 tags new findings era-shift. It does not call them regressions."
            ],
            field: "targetOS", proposed: "27.0", floorField: "minOS", floor: "26.0"
        ),
        CatalogEntry(
            platformKey: "macos", pinsKey: "macos", folders: ["macos", "apple"],
            title: "What changed in macOS 27",
            lines: [
                "NavigationSplitView, the unified toolbar, and Inspector stay the native shell.",
                "Icon-only toolbar controls keep an accessible name and a 28pt hit area.",
                "Adopting 27.0 writes targetOS only. minOS and virtual machines stay put."
            ],
            field: "targetOS", proposed: "27.0", floorField: "minOS", floor: "26.0"
        ),
        CatalogEntry(
            platformKey: "android", pinsKey: "android", folders: ["android"],
            title: "What changed in Android 36",
            lines: [
                "Material 3 Expressive navigation follows the window size class, not an iOS tab clone.",
                "Foldable postures stay explicit: phone, tablet, folded, half-open, and unfolded.",
                "Runtime canaries must be present before Tools reads Runtime ready."
            ],
            field: "targetSdk", proposed: "36", floorField: nil, floor: nil
        ),
        CatalogEntry(
            platformKey: "windows", pinsKey: "windows", folders: ["windows"],
            title: "What changed in Windows 11",
            lines: [
                "TitleBar, NavigationView, and CommandBar stay Fluent 2. Do not paint a macOS toolbar.",
                "WinAppSDK 1.8 remains the tools pin beside targetOS 10.0.26100.",
                "A missing runtime image keeps the Tools chip on Runtime missing."
            ],
            field: "targetOS", proposed: "10.0.26100", floorField: "minOS", floor: nil
        ),
        CatalogEntry(
            platformKey: "linux", pinsKey: "linux", folders: ["linux"],
            title: "What changed in GNOME Adwaita",
            lines: [
                "Libadwaita windows, header bars, and view switchers stay the native shell.",
                "GTK 4.16 and Libadwaita 1.8 are the current tools pair.",
                "Do not restyle Adwaita controls with iOS grouped lists."
            ],
            field: "gtk", proposed: "4.16", floorField: nil, floor: nil
        ),
        CatalogEntry(
            platformKey: "harmony", pinsKey: "harmony", folders: ["harmony", "harmonyos"],
            title: "What changed in HarmonyOS NEXT",
            lines: [
                "ArkUI navigation and foldable postures follow HarmonyOS Design, not Material clones.",
                "The era target is the Harmony target version. compatible and compile stay untouched.",
                "Sampled capture stays badged until a consented capture runtime is ready."
            ],
            field: "target", proposed: "26.0.0", floorField: nil, floor: nil
        ),
        CatalogEntry(
            platformKey: "web", pinsKey: "web", folders: ["web"],
            title: "What changed in Web Baseline 2026",
            lines: [
                "Landmarks, 24px targets, and visible focus rings stay the web contract.",
                "Baseline 2026 and WCAG 2.2 are the design pin. Do not invent a native titlebar.",
                "A missing browser runtime keeps Tools on Runtime missing."
            ],
            field: "baseline", proposed: "2026", floorField: nil, floor: nil
        ),
    ]

    static func cards(guidelinesDirectory: URL?, projectYAML: String?) -> [EraRuntimeCard] {
        let missing = missingRuntimes(guidelinesDirectory: guidelinesDirectory)
        let stale = hasStaleCitation(guidelinesDirectory: guidelinesDirectory)
        return catalog.map { entry in
            let current = projectYAML.flatMap {
                FaberEraTargetEditor.currentValue(yaml: $0, platformKey: entry.platformKey, field: entry.field)
            }
            let floorValue = entry.floorField.flatMap { field in
                projectYAML.flatMap { FaberEraTargetEditor.currentValue(yaml: $0, platformKey: entry.platformKey, field: field) }
            }
            let runtimeMissing = missing.contains(entry.pinsKey)
            let eraMoved = current.map { FaberEraTargetEditor.precedes($0, entry.proposed) } ?? false
            let floorMoved = entry.floor.flatMap { floor in
                floorValue.map { FaberEraTargetEditor.precedes($0, floor) }
            } ?? false
            let lines = digestLines(guidelinesDirectory: guidelinesDirectory, folders: entry.folders) ?? entry.lines
            let design = eraMoved || current == nil ? "Design · \(entry.proposed)" : "Design · Current"
            return EraRuntimeCard(
                platformKey: entry.platformKey,
                title: entry.title,
                lines: Array(lines.prefix(3)),
                designChip: design,
                toolsChip: runtimeMissing ? "Tools · Runtime missing" : "Tools · Runtime ready",
                field: entry.field,
                proposed: entry.proposed,
                current: current,
                needsAttention: runtimeMissing || eraMoved || floorMoved || stale
            )
        }
    }

    static func needsAttention(guidelinesDirectory: URL?, projectYAML: String?) -> Bool {
        cards(guidelinesDirectory: guidelinesDirectory, projectYAML: projectYAML).contains(where: \.needsAttention)
    }

    private static func digestLines(guidelinesDirectory: URL?, folders: [String]) -> [String]? {
        guard let guidelinesDirectory else { return nil }
        for folder in folders {
            let url = guidelinesDirectory.appendingPathComponent(folder, isDirectory: true).appendingPathComponent("digest.md")
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let lines = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") && $0 != "---" }
            if !lines.isEmpty { return Array(lines.prefix(3)) }
        }
        return nil
    }

    private static func missingRuntimes(guidelinesDirectory: URL?) -> Set<String> {
        guard let guidelinesDirectory else { return [] }
        let url = guidelinesDirectory.appendingPathComponent("pins.lock.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let platforms = root["platforms"] as? [String: Any] else { return [] }
        var missing: Set<String> = []
        for (key, value) in platforms {
            let record = value as? [String: Any]
            let runtime = record?["runtimeImageSHA256"] as? String
            if runtime == nil || runtime?.isEmpty == true {
                missing.insert(key)
            }
        }
        return missing
    }

    private static func hasStaleCitation(guidelinesDirectory: URL?) -> Bool {
        guard let guidelinesDirectory,
              let items = try? FileManager.default.contentsOfDirectory(
                at: guidelinesDirectory,
                includingPropertiesForKeys: nil
              ) else { return false }
        for item in items {
            let citations = item.appendingPathComponent("citations.json")
            if let text = try? String(contentsOf: citations, encoding: .utf8), text.contains("STALE_CITATION") {
                return true
            }
        }
        return false
    }
}
#endif
