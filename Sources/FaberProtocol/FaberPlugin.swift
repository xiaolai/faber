import Foundation

/// Match result produced by a plugin's fail-closed magic-byte / structural sniffer.
public struct FaberPluginMatchResult: Equatable, Sendable {
    public var matches: Bool
    public var confidence: Int
    public var mediaType: String
    public var reason: String?

    public init(matches: Bool, confidence: Int = 0, mediaType: String = "", reason: String? = nil) {
        self.matches = matches
        self.confidence = confidence
        self.mediaType = mediaType
        self.reason = reason
    }

    public static let noMatch = FaberPluginMatchResult(matches: false)
}

/// Request passed to a plugin's `inspect` hook.
public struct FaberPluginInspectRequest: Equatable, Sendable {
    public var sourceURL: URL
    public var platform: String?
    public var packetId: String?
    public var revisionId: String?

    public init(
        sourceURL: URL,
        platform: String? = nil,
        packetId: String? = nil,
        revisionId: String? = nil
    ) {
        self.sourceURL = sourceURL
        self.platform = platform
        self.packetId = packetId
        self.revisionId = revisionId
    }
}

/// Execution context for plugin actions (`dryRun` defaults to `true` — zero silent mutation).
public struct FaberPluginActionContext: Equatable, Sendable {
    public var sourceURL: URL?
    public var baseDigest: String?
    public var dryRun: Bool
    public var writeInPlace: Bool

    public init(
        sourceURL: URL? = nil,
        baseDigest: String? = nil,
        dryRun: Bool = true,
        writeInPlace: Bool = false
    ) {
        self.sourceURL = sourceURL
        self.baseDigest = baseDigest
        self.dryRun = dryRun
        self.writeInPlace = writeInPlace
    }
}

/// Headless CLI command descriptor advertised by a plugin.
public struct FaberPluginCommandSpec: Equatable, Identifiable, Sendable {
    public var name: String
    public var summary: String
    public var usage: String

    public var id: String { name }

    public init(name: String, summary: String, usage: String) {
        self.name = name
        self.summary = summary
        self.usage = usage
    }
}

/// Scar promotion request passed to a plugin's Stage B `scar` verification hook.
public struct FaberPluginScarRequest: Equatable, Sendable {
    public var scarId: String
    public var ruleId: String
    public var ruleTier: String
    public var platform: String
    public var badCorpusURL: URL
    public var goodCorpusURL: URL
    public var cleanCorpusURL: URL
    public var officialCitation: String?
    public var citationSha256: String?
    public var apply: Bool

    public init(
        scarId: String,
        ruleId: String,
        ruleTier: String = "project_rule",
        platform: String = "macos",
        badCorpusURL: URL,
        goodCorpusURL: URL,
        cleanCorpusURL: URL,
        officialCitation: String? = nil,
        citationSha256: String? = nil,
        apply: Bool = false
    ) {
        self.scarId = scarId
        self.ruleId = ruleId
        self.ruleTier = ruleTier
        self.platform = platform
        self.badCorpusURL = badCorpusURL
        self.goodCorpusURL = goodCorpusURL
        self.cleanCorpusURL = cleanCorpusURL
        self.officialCitation = officialCitation
        self.citationSha256 = citationSha256
        self.apply = apply
    }
}

/// Universal headless plugin contract implemented identically by first-party Tier-2 plugins
/// (e.g. `FaberPluginIconStudio`) and adapted for out-of-process stdio-jsonrpc blades.
///
/// Isolation invariant: plugins MUST NOT import `FaberDaemonCore`, `SQLiteLedger`, or sibling plugins.
public protocol FaberPlugin: Sendable {
    var id: String { get }
    var manifest: BladeManifestV1 { get }
    var anchorSchemes: [ReviewAnchorScheme] { get }
    var inspectorSchema: BladeInspectorSchema? { get }
    var actions: [BladeActionDescriptor] { get }
    var cliCommands: [FaberPluginCommandSpec] { get }

    func match(path: URL) -> FaberPluginMatchResult
    func inspect(request: FaberPluginInspectRequest) async throws -> ReviewCheckReceiptV2
    func executeAction(
        _ actionID: String,
        params: [String: JSONValue],
        context: FaberPluginActionContext
    ) async throws -> ReviewV2Receipt
    func promoteScar(request: FaberPluginScarRequest) async throws -> ReviewScarRecord?
}

public extension FaberPlugin {
    var id: String { manifest.id }
    var anchorSchemes: [ReviewAnchorScheme] {
        manifest.anchorSchemes.compactMap(ReviewAnchorScheme.init(rawValue:))
    }
    var inspectorSchema: BladeInspectorSchema? { manifest.inspectorSchema }
    var actions: [BladeActionDescriptor] { manifest.actions ?? [] }
    var cliCommands: [FaberPluginCommandSpec] { [] }
}

/// Thread-safe host registry for headless `FaberPlugin` implementations.
public final class FaberPluginRegistry: @unchecked Sendable {
    public static let shared = FaberPluginRegistry()

    private let lock = NSLock()
    private var pluginsByID: [String: any FaberPlugin] = [:]

    public init() {}

    public func register(_ plugin: any FaberPlugin) {
        lock.lock()
        defer { lock.unlock() }
        pluginsByID[plugin.id] = plugin
    }

    public func plugin(id: String) -> (any FaberPlugin)? {
        lock.lock()
        defer { lock.unlock() }
        return pluginsByID[id]
    }

    public func allPlugins() -> [any FaberPlugin] {
        lock.lock()
        defer { lock.unlock() }
        return pluginsByID.values.sorted { lhs, rhs in
            if lhs.manifest.match.priority != rhs.manifest.match.priority {
                return lhs.manifest.match.priority > rhs.manifest.match.priority
            }
            return lhs.id < rhs.id
        }
    }

    public func bestMatch(for url: URL) -> (plugin: any FaberPlugin, result: FaberPluginMatchResult)? {
        var best: (any FaberPlugin, FaberPluginMatchResult)?
        for plugin in allPlugins() {
            let result = plugin.match(path: url)
            guard result.matches else { continue }
            if let current = best {
                if result.confidence > current.1.confidence {
                    best = (plugin, result)
                }
            } else {
                best = (plugin, result)
            }
        }
        return best
    }

    public func resetForTesting() {
        lock.lock()
        defer { lock.unlock() }
        pluginsByID.removeAll()
    }
}
