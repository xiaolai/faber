import Foundation
import FaberRust

private enum RouteText: UInt8 {
    case base, join, pair, append, scheme, native

    func callAsFunction(_ x: String, _ y: String = "") -> String {
        guard !x.utf8.contains(0), !y.utf8.contains(0),
              let value = faber_route_string_v1(rawValue, x, y) else { return "" }
        defer { faber_route_free_v1(value) }
        return String(cString: value)
    }
}

// MARK: - Route Graph & Fixture Contract (contracts/faber.routes.json)

/// Canonical fixture presets supported across Faber live surface runs.
public enum RouteFixturePreset: String, CaseIterable, Codable, Hashable, Sendable {
    case light = "Light"
    case dark = "Dark"
    case empty = "Empty"
    case populated = "Populated"
    case streaming = "Streaming"
    case error = "Error"

    public static func canonicalName(for raw: String) -> String? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allCases.first { $0.rawValue.lowercased() == lower }?.rawValue
    }
}

/// Fixture definition on a route. Accepts either a compact string (e.g. `"Populated"`)
/// or a structured object (`{"name": "Populated", "queryParams": {...}}`) in JSON.
public struct RouteFixture: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let description: String?
    public let queryParams: [String: String]?
    public let seedData: String?
    public let theme: LiveTheme?

    public init(
        name: String,
        description: String? = nil,
        queryParams: [String: String]? = nil,
        seedData: String? = nil,
        theme: LiveTheme? = nil
    ) {
        self.name = name
        self.description = description
        self.queryParams = queryParams
        self.seedData = seedData
        self.theme = theme
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, queryParams, seedData, theme
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let stringVal = try? single.decode(String.self) {
            self.name = stringVal
            self.description = nil
            self.queryParams = nil
            self.seedData = nil
            self.theme = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.description = try container.decodeIfPresent(String.self, forKey: .description)
        self.queryParams = try container.decodeIfPresent([String: String].self, forKey: .queryParams)
        self.seedData = try container.decodeIfPresent(String.self, forKey: .seedData)
        self.theme = try container.decodeIfPresent(LiveTheme.self, forKey: .theme)
    }

    public func encode(to encoder: Encoder) throws {
        if description == nil && queryParams == nil && seedData == nil && theme == nil {
            var single = encoder.singleValueContainer()
            try single.encode(name)
            return
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(queryParams, forKey: .queryParams)
        try container.encodeIfPresent(seedData, forKey: .seedData)
        try container.encodeIfPresent(theme, forKey: .theme)
    }
}

/// Single navigable screen / surface route in an application.
public struct RouteDefinition: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let group: String
    public let deepLink: String
    public let webPath: String?
    public let fixtures: [RouteFixture]
    public let platforms: [LivePlatform]
    public let description: String?

    public init(
        id: String,
        title: String,
        group: String,
        deepLink: String,
        webPath: String? = nil,
        fixtures: [RouteFixture],
        platforms: [LivePlatform],
        description: String? = nil
    ) {
        self.id = id
        self.title = title
        self.group = group
        self.deepLink = deepLink
        self.webPath = webPath
        self.fixtures = fixtures
        self.platforms = platforms
        self.description = description
    }
}

/// Action kinds executable inside a declarative flow step.
public enum RouteFlowActionKind: String, CaseIterable, Codable, Hashable, Sendable {
    case tap
    case type
    case swipe
    case posture
    case wait
}

/// Declarative interaction step inside a route flow.
public struct RouteFlowAction: Codable, Equatable, Hashable, Sendable {
    public let kind: RouteFlowActionKind
    public let target: String?
    public let x: Double?
    public let y: Double?
    public let endX: Double?
    public let endY: Double?
    public let text: String?
    public let posture: DevicePosture?
    public let durationMs: Int?

    public init(
        kind: RouteFlowActionKind,
        target: String? = nil,
        x: Double? = nil,
        y: Double? = nil,
        endX: Double? = nil,
        endY: Double? = nil,
        text: String? = nil,
        posture: DevicePosture? = nil,
        durationMs: Int? = nil
    ) {
        self.kind = kind
        self.target = target
        self.x = x
        self.y = y
        self.endX = endX
        self.endY = endY
        self.text = text
        self.posture = posture
        self.durationMs = durationMs
    }

    fileprivate var validInput: Bool {
        let op: UInt8 = switch kind {
        case .tap: 0
        case .type: 1
        case .swipe: 2
        case .posture: 3
        case .wait: 4
        }
        return faber_flow_input_v1(op, target?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
            x != nil && y != nil, text?.isEmpty == false, endX != nil && endY != nil,
            posture != nil, (durationMs ?? 0) >= 0)
    }

    public func toLiveInputAction() throws -> LiveInputAction {
        switch kind {
        case .tap:
            guard validInput else { throw LiveRuntimeError.invalidInput("Tap requires a target or coordinates.") }
            return .tap(x: x, y: y, target: target)
        case .type:
            guard let text, !text.isEmpty else {
                throw LiveRuntimeError.invalidInput("Flow 'type' action requires non-empty text.")
            }
            return .type(text: text, target: target)
        case .swipe:
            guard let x, let y, let endX, let endY else {
                throw LiveRuntimeError.invalidInput("Flow 'swipe' action requires x, y, endX, and endY coordinates.")
            }
            return .swipe(x1: x, y1: y, x2: endX, y2: endY, durationMs: durationMs)
        case .posture:
            guard let posture else {
                throw LiveRuntimeError.invalidInput("Flow 'posture' action requires a posture value.")
            }
            return .posture(posture)
        case .wait:
            guard validInput else { throw LiveRuntimeError.invalidInput("Wait duration must be nonnegative.") }
            return .wait(durationMs: max(0, durationMs ?? 250))
        }
    }
}

/// Directed edge between two routes with an interaction and post-condition assertions.
public struct RouteFlowStep: Codable, Equatable, Hashable, Sendable {
    public let fromRoute: String
    public let action: RouteFlowAction
    public let toRoute: String
    public let assertions: [String]

    public init(
        fromRoute: String,
        action: RouteFlowAction,
        toRoute: String,
        assertions: [String] = []
    ) {
        self.fromRoute = fromRoute
        self.action = action
        self.toRoute = toRoute
        self.assertions = assertions
    }
}

/// Named multi-step user journey across routes.
public struct RouteFlow: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let steps: [RouteFlowStep]

    public init(id: String, title: String, steps: [RouteFlowStep]) {
        self.id = id
        self.title = title
        self.steps = steps
    }
}

/// Optional per-platform target defaults stored in `contracts/faber.routes.json`.
/// Allows AI agents and Faber Studio to auto-populate Web URL and native bundle/process IDs
/// with zero manual typing.
public struct RouteTargetDefaults: Codable, Equatable, Hashable, Sendable {
    public let webBaseURL: String?
    public let macOSBundleID: String?
    public let iosBundleID: String?
    public let androidPackage: String?
    public let windowsProcess: String?
    public let harmonyBundleID: String?

    public init(
        webBaseURL: String? = nil,
        macOSBundleID: String? = nil,
        iosBundleID: String? = nil,
        androidPackage: String? = nil,
        windowsProcess: String? = nil,
        harmonyBundleID: String? = nil
    ) {
        self.webBaseURL = webBaseURL
        self.macOSBundleID = macOSBundleID
        self.iosBundleID = iosBundleID
        self.androidPackage = androidPackage
        self.windowsProcess = windowsProcess
        self.harmonyBundleID = harmonyBundleID
    }
}

/// Top-level route graph manifest stored at `contracts/faber.routes.json`.
public struct RouteManifest: Codable, Equatable, Hashable, Sendable {
    public static let currentVersion = "1.0"
    public static let defaultRelativePath = "contracts/faber.routes.json"

    public let version: String
    public let app: String
    public let deepLinkScheme: String
    public let webBaseURL: String?
    public let macOSBundleID: String?
    public let targets: RouteTargetDefaults?
    public let routes: [RouteDefinition]
    public let flows: [RouteFlow]

    public init(
        version: String = RouteManifest.currentVersion,
        app: String,
        deepLinkScheme: String,
        webBaseURL: String? = nil,
        macOSBundleID: String? = nil,
        targets: RouteTargetDefaults? = nil,
        routes: [RouteDefinition],
        flows: [RouteFlow] = []
    ) {
        self.version = version
        self.app = app
        self.deepLinkScheme = deepLinkScheme
        self.webBaseURL = webBaseURL
        self.macOSBundleID = macOSBundleID
        self.targets = targets
        self.routes = routes
        self.flows = flows
    }

    public var effectiveDefaultWebBaseURL: String? {
        Self.normalizedWebBaseURL(webBaseURL) ?? Self.normalizedWebBaseURL(targets?.webBaseURL)
    }

    public var effectiveDefaultMacOSBundleID: String? {
        Self.nonEmptyTrimmed(macOSBundleID) ?? Self.nonEmptyTrimmed(targets?.macOSBundleID)
    }

    public func defaultBundleID(for platform: LivePlatform) -> String? {
        switch platform {
        case .macos: return effectiveDefaultMacOSBundleID
        case .ios: return Self.nonEmptyTrimmed(targets?.iosBundleID)
        case .android: return Self.nonEmptyTrimmed(targets?.androidPackage)
        case .windows: return Self.nonEmptyTrimmed(targets?.windowsProcess)
        case .harmony: return Self.nonEmptyTrimmed(targets?.harmonyBundleID)
        case .web, .linux: return nil
        }
    }

    public static func normalizedWebBaseURL(_ raw: String?) -> String? {
        guard let trimmed = nonEmptyTrimmed(raw) else { return nil }
        return nonEmptyTrimmed(RouteText.base(trimmed))
    }

    private static func nonEmptyTrimmed(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func manifestURL(inRepo repoURL: URL) -> URL {
        repoURL.appendingPathComponent(defaultRelativePath, isDirectory: false)
    }

    public static func load(fromRepo repoURL: URL) throws -> RouteManifest {
        try load(from: manifestURL(inRepo: repoURL))
    }

    public static func load(from fileURL: URL) throws -> RouteManifest {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw LiveRuntimeError.ioFailed("Could not read route manifest at '\(fileURL.path)': \(error.localizedDescription)")
        }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(RouteManifest.self, from: data)
        } catch {
            throw LiveRuntimeError.invalidInput("Invalid JSON in route manifest '\(fileURL.path)': \(error.localizedDescription)")
        }
    }

    public func save(to fileURL: URL) throws {
        let fm = FileManager.default
        let parent = fileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(self)
            var withNewline = data
            withNewline.append(0x0A)
            try withNewline.write(to: fileURL, options: .atomic)
        } catch {
            throw LiveRuntimeError.ioFailed("Could not write route manifest to '\(fileURL.path)': \(error.localizedDescription)")
        }
    }

    public func route(id: String) -> RouteDefinition? {
        routes.first { $0.id == id }
    }

    public func flow(id: String) -> RouteFlow? {
        flows.first { $0.id == id }
    }

    /// Resolves any route's deep link or relative path against an HTTP(S) `webBaseURL` cleanly,
    /// preserving any base query parameters without mangling custom-scheme URLs.
    public static func resolveURL(deepLink: String, againstWebBaseURL baseURL: String) -> String {
        RouteText.join(baseURL, deepLink)
    }

    /// Resolves a route's deepLink template with optional fixture, theme, and HTTP(S) Web base URL.
    public func resolveDeepLink(
        for route: RouteDefinition,
        fixture: String? = nil,
        theme: LiveTheme? = nil,
        baseURL: String? = nil
    ) -> String {
        let normalizedBase = Self.normalizedWebBaseURL(baseURL)
        var resolved = route.deepLink
        if let normalizedBase {
            if let webPath = Self.nonEmptyTrimmed(route.webPath) {
                resolved = Self.resolveURL(deepLink: webPath, againstWebBaseURL: normalizedBase)
            } else {
                resolved = Self.resolveURL(deepLink: resolved, againstWebBaseURL: normalizedBase)
            }
        } else {
            resolved = RouteText.native(deepLinkScheme, resolved)
        }

        var queryItems: [(String, String)] = []
        if let fixture, !fixture.isEmpty {
            queryItems.append(("fixture", fixture))
            if let matchedFixture = route.fixtures.first(where: { $0.name.caseInsensitiveCompare(fixture) == .orderedSame }),
               let extraParams = matchedFixture.queryParams {
                for key in extraParams.keys.sorted() {
                    if let val = extraParams[key] {
                        queryItems.append((key, val))
                    }
                }
            }
        }
        if let theme {
            queryItems.append(("theme", theme.rawValue))
        }

        guard !queryItems.isEmpty else { return resolved }
        return Self.mergingQueryItems(queryItems, into: resolved)
    }

    /// Replaces existing query items matching any key in `items` (case-insensitive for
    /// `fixture` and `theme`) and preserves order for unrelated query parameters and `#fragment`.
    private static func mergingQueryItems(_ items: [(String, String)], into urlString: String) -> String {
        let fragmentSplit = urlString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let beforeFragment = String(fragmentSplit[0])
        let fragment = fragmentSplit.count > 1 ? "#" + String(fragmentSplit[1]) : ""

        let querySplit = beforeFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let base = String(querySplit[0])
        let existingPairs = querySplit.count > 1
            ? String(querySplit[1]).split(separator: "&", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
            : []

        func canonicalKey(_ key: String) -> String {
            let lower = key.lowercased()
            return (lower == "fixture" || lower == "theme") ? lower : key
        }

        // Deduplicate incoming items so later entries win if the same key appears twice.
        var orderedIncoming: [(key: String, encoded: String)] = []
        var incomingIndex: [String: Int] = [:]
        for (rawKey, rawValue) in items {
            let ckey = canonicalKey(rawKey)
            let pair = RouteText.pair(rawKey, rawValue)
            if let idx = incomingIndex[ckey] {
                orderedIncoming[idx] = (ckey, pair)
            } else {
                incomingIndex[ckey] = orderedIncoming.count
                orderedIncoming.append((ckey, pair))
            }
        }

        var merged: [String] = []
        var consumed = Set<String>()
        for rawPair in existingPairs {
            let rawName = rawPair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let decodedName = rawName.removingPercentEncoding ?? rawName
            let ckey = canonicalKey(decodedName)
            if let idx = incomingIndex[ckey] {
                if consumed.insert(ckey).inserted {
                    merged.append(orderedIncoming[idx].encoded)
                }
            } else {
                merged.append(rawPair)
            }
        }
        for item in orderedIncoming where !consumed.contains(item.key) {
            merged.append(item.encoded)
        }
        guard !merged.isEmpty else { return base + fragment }
        return base + "?" + merged.joined(separator: "&") + fragment
    }

    /// Scaffolds a clean starter manifest suitable for `faber routes init`.
    public static func starter(app: String, deepLinkScheme: String? = nil) -> RouteManifest {
        let sanitizedScheme = RouteText.scheme(app, deepLinkScheme ?? "")

        let defaultPlatforms: [LivePlatform] = [.web, .ios, .android]
        let standardFixtures: [RouteFixture] = [
            RouteFixture(name: RouteFixturePreset.light.rawValue),
            RouteFixture(name: RouteFixturePreset.dark.rawValue),
            RouteFixture(name: RouteFixturePreset.empty.rawValue),
            RouteFixture(name: RouteFixturePreset.populated.rawValue),
        ]

        let routes: [RouteDefinition] = [
            RouteDefinition(
                id: "home",
                title: "Home",
                group: "Primary",
                deepLink: "\(sanitizedScheme)://home",
                fixtures: standardFixtures + [
                    RouteFixture(name: RouteFixturePreset.streaming.rawValue),
                    RouteFixture(name: RouteFixturePreset.error.rawValue),
                ],
                platforms: defaultPlatforms,
                description: "Primary landing surface."
            ),
            RouteDefinition(
                id: "detail",
                title: "Detail",
                group: "Primary",
                deepLink: "\(sanitizedScheme)://detail/{id}",
                fixtures: standardFixtures,
                platforms: defaultPlatforms,
                description: "Focused item detail view."
            ),
            RouteDefinition(
                id: "settings",
                title: "Settings",
                group: "System",
                deepLink: "\(sanitizedScheme)://settings",
                fixtures: [
                    RouteFixture(name: RouteFixturePreset.light.rawValue),
                    RouteFixture(name: RouteFixturePreset.dark.rawValue),
                    RouteFixture(name: RouteFixturePreset.populated.rawValue),
                ],
                platforms: defaultPlatforms,
                description: "Application preferences and diagnostics."
            ),
        ]

        let flows: [RouteFlow] = [
            RouteFlow(
                id: "home-to-settings",
                title: "Open Settings from Home",
                steps: [
                    RouteFlowStep(
                        fromRoute: "home",
                        action: RouteFlowAction(kind: .tap, target: "settings-button"),
                        toRoute: "settings",
                        assertions: ["route == settings"]
                    ),
                ]
            ),
            RouteFlow(
                id: "foldable-posture-check",
                title: "Verify Foldable Posture Transition",
                steps: [
                    RouteFlowStep(
                        fromRoute: "home",
                        action: RouteFlowAction(kind: .posture, posture: .unfolded),
                        toRoute: "home",
                        assertions: ["layout == two-pane"]
                    ),
                ]
            ),
        ]

        return RouteManifest(
            version: currentVersion,
            app: app,
            deepLinkScheme: sanitizedScheme,
            routes: routes,
            flows: flows
        )
    }

    /// Rich 12-route / 4-flow Gravitas & Mochie starter manifest matching `examples/gravitas.routes.json`.
    /// Used by Faber Studio Live Wall as the instant Quick-Start fallback when no repo is opened yet.
    public static func gravitasStarter() -> RouteManifest {
        let allPlatforms = LivePlatform.allCases
        let lightDark: [RouteFixture] = [
            RouteFixture(name: RouteFixturePreset.light.rawValue),
            RouteFixture(name: RouteFixturePreset.dark.rawValue),
        ]
        let routes: [RouteDefinition] = [
            RouteDefinition(
                id: "onboarding-welcome",
                title: "Onboarding Welcome",
                group: "Onboarding",
                deepLink: "gravitas://onboarding/welcome",
                fixtures: lightDark + [RouteFixture(name: RouteFixturePreset.empty.rawValue)],
                platforms: allPlatforms,
                description: "First-run Gravitas / Mochie welcome screen with brand mark and workspace intro."
            ),
            RouteDefinition(
                id: "onboarding-permissions",
                title: "Onboarding Permissions",
                group: "Onboarding",
                deepLink: "gravitas://onboarding/permissions",
                fixtures: lightDark + [
                    RouteFixture(name: RouteFixturePreset.populated.rawValue),
                    RouteFixture(name: RouteFixturePreset.error.rawValue),
                ],
                platforms: allPlatforms,
                description: "Microphone, Accessibility, and Local Network permission checklist during onboarding."
            ),
            RouteDefinition(
                id: "chat-empty",
                title: "Chat Empty",
                group: "Chat",
                deepLink: "gravitas://chat/empty",
                fixtures: lightDark + [RouteFixture(name: RouteFixturePreset.empty.rawValue)],
                platforms: allPlatforms,
                description: "Clean new conversation canvas with starter prompts and docked bottom composer."
            ),
            RouteDefinition(
                id: "chat-populated",
                title: "Chat Populated",
                group: "Chat",
                deepLink: "gravitas://chat/thread",
                fixtures: lightDark + [
                    RouteFixture(name: RouteFixturePreset.populated.rawValue),
                    RouteFixture(name: RouteFixturePreset.error.rawValue),
                ],
                platforms: allPlatforms,
                description: "Populated multi-turn conversation thread with code blocks, tool cards, and timestamps."
            ),
            RouteDefinition(
                id: "chat-streaming",
                title: "Chat Streaming",
                group: "Chat",
                deepLink: "gravitas://chat/streaming",
                fixtures: lightDark + [RouteFixture(name: RouteFixturePreset.streaming.rawValue)],
                platforms: allPlatforms,
                description: "Live token-streaming assistant reply with active stop trigger and reasoning progress."
            ),
            RouteDefinition(
                id: "composer-engine-sheet",
                title: "Engine -> Model -> Effort Sheet",
                group: "Composer",
                deepLink: "gravitas://composer/engine-model-effort",
                fixtures: lightDark + [RouteFixture(name: RouteFixturePreset.populated.rawValue)],
                platforms: allPlatforms,
                description: "Unified Engine -> Model -> Effort selector sheet presented from the composer bar."
            ),
            RouteDefinition(
                id: "message-action-bar",
                title: "Message Bottom Action Bar",
                group: "Chat",
                deepLink: "gravitas://chat/message/actions",
                fixtures: lightDark + [RouteFixture(name: RouteFixturePreset.populated.rawValue)],
                platforms: allPlatforms,
                description: "Message bottom action bar with Copy, Branch, Regenerate, Speak, and Delete controls."
            ),
            RouteDefinition(
                id: "message-delete-confirm",
                title: "Message Confirmed Delete",
                group: "Chat",
                deepLink: "gravitas://chat/message/delete-confirm",
                fixtures: lightDark + [RouteFixture(name: RouteFixturePreset.populated.rawValue)],
                platforms: allPlatforms,
                description: "Destructive confirmation dialog before removing a message pair from the thread."
            ),
            RouteDefinition(
                id: "info-card-orbit",
                title: "Info Card Orbit",
                group: "HUD",
                deepLink: "gravitas://hud/info-card-orbit",
                fixtures: lightDark + [
                    RouteFixture(name: RouteFixturePreset.populated.rawValue),
                    RouteFixture(name: RouteFixturePreset.streaming.rawValue),
                ],
                platforms: allPlatforms,
                description: "Floating Info Card Orbit HUD displaying active subagent telemetry and status cards."
            ),
            RouteDefinition(
                id: "info-card-edge-glide",
                title: "Info Card Edge Glide",
                group: "HUD",
                deepLink: "gravitas://hud/info-card-edge-glide",
                fixtures: lightDark + [RouteFixture(name: RouteFixturePreset.populated.rawValue)],
                platforms: allPlatforms,
                description: "Collapsed Edge Glide tab docked cleanly to the trailing viewport edge."
            ),
            RouteDefinition(
                id: "settings-hub",
                title: "Settings (6 Categories)",
                group: "Settings",
                deepLink: "gravitas://settings",
                fixtures: lightDark + [RouteFixture(name: RouteFixturePreset.populated.rawValue)],
                platforms: allPlatforms,
                description: "Grouped 6-category Settings hub: General, Engines, Voice, Appearance, Privacy, and Advanced."
            ),
            RouteDefinition(
                id: "sidecars-workspace",
                title: "Sidecars Workspace",
                group: "Sidecars",
                deepLink: "gravitas://sidecars/workspace",
                fixtures: lightDark + [
                    RouteFixture(name: RouteFixturePreset.populated.rawValue),
                    RouteFixture(name: RouteFixturePreset.error.rawValue),
                ],
                platforms: allPlatforms,
                description: "Unified Sidecars pane hosting Legion Board, Alan Fleet, and embedded localhost tools."
            ),
        ]

        let flows: [RouteFlow] = [
            RouteFlow(
                id: "onboarding-to-permissions",
                title: "Onboarding to Permissions & Ready Chat",
                steps: [
                    RouteFlowStep(
                        fromRoute: "onboarding-welcome",
                        action: RouteFlowAction(kind: .tap, target: "onboarding-continue-button"),
                        toRoute: "onboarding-permissions",
                        assertions: [
                            "route == onboarding-permissions",
                            "permissions.microphone.visible == true",
                        ]
                    ),
                    RouteFlowStep(
                        fromRoute: "onboarding-permissions",
                        action: RouteFlowAction(kind: .tap, target: "permissions-grant-and-finish"),
                        toRoute: "chat-empty",
                        assertions: [
                            "route == chat-empty",
                            "composer.focused == true",
                        ]
                    ),
                ]
            ),
            RouteFlow(
                id: "composer-engine-model-effort",
                title: "Unified Engine -> Model -> Effort Sheet",
                steps: [
                    RouteFlowStep(
                        fromRoute: "chat-populated",
                        action: RouteFlowAction(kind: .tap, target: "composer-engine-pill"),
                        toRoute: "composer-engine-sheet",
                        assertions: [
                            "sheet.engineSelector.presented == true",
                            "tiers == [engine, model, effort]",
                        ]
                    ),
                    RouteFlowStep(
                        fromRoute: "composer-engine-sheet",
                        action: RouteFlowAction(kind: .tap, target: "effort-tier-high"),
                        toRoute: "chat-streaming",
                        assertions: [
                            "route == chat-streaming",
                            "composer.effort == high",
                        ]
                    ),
                ]
            ),
            RouteFlow(
                id: "message-bottom-action-delete",
                title: "Message Bottom Action Bar + Confirmed Delete",
                steps: [
                    RouteFlowStep(
                        fromRoute: "chat-populated",
                        action: RouteFlowAction(kind: .tap, target: "message-bubble-latest"),
                        toRoute: "message-action-bar",
                        assertions: [
                            "actionBar.visible == true",
                            "actionBar.actions contains delete",
                        ]
                    ),
                    RouteFlowStep(
                        fromRoute: "message-action-bar",
                        action: RouteFlowAction(kind: .tap, target: "message-action-delete"),
                        toRoute: "message-delete-confirm",
                        assertions: [
                            "dialog.confirmDelete.visible == true",
                        ]
                    ),
                    RouteFlowStep(
                        fromRoute: "message-delete-confirm",
                        action: RouteFlowAction(kind: .tap, target: "confirm-delete-destructive"),
                        toRoute: "chat-populated",
                        assertions: [
                            "route == chat-populated",
                            "message.deleted == true",
                        ]
                    ),
                ]
            ),
            RouteFlow(
                id: "info-card-orbit-to-sidecar",
                title: "Info Card Orbit -> Edge Glide -> Sidecars",
                steps: [
                    RouteFlowStep(
                        fromRoute: "info-card-orbit",
                        action: RouteFlowAction(kind: .swipe, x: 180, y: 220, endX: 360, endY: 220, durationMs: 320),
                        toRoute: "info-card-edge-glide",
                        assertions: [
                            "hud.mode == edge-glide",
                            "edgeTab.docked == trailing",
                        ]
                    ),
                    RouteFlowStep(
                        fromRoute: "info-card-edge-glide",
                        action: RouteFlowAction(kind: .tap, target: "edge-glide-open-sidecars"),
                        toRoute: "sidecars-workspace",
                        assertions: [
                            "route == sidecars-workspace",
                            "sidecars.activeCount >= 1",
                        ]
                    ),
                ]
            ),
        ]

        return RouteManifest(
            version: currentVersion,
            app: "Gravitas",
            deepLinkScheme: "gravitas",
            routes: routes,
            flows: flows
        )
    }

    #if DEBUG
    /// Built-in 12-route / 4-flow test fixture manifest (excluded from release builds).
    public static func sampleStarter() -> RouteManifest {
        let base = gravitasStarter()
        let rewrittenRoutes = base.routes.map { route in
            RouteDefinition(
                id: route.id,
                title: route.title,
                group: route.group,
                deepLink: route.deepLink.replacingOccurrences(of: "gravitas://", with: "sampleapp://"),
                fixtures: route.fixtures,
                platforms: route.platforms,
                description: route.description?
                    .replacingOccurrences(of: "Gravitas / Mochie ", with: "Sample App ")
                    .replacingOccurrences(of: "Gravitas", with: "Sample App")
            )
        }
        return RouteManifest(
            version: base.version,
            app: "Sample App",
            deepLinkScheme: "sampleapp",
            routes: rewrittenRoutes,
            flows: base.flows
        )
    }
    #endif
}

// MARK: - Strict Route Validator

public enum RouteValidationSeverity: String, Codable, Equatable, Hashable, Sendable {
    case error
    case warning
}

public struct RouteValidationDiagnostic: Codable, Equatable, Hashable, Sendable {
    public let code: String
    public let severity: RouteValidationSeverity
    public let path: String
    public let message: String

    public init(code: String, severity: RouteValidationSeverity, path: String, message: String) {
        self.code = code
        self.severity = severity
        self.path = path
        self.message = message
    }
}

public struct RouteValidationResult: Codable, Equatable, Hashable, Sendable {
    public let valid: Bool
    public let manifestPath: String?
    public let app: String
    public let routeCount: Int
    public let flowCount: Int
    public let errorCount: Int
    public let warningCount: Int
    public let diagnostics: [RouteValidationDiagnostic]

    public init(
        valid: Bool,
        manifestPath: String?,
        app: String,
        routeCount: Int,
        flowCount: Int,
        diagnostics: [RouteValidationDiagnostic]
    ) {
        self.valid = valid
        self.manifestPath = manifestPath
        self.app = app
        self.routeCount = routeCount
        self.flowCount = flowCount
        self.errorCount = diagnostics.filter { $0.severity == .error }.count
        self.warningCount = diagnostics.filter { $0.severity == .warning }.count
        self.diagnostics = diagnostics
    }
}

public enum RouteValidator {
    private static func valid(_ field: UInt8, _ text: String) -> Bool {
        !text.utf8.contains(0) && faber_route_valid_v1(field, text)
    }

    public static func validate(_ manifest: RouteManifest, manifestPath: String? = nil) -> RouteValidationResult {
        var diagnostics: [RouteValidationDiagnostic] = []

        if manifest.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            diagnostics.append(.init(
                code: "MANIFEST_VERSION_EMPTY",
                severity: .error,
                path: "version",
                message: "Manifest 'version' must not be empty."
            ))
        }

        if manifest.app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            diagnostics.append(.init(
                code: "MANIFEST_APP_EMPTY",
                severity: .error,
                path: "app",
                message: "Manifest 'app' name must not be empty."
            ))
        }

        if !valid(0, manifest.deepLinkScheme) {
            diagnostics.append(.init(
                code: "INVALID_SCHEME",
                severity: .error,
                path: "deepLinkScheme",
                message: "Invalid deepLinkScheme '\(manifest.deepLinkScheme)': must start with an ASCII letter and contain only [A-Za-z0-9+.-]."
            ))
        }

        if manifest.routes.isEmpty {
            diagnostics.append(.init(
                code: "ROUTES_EMPTY",
                severity: .error,
                path: "routes",
                message: "Manifest must define at least one route."
            ))
        }

        var routeIDs: Set<String> = []
        for (index, route) in manifest.routes.enumerated() {
            let prefix = "routes[\(index)]"

            if route.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                diagnostics.append(.init(
                    code: "ROUTE_ID_EMPTY",
                    severity: .error,
                    path: "\(prefix).id",
                    message: "Route id must not be empty."
                ))
            } else {
                if !valid(1, route.id) {
                    diagnostics.append(.init(
                        code: "ROUTE_ID_INVALID",
                        severity: .error,
                        path: "\(prefix).id",
                        message: "Route id '\(route.id)' contains unsupported characters."
                    ))
                }
                if !routeIDs.insert(route.id).inserted {
                    diagnostics.append(.init(
                        code: "DUPLICATE_ROUTE_ID",
                        severity: .error,
                        path: "\(prefix).id",
                        message: "Duplicate route id '\(route.id)'."
                    ))
                }
            }

            if route.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                diagnostics.append(.init(
                    code: "ROUTE_TITLE_EMPTY",
                    severity: .error,
                    path: "\(prefix).title",
                    message: "Route '\(route.id)' must have a non-empty title."
                ))
            }

            if route.group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                diagnostics.append(.init(
                    code: "ROUTE_GROUP_EMPTY",
                    severity: .error,
                    path: "\(prefix).group",
                    message: "Route '\(route.id)' must have a non-empty group."
                ))
            }

            validateDeepLink(
                route.deepLink,
                expectedScheme: manifest.deepLinkScheme,
                platforms: route.platforms,
                path: "\(prefix).deepLink",
                routeId: route.id,
                diagnostics: &diagnostics
            )

            if route.fixtures.isEmpty {
                diagnostics.append(.init(
                    code: "MISSING_FIXTURES",
                    severity: .error,
                    path: "\(prefix).fixtures",
                    message: "Route '\(route.id)' must declare at least one fixture (e.g. Light, Dark, Empty, Populated, Streaming, Error)."
                ))
            } else {
                var fixtureNames: Set<String> = []
                for (fIdx, fixture) in route.fixtures.enumerated() {
                    let trimmed = fixture.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        diagnostics.append(.init(
                            code: "FIXTURE_NAME_EMPTY",
                            severity: .error,
                            path: "\(prefix).fixtures[\(fIdx)]",
                            message: "Fixture name on route '\(route.id)' must not be empty."
                        ))
                    } else {
                        let key = trimmed.lowercased()
                        if !fixtureNames.insert(key).inserted {
                            diagnostics.append(.init(
                                code: "DUPLICATE_FIXTURE",
                                severity: .error,
                                path: "\(prefix).fixtures[\(fIdx)]",
                                message: "Duplicate fixture '\(fixture.name)' on route '\(route.id)'."
                            ))
                        }
                    }
                }
            }

            if route.platforms.isEmpty {
                diagnostics.append(.init(
                    code: "ROUTE_PLATFORMS_EMPTY",
                    severity: .error,
                    path: "\(prefix).platforms",
                    message: "Route '\(route.id)' must declare at least one target platform."
                ))
            } else {
                var seenPlatforms: Set<LivePlatform> = []
                for platform in route.platforms where !seenPlatforms.insert(platform).inserted {
                    diagnostics.append(.init(
                        code: "DUPLICATE_ROUTE_PLATFORM",
                        severity: .warning,
                        path: "\(prefix).platforms",
                        message: "Duplicate platform '\(platform.rawValue)' declared on route '\(route.id)'."
                    ))
                }
            }
        }

        var flowIDs: Set<String> = []
        for (fIndex, flow) in manifest.flows.enumerated() {
            let prefix = "flows[\(fIndex)]"
            if flow.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                diagnostics.append(.init(
                    code: "FLOW_ID_EMPTY",
                    severity: .error,
                    path: "\(prefix).id",
                    message: "Flow id must not be empty."
                ))
            } else if !flowIDs.insert(flow.id).inserted {
                diagnostics.append(.init(
                    code: "DUPLICATE_FLOW_ID",
                    severity: .error,
                    path: "\(prefix).id",
                    message: "Duplicate flow id '\(flow.id)'."
                ))
            }

            if flow.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                diagnostics.append(.init(
                    code: "FLOW_TITLE_EMPTY",
                    severity: .error,
                    path: "\(prefix).title",
                    message: "Flow '\(flow.id)' must have a non-empty title."
                ))
            }

            if flow.steps.isEmpty {
                diagnostics.append(.init(
                    code: "FLOW_STEPS_EMPTY",
                    severity: .error,
                    path: "\(prefix).steps",
                    message: "Flow '\(flow.id)' must contain at least one step."
                ))
            }

            var previousToRoute: String?
            for (sIndex, step) in flow.steps.enumerated() {
                let sPrefix = "\(prefix).steps[\(sIndex)]"
                let faults = faber_graph_edge_v1(routeIDs.contains(step.fromRoute), routeIDs.contains(step.toRoute),
                                                previousToRoute == nil || previousToRoute == step.fromRoute)
                if faults & 1 != 0 {
                    diagnostics.append(.init(
                        code: "BROKEN_FLOW_EDGE",
                        severity: .error,
                        path: "\(sPrefix).fromRoute",
                        message: "Flow '\(flow.id)' step \(sIndex) references unknown fromRoute '\(step.fromRoute)'."
                    ))
                }
                if faults & 2 != 0 {
                    diagnostics.append(.init(
                        code: "BROKEN_FLOW_EDGE",
                        severity: .error,
                        path: "\(sPrefix).toRoute",
                        message: "Flow '\(flow.id)' step \(sIndex) references unknown toRoute '\(step.toRoute)'."
                    ))
                }
                if faults & 4 != 0, let prev = previousToRoute {
                    diagnostics.append(.init(
                        code: "DISCONTINUOUS_FLOW_EDGE",
                        severity: .error,
                        path: "\(sPrefix).fromRoute",
                        message: "Flow '\(flow.id)' step \(sIndex) starts at '\(step.fromRoute)' but previous step ended at '\(prev)'."
                    ))
                }
                previousToRoute = step.toRoute

                validateAction(step.action, path: "\(sPrefix).action", flowId: flow.id, stepIndex: sIndex, diagnostics: &diagnostics)
            }
        }

        let hasErrors = diagnostics.contains { $0.severity == .error }
        return RouteValidationResult(
            valid: !hasErrors,
            manifestPath: manifestPath,
            app: manifest.app,
            routeCount: manifest.routes.count,
            flowCount: manifest.flows.count,
            diagnostics: diagnostics
        )
    }

    private static func validateDeepLink(
        _ deepLink: String,
        expectedScheme: String,
        platforms: [LivePlatform],
        path: String,
        routeId: String,
        diagnostics: inout [RouteValidationDiagnostic]
    ) {
        let trimmed = deepLink.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            diagnostics.append(.init(
                code: "INVALID_DEEPLINK",
                severity: .error,
                path: path,
                message: "Route '\(routeId)' has an empty deepLink template."
            ))
            return
        }

        if !valid(3, deepLink) {
            diagnostics.append(.init(
                code: "INVALID_DEEPLINK",
                severity: .error,
                path: path,
                message: "Route '\(routeId)' deepLink '\(deepLink)' must not contain whitespace or control characters."
            ))
            return
        }

        if !valid(2, deepLink) {
            diagnostics.append(.init(
                code: "INVALID_DEEPLINK_TEMPLATE",
                severity: .error,
                path: path,
                message: "Route '\(routeId)' deepLink '\(deepLink)' has malformed '{param}' template braces."
            ))
            return
        }

        if deepLink.hasPrefix("/") {
            return
        }

        guard let schemeRange = deepLink.range(of: "://") else {
            diagnostics.append(.init(
                code: "INVALID_DEEPLINK",
                severity: .error,
                path: path,
                message: "Route '\(routeId)' deepLink '\(deepLink)' must start with '/' or '<scheme>://'."
            ))
            return
        }

        let scheme = String(deepLink[..<schemeRange.lowerBound]).lowercased()
        let hostAndPath = String(deepLink[schemeRange.upperBound...])
        if hostAndPath.isEmpty {
            diagnostics.append(.init(
                code: "INVALID_DEEPLINK",
                severity: .error,
                path: path,
                message: "Route '\(routeId)' deepLink '\(deepLink)' is missing host/path after '://'."
            ))
        }

        let expected = expectedScheme.lowercased()
        let isHTTP = (scheme == "http" || scheme == "https")
        if !faber_link_admit_v1(false, scheme == expected, isHTTP, platforms == [.web]) {
            diagnostics.append(.init(
                code: "DEEPLINK_SCHEME_MISMATCH",
                severity: .error,
                path: path,
                message: "Route '\(routeId)' deepLink scheme '\(scheme)' does not match manifest deepLinkScheme '\(expectedScheme)'."
            ))
        }
    }

    private static func validateAction(
        _ action: RouteFlowAction,
        path: String,
        flowId: String,
        stepIndex: Int,
        diagnostics: inout [RouteValidationDiagnostic]
    ) {
        guard !action.validInput else { return }
        let message = switch action.kind {
        case .tap: "Flow '\(flowId)' step \(stepIndex) 'tap' action requires either 'target' or both 'x' and 'y'."
        case .type: "Flow '\(flowId)' step \(stepIndex) 'type' action requires non-empty 'text'."
        case .swipe: "Flow '\(flowId)' step \(stepIndex) 'swipe' action requires x, y, endX, and endY."
        case .posture: "Flow '\(flowId)' step \(stepIndex) 'posture' action requires a 'posture' value."
        case .wait: "Flow '\(flowId)' step \(stepIndex) 'wait' action durationMs must be >= 0."
        }
        diagnostics.append(.init(code: "INVALID_FLOW_ACTION", severity: .error, path: path, message: message))
    }
}
