import FaberRust
@_exported import FaberPortableCore
import FaberProtocol
import FaberSpecEngine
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

public struct BehavioralContractPlatformEntry: Codable, Equatable, Hashable, Sendable {
    public let platform: String
    public let nativeConstructs: [String]
    public let verificationProbe: String
    public let antiPatterns: [String]
    public let notes: String

    public init(
        platform: String,
        nativeConstructs: [String] = [],
        verificationProbe: String = "",
        antiPatterns: [String] = [],
        notes: String = ""
    ) {
        self.platform = platform
        self.nativeConstructs = nativeConstructs
        self.verificationProbe = verificationProbe
        self.antiPatterns = antiPatterns
        self.notes = notes
    }
}

public struct BehavioralContract: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let intent: String
    public let oracleVerification: String
    public let sharedInvariants: [String]
    public let platforms: [String: BehavioralContractPlatformEntry]

    public init(
        id: String,
        title: String,
        intent: String,
        oracleVerification: String,
        sharedInvariants: [String] = [],
        platforms: [String: BehavioralContractPlatformEntry] = [:]
    ) {
        self.id = id
        self.title = title
        self.intent = intent
        self.oracleVerification = oracleVerification
        self.sharedInvariants = sharedInvariants
        self.platforms = platforms
    }
}

public enum GuidelinesRegistryError: Error, LocalizedError, Equatable, Sendable {
    case guidelinesDirectoryNotFound(searchedPaths: [String])
    case missingRulePack(platform: String, path: String)
    case corruptBundle(detail: String)
    case invalidYAML(path: String, detail: String)
    case invalidJSON(path: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .guidelinesDirectoryNotFound(let paths):
            "Guidelines directory not found. Searched: \(paths.joined(separator: ", "))."
        case .missingRulePack(let platform, let path):
            "Missing required rule pack for platform '\(platform)' at '\(path)'."
        case .corruptBundle(let detail):
            "Corrupt guidelines bundle: \(detail)"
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
    public let specRegistry: FaberSpecRegistry?

    public init(guidelinesDirectory: URL? = nil, specRegistry: FaberSpecRegistry? = nil) {
        self.guidelinesDirectory = guidelinesDirectory
        self.specRegistry = specRegistry
    }

    public init(specRegistry: FaberSpecRegistry) {
        self.guidelinesDirectory = nil
        self.specRegistry = specRegistry
    }

    /// Canonical embedded or explicitly bound spec registry version.
    public var bundleVersion: String {
        (specRegistry ?? .shared).registryVersion
    }

    /// Canonical embedded or explicitly bound `pins.lock.json` SHA-256 digest.
    public var bundleSHA256: String {
        (specRegistry ?? .shared).pin.guidelinesSHA256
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
            let shareDirName = FaberRuntimeProfile.current.shareDirName
            candidates.append(parentDir.appendingPathComponent("share/\(shareDirName)/guidelines", isDirectory: true))
            if shareDirName != "faber" {
                candidates.append(parentDir.appendingPathComponent("share/faber/guidelines", isDirectory: true))
            }
        }

        var cwd = URL(fileURLWithPath: fm.currentDirectoryPath).standardizedFileURL
        for _ in 0..<6 {
            candidates.append(cwd.appendingPathComponent("guidelines", isDirectory: true))
            let parent = cwd.deletingLastPathComponent()
            if parent.path == cwd.path { break }
            cwd = parent
        }

        let profile = FaberRuntimeProfile.current
        candidates.append(FaberEnvironment.userLocalShareDirectory(shareDirName: profile.shareDirName).appendingPathComponent("guidelines", isDirectory: true))
        if profile.shareDirName != "faber" {
            candidates.append(FaberEnvironment.userLocalShareDirectory(shareDirName: "faber").appendingPathComponent("guidelines", isDirectory: true))
        }
        candidates.append(URL(fileURLWithPath: "/Applications/\(profile.appBundleName)/Contents/Resources/guidelines", isDirectory: true))
        candidates.append(FaberEnvironment.userApplicationsDirectory.appendingPathComponent("\(profile.appBundleName)/Contents/Resources/guidelines", isDirectory: true))
        if profile.appBundleName != "Faber.app" {
            candidates.append(URL(fileURLWithPath: "/Applications/Faber.app/Contents/Resources/guidelines", isDirectory: true))
            candidates.append(FaberEnvironment.userApplicationsDirectory.appendingPathComponent("Faber.app/Contents/Resources/guidelines", isDirectory: true))
        }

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
                if faber_registry_directory_v1(isDir.boolValue, hasCrosswalk, hasWeb) {
                    return candidate
                }
            }
        }

        throw GuidelinesRegistryError.guidelinesDirectoryNotFound(searchedPaths: unique.map(\.path))
    }

    public func loadRules(platform: PlatformID? = nil) throws -> [GuidelineRule] {
        // Default path (no explicit filesystem override): lock strictly to the exact same
        // embedded `FaberSpecRegistry` bundle and version as `PortableGuidelinesStore`.
        if faber_registry_source_v1(guidelinesDirectory != nil, false, false) == 0 {
            let store = PortableGuidelinesStore(registry: specRegistry ?? .shared)
            return try store.loadRules(platform: platform)
        }

        let root = try resolveGuidelinesDirectory()
        let fm = FileManager.default
        let lockURL = root.appendingPathComponent("pins.lock.json")
        let repoCandidate = root.deletingLastPathComponent()
        let pin = fm.fileExists(atPath: lockURL.path)
        let stacks = fm.fileExists(atPath: repoCandidate.appendingPathComponent("stacks").path)
        if faber_registry_source_v1(true, pin, stacks) == 1 {
            do {
                let store = try PortableGuidelinesStore.load(root: repoCandidate)
                return try store.loadRules(platform: platform)
            } catch let error as GuidelinesRegistryError {
                throw error
            } catch {
                throw GuidelinesRegistryError.corruptBundle(detail: error.localizedDescription)
            }
        }

        let targetPlatforms: [PlatformID]
        if let platform {
            targetPlatforms = [platform]
        } else {
            targetPlatforms = PlatformID.allCases.sorted { $0.guidelinesKey < $1.guidelinesKey }
        }

        var rules: [GuidelineRule] = []
        for target in targetPlatforms {
            let plat = target.guidelinesKey
            let fileURL = root.appendingPathComponent(plat).appendingPathComponent("rules.yaml")
            guard fm.fileExists(atPath: fileURL.path) else {
                throw GuidelinesRegistryError.missingRulePack(platform: plat, path: fileURL.path)
            }
            let data = try Data(contentsOf: fileURL)
            do {
                let parsed = try PortableGuidelinesStore.parseRules(from: data, platformKey: plat)
                rules.append(contentsOf: parsed)
            } catch let error as PortableGuidelinesError {
                throw GuidelinesRegistryError.invalidYAML(path: fileURL.path, detail: error.localizedDescription)
            }
        }
        return rules
    }

    public func rule(idOrAlias: String, platform: PlatformID? = nil) throws -> GuidelineRule? {
        let all = try loadRules(platform: platform)
        let ranks = all.map { rule in
            faber_rule_rank_v1(rule.id == idOrAlias, rule.legacyAliases.contains(idOrAlias),
                               platform != nil, rule.engineID == idOrAlias)
        }
        let index = faber_rule_selection_v1(ranks, ranks.count)
        return all.indices.contains(index) ? all[index] : nil
    }

    public func searchRules(query: String, platform: PlatformID? = nil) throws -> [GuidelineRule] {
        let needle = Array(query.precomposedStringWithCanonicalMapping.utf8)
        return try loadRules(platform: platform).filter { rule in
            let fields = [rule.id, rule.title, rule.description, rule.nativeFix] + rule.legacyAliases
            return fields.contains { field in
                let value = Array(field.precomposedStringWithCanonicalMapping.utf8)
                return faber_rule_search_v1(value, value.count, needle, needle.count)
            }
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

    public func loadBehavioralContracts() throws -> [BehavioralContract] {
        let root = try resolveGuidelinesDirectory()
        let fileURL = root.appendingPathComponent("crosswalk.yaml")
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let raw = try String(contentsOf: fileURL, encoding: .utf8)
        let parsed = try MiniYAMLParser.parse(raw, path: fileURL.path)
        guard let doc = parsed.mapValue else { return [] }
        return (doc["behavioral_contracts"]?.arrayValue ?? []).compactMap { item -> BehavioralContract? in
            guard let m = item.mapValue, let id = m["id"]?.stringValue, !id.isEmpty else { return nil }
            var platformEntries: [String: BehavioralContractPlatformEntry] = [:]
            if let platMap = m["platforms"]?.mapValue {
                for (platKey, platVal) in platMap {
                    guard let pm = platVal.mapValue else { continue }
                    platformEntries[platKey] = BehavioralContractPlatformEntry(
                        platform: platKey,
                        nativeConstructs: (pm["native_constructs"]?.arrayValue ?? []).compactMap(\.stringValue),
                        verificationProbe: pm["verification_probe"]?.stringValue ?? "",
                        antiPatterns: (pm["anti_patterns"]?.arrayValue ?? []).compactMap(\.stringValue),
                        notes: pm["notes"]?.stringValue ?? ""
                    )
                }
            }
            return BehavioralContract(
                id: id,
                title: m["title"]?.stringValue ?? id,
                intent: m["intent"]?.stringValue ?? "",
                oracleVerification: m["oracle_verification"]?.stringValue ?? "accessibility_dom",
                sharedInvariants: (m["shared_invariants"]?.arrayValue ?? []).compactMap(\.stringValue),
                platforms: platformEntries
            )
        }
    }

    public func behavioralContract(id: String) throws -> BehavioralContract? {
        try loadBehavioralContracts().first { $0.id == id }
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
