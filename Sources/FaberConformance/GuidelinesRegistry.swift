@_exported import FaberPortableCore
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

// MARK: - YAML Adapter (delegates to FaberPortableCore.PortableYAMLParser)

private enum MiniYAMLParser {
    static func parse(_ text: String, path: String) throws -> PortableYAMLValue {
        do {
            return try PortableYAMLParser.parse(text, path: path)
        } catch let PortableYAMLError.invalidYAML(p, detail) {
            throw GuidelinesRegistryError.invalidYAML(path: p, detail: detail)
        }
    }
}
