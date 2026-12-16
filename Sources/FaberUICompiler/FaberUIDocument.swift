import FaberSpecRegistry
import FaberTokens
import Foundation

// MARK: - Closed 4-Archetype Enum

/// Closed 4-archetype enum permitted by Faber v2 `faber.ui.json` Schema v1.
public enum UIArchetype: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case studioThreePane = "studio.three-pane"
    case listDetail = "list-detail"
    case settingsGrouped = "settings.grouped"
    case utilityMenuBar = "utility.menu-bar"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .studioThreePane: "Studio Three-Pane"
        case .listDetail: "List-Detail"
        case .settingsGrouped: "Settings Grouped"
        case .utilityMenuBar: "Utility Menu Bar"
        }
    }

    /// Returns whether the archetype is supported on the given target platform.
    public func isSupported(on platform: PlatformID) -> Bool {
        switch self {
        case .utilityMenuBar:
            return platform.supportsMenuBarArchetype
        case .studioThreePane, .listDetail, .settingsGrouped:
            return true
        }
    }
}

// MARK: - Calm 7-State Contract

/// Canonical Calm 7-State UI lifecycle contract.
public enum CalmUIState: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case resting
    case loading
    case empty
    case populated
    case active
    case error
    case offline

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .resting: "Resting"
        case .loading: "Loading"
        case .empty: "Empty"
        case .populated: "Populated"
        case .active: "Active"
        case .error: "Error"
        case .offline: "Offline"
        }
    }
}

// MARK: - Logical Symbol Table

/// Cross-platform logical symbol mapping with required accessibility label.
public struct LogicalSymbol: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let sfSymbol: String
    public let webIcon: String
    public let materialIcon: String
    public let fluentGlyph: String
    public let gtkIcon: String
    public let ohosSymbol: String
    public let accessibilityLabel: String

    public init(
        id: String,
        sfSymbol: String,
        webIcon: String,
        materialIcon: String,
        fluentGlyph: String,
        gtkIcon: String,
        ohosSymbol: String,
        accessibilityLabel: String
    ) {
        self.id = id
        self.sfSymbol = sfSymbol
        self.webIcon = webIcon
        self.materialIcon = materialIcon
        self.fluentGlyph = fluentGlyph
        self.gtkIcon = gtkIcon
        self.ohosSymbol = ohosSymbol
        self.accessibilityLabel = accessibilityLabel
    }

    static let allowedKeys: Set<String> = [
        "id", "sfSymbol", "webIcon", "materialIcon",
        "fluentGlyph", "gtkIcon", "ohosSymbol", "accessibilityLabel",
    ]
}

/// Deterministic lookup table mapping logical symbol IDs to native platform glyphs.
public struct LogicalSymbolTable: Codable, Hashable, Sendable {
    public let entries: [LogicalSymbol]

    public init(entries: [LogicalSymbol]) {
        self.entries = entries.sorted { $0.id < $1.id }
    }

    public func symbol(for id: String) -> LogicalSymbol? {
        entries.first { $0.id == id }
    }

    public static let starter: LogicalSymbolTable = LogicalSymbolTable(entries: [
        LogicalSymbol(
            id: "action.compose",
            sfSymbol: "square.and.pencil",
            webIcon: "edit",
            materialIcon: "edit_note",
            fluentGlyph: "Edit",
            gtkIcon: "document-edit-symbolic",
            ohosSymbol: "sys.symbol.square_and_pencil",
            accessibilityLabel: "Compose item"
        ),
        LogicalSymbol(
            id: "action.export",
            sfSymbol: "square.and.arrow.up",
            webIcon: "upload",
            materialIcon: "ios_share",
            fluentGlyph: "Share",
            gtkIcon: "document-send-symbolic",
            ohosSymbol: "sys.symbol.share",
            accessibilityLabel: "Export artifact"
        ),
        LogicalSymbol(
            id: "action.inspector",
            sfSymbol: "sidebar.right",
            webIcon: "panel-right",
            materialIcon: "dock_to_left",
            fluentGlyph: "OpenPane",
            gtkIcon: "view-sidebar-end-symbolic",
            ohosSymbol: "sys.symbol.open_sidebar",
            accessibilityLabel: "Toggle inspector"
        ),
        LogicalSymbol(
            id: "nav.library",
            sfSymbol: "books.vertical",
            webIcon: "library",
            materialIcon: "collections_bookmark",
            fluentGlyph: "Library",
            gtkIcon: "folder-documents-symbolic",
            ohosSymbol: "sys.symbol.folder",
            accessibilityLabel: "Library"
        ),
        LogicalSymbol(
            id: "nav.settings",
            sfSymbol: "gearshape",
            webIcon: "settings",
            materialIcon: "settings",
            fluentGlyph: "Settings",
            gtkIcon: "emblem-system-symbolic",
            ohosSymbol: "sys.symbol.gearshape",
            accessibilityLabel: "Settings"
        ),
        LogicalSymbol(
            id: "status.ready",
            sfSymbol: "checkmark.circle",
            webIcon: "check-circle",
            materialIcon: "check_circle",
            fluentGlyph: "Completed",
            gtkIcon: "emblem-ok-symbolic",
            ohosSymbol: "sys.symbol.checkmark_circle",
            accessibilityLabel: "Ready"
        ),
    ])
}

// MARK: - Sparse Fixture Contract (8-10 Cells)

/// Appearance mode for a sparse fixture cell.
public enum FixtureAppearance: String, CaseIterable, Codable, Hashable, Sendable {
    case light
    case dark
}

/// Viewport / form-factor class for a sparse fixture cell.
public enum FixtureViewportClass: String, CaseIterable, Codable, Hashable, Sendable {
    case desktopDefault = "desktop.default"
    case desktopWide = "desktop.wide"
    case compact = "compact"
    case coverScreen = "foldable.cover"
    case unfolded = "foldable.unfolded"
    case tabletop = "foldable.tabletop"
}

/// A single cell in the 8–10 cell sparse visual verification fixture matrix.
public struct SparseFixtureCell: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let state: CalmUIState
    public let appearance: FixtureAppearance
    public let viewport: FixtureViewportClass
    public let locale: String
    public let interactiveTarget: String?

    public init(
        id: String,
        label: String,
        state: CalmUIState,
        appearance: FixtureAppearance,
        viewport: FixtureViewportClass,
        locale: String = "en-US",
        interactiveTarget: String? = nil
    ) {
        self.id = id
        self.label = label
        self.state = state
        self.appearance = appearance
        self.viewport = viewport
        self.locale = locale
        self.interactiveTarget = interactiveTarget
    }

    static let allowedKeys: Set<String> = [
        "id", "label", "state", "appearance", "viewport", "locale", "interactiveTarget",
    ]
}

// MARK: - Foldable Posture Policy

/// Adaptive layout behavior for foldable / dual-screen postures (zero raw numbers).
public enum FoldablePaneStrategy: String, CaseIterable, Codable, Hashable, Sendable {
    case singlePane = "single-pane"
    case listDetailSplit = "list-detail-split"
    case threePane = "three-pane"
    case hingeAvoidanceSplit = "hinge-avoidance-split"
    case tabletopControlsBottom = "tabletop-controls-bottom"
}

/// Declarative foldable and cover-screen posture policy.
public struct FoldablePosturePolicy: Codable, Hashable, Sendable {
    public let coverScreen: FoldablePaneStrategy
    public let unfolded: FoldablePaneStrategy
    public let tabletop: FoldablePaneStrategy
    public let dualScreen: FoldablePaneStrategy

    public init(
        coverScreen: FoldablePaneStrategy = .singlePane,
        unfolded: FoldablePaneStrategy = .listDetailSplit,
        tabletop: FoldablePaneStrategy = .tabletopControlsBottom,
        dualScreen: FoldablePaneStrategy = .hingeAvoidanceSplit
    ) {
        self.coverScreen = coverScreen
        self.unfolded = unfolded
        self.tabletop = tabletop
        self.dualScreen = dualScreen
    }

    static let allowedKeys: Set<String> = [
        "coverScreen", "unfolded", "tabletop", "dualScreen",
    ]
}

// MARK: - Structural UI IR Types (Zero Raw Numerics)

/// Top-level app metadata inside `faber.ui.json`.
public struct UIAppMetadata: Codable, Hashable, Sendable {
    public let name: String
    public let bundleId: String
    public let subtitle: String

    public init(name: String, bundleId: String, subtitle: String) {
        self.name = name
        self.bundleId = bundleId
        self.subtitle = subtitle
    }

    static let allowedKeys: Set<String> = ["name", "bundleId", "subtitle"]
}

/// Semantic region role inside an archetype shell.
public enum UIRegionRole: String, CaseIterable, Codable, Hashable, Sendable {
    case sidebar
    case content
    case inspector
    case toolbar
    case detail
    case settingsGroup = "settings-group"
    case menuPopover = "menu-popover"
}

/// A structural UI region referencing only semantic token paths (never raw numbers).
public struct UIRegion: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let role: UIRegionRole
    public let title: String
    public let paddingToken: String
    public let surfaceToken: String
    public let radiusToken: String?

    public init(
        id: String,
        role: UIRegionRole,
        title: String,
        paddingToken: String = "space.md",
        surfaceToken: String = "color.surface.primary",
        radiusToken: String? = "radius.card"
    ) {
        self.id = id
        self.role = role
        self.title = title
        self.paddingToken = paddingToken
        self.surfaceToken = surfaceToken
        self.radiusToken = radiusToken
    }

    static let allowedKeys: Set<String> = [
        "id", "role", "title", "paddingToken", "surfaceToken", "radiusToken",
    ]
}

/// A pane descriptor referencing semantic width & spacing tokens.
public struct UIPane: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let regionId: String
    public let minWidthToken: String
    public let idealWidthToken: String
    public let spacingToken: String

    public init(
        id: String,
        title: String,
        regionId: String,
        minWidthToken: String = "layout.sidebarMin",
        idealWidthToken: String = "layout.sidebarIdeal",
        spacingToken: String = "space.sm"
    ) {
        self.id = id
        self.title = title
        self.regionId = regionId
        self.minWidthToken = minWidthToken
        self.idealWidthToken = idealWidthToken
        self.spacingToken = spacingToken
    }

    static let allowedKeys: Set<String> = [
        "id", "title", "regionId", "minWidthToken", "idealWidthToken", "spacingToken",
    ]
}

/// A content section with semantic typography and spacing tokens.
public struct UISection: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let regionId: String
    public let symbolId: String
    public let typographyToken: String
    public let spacingToken: String

    public init(
        id: String,
        title: String,
        regionId: String,
        symbolId: String,
        typographyToken: String = "typography.body",
        spacingToken: String = "space.md"
    ) {
        self.id = id
        self.title = title
        self.regionId = regionId
        self.symbolId = symbolId
        self.typographyToken = typographyToken
        self.spacingToken = spacingToken
    }

    static let allowedKeys: Set<String> = [
        "id", "title", "regionId", "symbolId", "typographyToken", "spacingToken",
    ]
}

/// A semantic interactive action mapped to a logical symbol ID.
public struct UIAction: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let symbolId: String
    public let placement: String
    public let accessibilityLabel: String

    public init(
        id: String,
        title: String,
        symbolId: String,
        placement: String = "toolbar",
        accessibilityLabel: String
    ) {
        self.id = id
        self.title = title
        self.symbolId = symbolId
        self.placement = placement
        self.accessibilityLabel = accessibilityLabel
    }

    static let allowedKeys: Set<String> = [
        "id", "title", "symbolId", "placement", "accessibilityLabel",
    ]
}

// MARK: - Strict Schema Errors

/// Typed errors emitted when parsing or validating `faber.ui.json` Schema v1.
public enum FaberUIError: Error, LocalizedError, Equatable, Sendable {
    case invalidJSON(String)
    case unknownProperty(path: String, key: String)
    case rawNumericLiteral(path: String, value: String)
    case invalidArchetype(String)
    case invalidPlatform(String)
    case unsupportedArchetypeForPlatform(archetype: UIArchetype, platform: PlatformID)
    case missingRequiredField(String)
    case invalidFixtureMatrix(String)
    case invalidStateContract(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let detail):
            "Invalid faber.ui.json: \(detail)"
        case .unknownProperty(let path, let key):
            "Disallowed property '\(key)' at '\(path)' (additionalProperties: false)."
        case .rawNumericLiteral(let path, let value):
            "Raw numeric literal '\(value)' forbidden in faber.ui.json at '\(path)' — reference a semantic token instead."
        case .invalidArchetype(let raw):
            "Invalid archetype '\(raw)'. Allowed: \(UIArchetype.allCases.map(\.rawValue).joined(separator: ", "))."
        case .invalidPlatform(let raw):
            "Invalid target platform '\(raw)'."
        case .unsupportedArchetypeForPlatform(let archetype, let platform):
            "UNSUPPORTED: Archetype '\(archetype.rawValue)' is not supported on platform '\(platform.rawValue)'."
        case .missingRequiredField(let field):
            "Missing required field '\(field)' in faber.ui.json."
        case .invalidFixtureMatrix(let detail):
            "Invalid sparse fixture matrix: \(detail)"
        case .invalidStateContract(let detail):
            "Invalid Calm 7-State contract: \(detail)"
        }
    }
}

// MARK: - FaberUIDocument (Schema v1)

/// Strict declarative UI IR (`faber.ui.json` Schema v1).
/// Enforces `additionalProperties: false`, zero raw numeric literals, closed 4-archetype enum,
/// LogicalSymbolTable, Calm 7-State contract, 8–10 cell sparse fixtures, and FoldablePosturePolicy.
public struct FaberUIDocument: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = "1.0"
    public static let allowedTopLevelKeys: Set<String> = [
        "schemaVersion",
        "$schema",
        "app",
        "archetype",
        "targets",
        "symbols",
        "regions",
        "panes",
        "sections",
        "actions",
        "states",
        "fixtures",
        "foldablePolicy",
        "tokensRef",
    ]
    private static let numericExemptKeys: Set<String> = ["schemaVersion", "version", "cellCount"]

    public let schemaVersion: String
    public let app: UIAppMetadata
    public let archetype: UIArchetype
    public let targets: [PlatformID]
    public let symbols: [LogicalSymbol]
    public let regions: [UIRegion]
    public let panes: [UIPane]
    public let sections: [UISection]
    public let actions: [UIAction]
    public let states: [CalmUIState]
    public let fixtures: [SparseFixtureCell]
    public let foldablePolicy: FoldablePosturePolicy
    public let tokensRef: String

    public var symbolTable: LogicalSymbolTable {
        LogicalSymbolTable(entries: symbols)
    }

    public init(
        schemaVersion: String = FaberUIDocument.currentSchemaVersion,
        app: UIAppMetadata,
        archetype: UIArchetype,
        targets: [PlatformID],
        symbols: [LogicalSymbol],
        regions: [UIRegion],
        panes: [UIPane],
        sections: [UISection],
        actions: [UIAction],
        states: [CalmUIState] = CalmUIState.allCases,
        fixtures: [SparseFixtureCell],
        foldablePolicy: FoldablePosturePolicy = FoldablePosturePolicy(),
        tokensRef: String = "tokens.json"
    ) throws {
        self.schemaVersion = schemaVersion
        self.app = app
        self.archetype = archetype
        self.targets = targets
        self.symbols = symbols.sorted { $0.id < $1.id }
        self.regions = regions
        self.panes = panes
        self.sections = sections
        self.actions = actions
        self.states = states
        self.fixtures = fixtures
        self.foldablePolicy = foldablePolicy
        self.tokensRef = tokensRef
        try validateSemantics()
    }

    /// Strict Schema v1 parser from UTF-8 JSON data.
    public init(jsonData: Data) throws {
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: jsonData, options: [])
        } catch {
            throw FaberUIError.invalidJSON(error.localizedDescription)
        }
        guard let root = rawObj as? [String: Any] else {
            throw FaberUIError.invalidJSON("Root faber.ui.json must be a JSON object.")
        }

        // 1. Strict top-level additionalProperties: false
        for key in root.keys.sorted() {
            if !Self.allowedTopLevelKeys.contains(key) {
                throw FaberUIError.unknownProperty(path: "$", key: key)
            }
        }

        // 2. Recursive zero-raw-numeric-literal scan
        try Self.scanRawNumbers(root, path: "$")

        // 3. Validate archetype before Codable decode for crisp typed errors
        guard let rawArchetype = root["archetype"] as? String else {
            throw FaberUIError.missingRequiredField("archetype")
        }
        guard let parsedArchetype = UIArchetype(rawValue: rawArchetype) else {
            throw FaberUIError.invalidArchetype(rawArchetype)
        }

        // 4. Validate targets
        guard let rawTargets = root["targets"] as? [String], !rawTargets.isEmpty else {
            throw FaberUIError.missingRequiredField("targets")
        }
        var parsedTargets: [PlatformID] = []
        for rawPlatform in rawTargets {
            guard let p = PlatformID(rawValue: rawPlatform) else {
                throw FaberUIError.invalidPlatform(rawPlatform)
            }
            parsedTargets.append(p)
        }

        // 5. Strict nested additionalProperties: false checks
        if let appObj = root["app"] as? [String: Any] {
            try Self.validateAllowedKeys(appObj, allowed: UIAppMetadata.allowedKeys, path: "$.app")
        } else {
            throw FaberUIError.missingRequiredField("app")
        }
        if let symbolsArr = root["symbols"] as? [[String: Any]] {
            for (idx, item) in symbolsArr.enumerated() {
                try Self.validateAllowedKeys(item, allowed: LogicalSymbol.allowedKeys, path: "$.symbols[\(idx)]")
            }
        }
        if let regionsArr = root["regions"] as? [[String: Any]] {
            for (idx, item) in regionsArr.enumerated() {
                try Self.validateAllowedKeys(item, allowed: UIRegion.allowedKeys, path: "$.regions[\(idx)]")
            }
        }
        if let panesArr = root["panes"] as? [[String: Any]] {
            for (idx, item) in panesArr.enumerated() {
                try Self.validateAllowedKeys(item, allowed: UIPane.allowedKeys, path: "$.panes[\(idx)]")
            }
        }
        if let sectionsArr = root["sections"] as? [[String: Any]] {
            for (idx, item) in sectionsArr.enumerated() {
                try Self.validateAllowedKeys(item, allowed: UISection.allowedKeys, path: "$.sections[\(idx)]")
            }
        }
        if let actionsArr = root["actions"] as? [[String: Any]] {
            for (idx, item) in actionsArr.enumerated() {
                try Self.validateAllowedKeys(item, allowed: UIAction.allowedKeys, path: "$.actions[\(idx)]")
            }
        }
        if let fixturesArr = root["fixtures"] as? [[String: Any]] {
            for (idx, item) in fixturesArr.enumerated() {
                try Self.validateAllowedKeys(item, allowed: SparseFixtureCell.allowedKeys, path: "$.fixtures[\(idx)]")
            }
        }
        if let foldableObj = root["foldablePolicy"] as? [String: Any] {
            try Self.validateAllowedKeys(foldableObj, allowed: FoldablePosturePolicy.allowedKeys, path: "$.foldablePolicy")
        }

        // 6. Decode strongly typed fields
        let decoder = JSONDecoder()
        let decoded: FaberUIDocument
        do {
            decoded = try decoder.decode(FaberUIDocument.self, from: jsonData)
        } catch {
            throw FaberUIError.invalidJSON(error.localizedDescription)
        }

        self.schemaVersion = decoded.schemaVersion
        self.app = decoded.app
        self.archetype = parsedArchetype
        self.targets = parsedTargets
        self.symbols = decoded.symbols.sorted { $0.id < $1.id }
        self.regions = decoded.regions
        self.panes = decoded.panes
        self.sections = decoded.sections
        self.actions = decoded.actions
        self.states = decoded.states
        self.fixtures = decoded.fixtures
        self.foldablePolicy = decoded.foldablePolicy
        self.tokensRef = decoded.tokensRef

        try validateSemantics()
    }

    public init(jsonString: String) throws {
        guard let data = jsonString.data(using: .utf8) else {
            throw FaberUIError.invalidJSON("Input string is not valid UTF-8.")
        }
        try self.init(jsonData: data)
    }

    /// Returns a copy scoped to a single target platform for standalone spike emission.
    public func scoped(to platform: PlatformID) throws -> FaberUIDocument {
        try FaberUIDocument(
            schemaVersion: schemaVersion,
            app: app,
            archetype: archetype,
            targets: [platform],
            symbols: symbols,
            regions: regions,
            panes: panes,
            sections: sections,
            actions: actions,
            states: states,
            fixtures: fixtures,
            foldablePolicy: foldablePolicy,
            tokensRef: tokensRef
        )
    }

    /// Deterministically serializes this document to canonical UTF-8 JSON (sorted keys, pretty-printed).
    public func canonicalJSONString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard let str = String(data: data, encoding: .utf8) else {
            throw FaberUIError.invalidJSON("Failed to encode FaberUIDocument as UTF-8.")
        }
        return str + "\n"
    }

    // MARK: - Semantic Validation

    private func validateSemantics() throws {
        if targets.isEmpty {
            throw FaberUIError.missingRequiredField("targets")
        }
        for target in targets {
            if !archetype.isSupported(on: target) {
                throw FaberUIError.unsupportedArchetypeForPlatform(archetype: archetype, platform: target)
            }
        }
        // Calm 7-State contract: must include all 7 canonical states
        let stateSet = Set(states)
        if stateSet.count != CalmUIState.allCases.count {
            let missing = CalmUIState.allCases.filter { !stateSet.contains($0) }.map(\.rawValue)
            throw FaberUIError.invalidStateContract("Missing Calm 7-State entries: \(missing.joined(separator: ", ")).")
        }
        // 8–10 cell sparse fixture contract
        if !(8...10).contains(fixtures.count) {
            throw FaberUIError.invalidFixtureMatrix("Expected 8–10 sparse fixture cells, found \(fixtures.count).")
        }
    }

    private static func validateAllowedKeys(_ dict: [String: Any], allowed: Set<String>, path: String) throws {
        for key in dict.keys.sorted() {
            if !allowed.contains(key) {
                throw FaberUIError.unknownProperty(path: path, key: key)
            }
        }
    }

    private static func scanRawNumbers(_ obj: Any, path: String) throws {
        if let dict = obj as? [String: Any] {
            for key in dict.keys.sorted() {
                if numericExemptKeys.contains(key) { continue }
                guard let val = dict[key] else { continue }
                try scanRawNumbers(val, path: "\(path).\(key)")
            }
        } else if let arr = obj as? [Any] {
            for (idx, item) in arr.enumerated() {
                try scanRawNumbers(item, path: "\(path)[\(idx)]")
            }
        } else if let num = obj as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return
            }
            throw FaberUIError.rawNumericLiteral(path: path, value: "\(num)")
        }
    }

    // MARK: - Canonical Starter Factory

    /// Builds a valid Schema v1 `FaberUIDocument` for any of the 4 closed archetypes.
    public static func starter(
        archetype: UIArchetype,
        targets: [PlatformID]? = nil,
        appName: String = "Atelier",
        bundleId: String = "com.faber.spike.atelier",
        foldablePolicy: FoldablePosturePolicy = FoldablePosturePolicy()
    ) throws -> FaberUIDocument {
        let resolvedTargets: [PlatformID]
        if let targets {
            resolvedTargets = targets
        } else if archetype == .utilityMenuBar {
            resolvedTargets = [.macos]
        } else {
            resolvedTargets = [.macos, .web]
        }

        let regions: [UIRegion]
        let panes: [UIPane]
        let sections: [UISection]
        let actions: [UIAction]

        switch archetype {
        case .studioThreePane:
            regions = [
                UIRegion(id: "sidebar", role: .sidebar, title: "Workspace", paddingToken: "space.sm", surfaceToken: "color.surface.sidebar", radiusToken: "radius.card"),
                UIRegion(id: "stage", role: .content, title: "Canvas", paddingToken: "space.md", surfaceToken: "color.surface.primary", radiusToken: "radius.card"),
                UIRegion(id: "inspector", role: .inspector, title: "Inspector", paddingToken: "space.sm", surfaceToken: "color.surface.secondary", radiusToken: "radius.card"),
            ]
            panes = [
                UIPane(id: "pane.sidebar", title: "Library", regionId: "sidebar", minWidthToken: "layout.sidebarMin", idealWidthToken: "layout.sidebarIdeal", spacingToken: "space.sm"),
                UIPane(id: "pane.stage", title: "Studio Stage", regionId: "stage", minWidthToken: "layout.contentMin", idealWidthToken: "layout.contentIdeal", spacingToken: "space.md"),
                UIPane(id: "pane.inspector", title: "Properties", regionId: "inspector", minWidthToken: "layout.inspectorMin", idealWidthToken: "layout.inspectorIdeal", spacingToken: "space.sm"),
            ]
            sections = [
                UISection(id: "section.collections", title: "Collections", regionId: "sidebar", symbolId: "nav.library", typographyToken: "typography.body", spacingToken: "space.sm"),
                UISection(id: "section.canvas", title: "Active Document", regionId: "stage", symbolId: "status.ready", typographyToken: "typography.title", spacingToken: "space.md"),
                UISection(id: "section.properties", title: "Optical Craft", regionId: "inspector", symbolId: "nav.settings", typographyToken: "typography.body", spacingToken: "space.sm"),
            ]
            actions = [
                UIAction(id: "action.compose", title: "Compose", symbolId: "action.compose", placement: "toolbar", accessibilityLabel: "Compose item"),
                UIAction(id: "action.export", title: "Export", symbolId: "action.export", placement: "toolbar", accessibilityLabel: "Export artifact"),
                UIAction(id: "action.inspector", title: "Inspector", symbolId: "action.inspector", placement: "toolbar", accessibilityLabel: "Toggle inspector"),
            ]

        case .listDetail:
            regions = [
                UIRegion(id: "list", role: .sidebar, title: "Items", paddingToken: "space.sm", surfaceToken: "color.surface.sidebar", radiusToken: "radius.card"),
                UIRegion(id: "detail", role: .detail, title: "Detail", paddingToken: "space.md", surfaceToken: "color.surface.primary", radiusToken: "radius.card"),
            ]
            panes = [
                UIPane(id: "pane.list", title: "Index", regionId: "list", minWidthToken: "layout.sidebarMin", idealWidthToken: "layout.sidebarIdeal", spacingToken: "space.sm"),
                UIPane(id: "pane.detail", title: "Document", regionId: "detail", minWidthToken: "layout.contentMin", idealWidthToken: "layout.contentIdeal", spacingToken: "space.md"),
            ]
            sections = [
                UISection(id: "section.list", title: "Recent Notes", regionId: "list", symbolId: "nav.library", typographyToken: "typography.body", spacingToken: "space.sm"),
                UISection(id: "section.detail", title: "Entry Detail", regionId: "detail", symbolId: "status.ready", typographyToken: "typography.title", spacingToken: "space.md"),
            ]
            actions = [
                UIAction(id: "action.compose", title: "New Note", symbolId: "action.compose", placement: "toolbar", accessibilityLabel: "Compose item"),
                UIAction(id: "action.export", title: "Share", symbolId: "action.export", placement: "toolbar", accessibilityLabel: "Export artifact"),
            ]

        case .settingsGrouped:
            regions = [
                UIRegion(id: "settings.general", role: .settingsGroup, title: "General", paddingToken: "space.md", surfaceToken: "color.surface.primary", radiusToken: "radius.card"),
                UIRegion(id: "settings.appearance", role: .settingsGroup, title: "Appearance", paddingToken: "space.md", surfaceToken: "color.surface.secondary", radiusToken: "radius.card"),
            ]
            panes = [
                UIPane(id: "pane.settings", title: "Preferences", regionId: "settings.general", minWidthToken: "layout.contentMin", idealWidthToken: "layout.contentIdeal", spacingToken: "space.md"),
            ]
            sections = [
                UISection(id: "section.general", title: "Workspace Preferences", regionId: "settings.general", symbolId: "nav.settings", typographyToken: "typography.body", spacingToken: "space.md"),
                UISection(id: "section.appearance", title: "Typography & Contrast", regionId: "settings.appearance", symbolId: "status.ready", typographyToken: "typography.body", spacingToken: "space.sm"),
            ]
            actions = [
                UIAction(id: "action.export", title: "Export Profile", symbolId: "action.export", placement: "toolbar", accessibilityLabel: "Export artifact"),
            ]

        case .utilityMenuBar:
            regions = [
                UIRegion(id: "menu.popover", role: .menuPopover, title: "Quick Utility", paddingToken: "space.md", surfaceToken: "color.surface.primary", radiusToken: "radius.card"),
            ]
            panes = [
                UIPane(id: "pane.popover", title: "Utility Popover", regionId: "menu.popover", minWidthToken: "layout.sidebarMin", idealWidthToken: "layout.sidebarIdeal", spacingToken: "space.sm"),
            ]
            sections = [
                UISection(id: "section.status", title: "System Status", regionId: "menu.popover", symbolId: "status.ready", typographyToken: "typography.body", spacingToken: "space.sm"),
            ]
            actions = [
                UIAction(id: "action.compose", title: "Quick Note", symbolId: "action.compose", placement: "popover", accessibilityLabel: "Compose item"),
                UIAction(id: "action.settings", title: "Preferences", symbolId: "nav.settings", placement: "popover", accessibilityLabel: "Settings"),
            ]
        }

        let fixtures: [SparseFixtureCell] = [
            SparseFixtureCell(id: "cell-01-light-resting", label: "Light Resting", state: .resting, appearance: .light, viewport: .desktopDefault),
            SparseFixtureCell(id: "cell-02-dark-resting", label: "Dark Resting", state: .resting, appearance: .dark, viewport: .desktopDefault),
            SparseFixtureCell(id: "cell-03-light-populated", label: "Light Populated", state: .populated, appearance: .light, viewport: .desktopWide),
            SparseFixtureCell(id: "cell-04-dark-active", label: "Dark Active", state: .active, appearance: .dark, viewport: .desktopDefault, interactiveTarget: "action.compose"),
            SparseFixtureCell(id: "cell-05-light-empty", label: "Light Empty", state: .empty, appearance: .light, viewport: .desktopDefault),
            SparseFixtureCell(id: "cell-06-dark-loading", label: "Dark Loading", state: .loading, appearance: .dark, viewport: .compact),
            SparseFixtureCell(id: "cell-07-light-error", label: "Light Error", state: .error, appearance: .light, viewport: .desktopDefault),
            SparseFixtureCell(id: "cell-08-cjk-populated", label: "CJK Populated", state: .populated, appearance: .light, viewport: .desktopDefault, locale: "zh-Hans"),
        ]

        return try FaberUIDocument(
            app: UIAppMetadata(
                name: appName,
                bundleId: bundleId,
                subtitle: "Compiled native spike"
            ),
            archetype: archetype,
            targets: resolvedTargets,
            symbols: LogicalSymbolTable.starter.entries,
            regions: regions,
            panes: panes,
            sections: sections,
            actions: actions,
            states: CalmUIState.allCases,
            fixtures: fixtures,
            foldablePolicy: foldablePolicy,
            tokensRef: "tokens.json"
        )
    }
}

// MARK: - Canonical Starter DTCG 2025.10 Tokens

/// Canonical WCAG 2.2 AA + APCA + CJK-safe starter W3C DTCG 2025.10 token set for spikes.
public enum FaberStarterTokens {
    public static let defaultJSON: String = """
    {
      "color": {
        "$type": "color",
        "surface": {
          "primary": { "$value": "#F8FAFC" },
          "secondary": { "$value": "#F1F5F9" },
          "sidebar": { "$value": "#EEF2F6" },
          "elevated": { "$value": "#FFFFFF" }
        },
        "text": {
          "primary": { "$value": "#0F172A" },
          "secondary": { "$value": "#475569" }
        },
        "accent": {
          "primary": { "$value": "#1D4ED8" },
          "subtle": { "$value": "#DBEAFE" }
        },
        "border": {
          "field": { "$value": "#CBD5E1" }
        },
        "status": {
          "ready": { "$value": "#15803D" },
          "error": { "$value": "#B91C1C" }
        }
      },
      "space": {
        "$type": "dimension",
        "xs": { "$value": "4px" },
        "sm": { "$value": "8px" },
        "md": { "$value": "16px" },
        "lg": { "$value": "24px" }
      },
      "radius": {
        "$type": "dimension",
        "control": { "$value": "8px" },
        "card": { "$value": "12px" },
        "container": { "$value": "20px" }
      },
      "border": {
        "$type": "dimension",
        "focus": { "$value": "2px" }
      },
      "layout": {
        "$type": "dimension",
        "sidebarMin": { "$value": "220px" },
        "sidebarIdeal": { "$value": "260px" },
        "contentMin": { "$value": "420px" },
        "contentIdeal": { "$value": "640px" },
        "inspectorMin": { "$value": "240px" },
        "inspectorIdeal": { "$value": "280px" },
        "iconButton": { "$value": "32px" }
      },
      "typography": {
        "$type": "typography",
        "body": {
          "$value": {
            "fontFamily": ["SF Pro Text", "PingFang SC", "system-ui", "sans-serif"],
            "fontSize": "1rem",
            "fontWeight": 400,
            "lineHeight": 1.6
          }
        },
        "title": {
          "$value": {
            "fontFamily": ["SF Pro Display", "PingFang SC", "system-ui", "sans-serif"],
            "fontSize": "1.25rem",
            "fontWeight": 600,
            "lineHeight": 1.5
          }
        }
      }
    }
    """

    public static func defaultResolvedTokens() throws -> ResolvedTokenSet {
        try DTCGDocument(jsonString: defaultJSON).resolve()
    }
}
