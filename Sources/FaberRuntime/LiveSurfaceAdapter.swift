import FaberSpecRegistry
import FaberConformance
import FaberProtocol
import Foundation

// MARK: - Core Live Runtime Types

/// Target live OS / Web surface supported by Faber v3 Live OS Runtime.
public enum LivePlatform: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case web
    case ios
    case android
    case linux
    case macos
    case harmony
    case windows

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .web: "Web (Playwright / Browser)"
        case .ios: "iOS / iPadOS (CoreSimulator)"
        case .android: "Android (AVD / Foldable / ADB)"
        case .linux: "Linux (Lima / Virtualization)"
        case .macos: "macOS (Virtualization / Tart)"
        case .harmony: "HarmonyOS NEXT (DevEco / HDC)"
        case .windows: "Windows 11 (Local VM / Optional SSH)"
        }
    }

    /// Rollout tier (1 = immediate high-ROI, 2 = native VZ desktop, 3 = vendor-gated).
    public var tier: Int {
        switch self {
        case .web, .ios, .android, .linux: 1
        case .macos: 2
        case .harmony, .windows: 3
        }
    }

    public var specPlatformID: PlatformID {
        switch self {
        case .web: .web
        case .ios: .ios
        case .android: .android
        case .linux: .linux
        case .macos: .macos
        case .harmony: .harmonyos
        case .windows: .windows
        }
    }

    public static func parse(_ raw: String) -> LivePlatform? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let direct = LivePlatform(rawValue: normalized) {
            return direct
        }
        switch normalized {
        case "harmonyos", "harmony-os", "openharmony":
            return .harmony
        case "ipados":
            return .ios
        case "win", "win11", "windows11":
            return .windows
        default:
            return nil
        }
    }
}

/// Appearance / color scheme emulated or toggled on a live surface.
public enum LiveTheme: String, CaseIterable, Codable, Hashable, Sendable {
    case light
    case dark

    public static func parse(_ raw: String) -> LiveTheme? {
        LiveTheme(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

/// Physical or window posture for adaptive / foldable surfaces.
public enum DevicePosture: String, CaseIterable, Codable, Hashable, Sendable {
    case phone
    case folded
    case halfOpen = "half-open"
    case unfolded
    case tablet
    case desktop

    /// Default viewport dimensions (width, height) in logical pixels for web emulation.
    public var defaultViewport: (width: Int, height: Int) {
        switch self {
        case .phone, .folded: (390, 844)
        case .halfOpen: (673, 841)
        case .unfolded: (841, 841)
        case .tablet: (1024, 1366)
        case .desktop: (1920, 1080)
        }
    }

    /// Default Android `cmd device_state state <id>` numeric state identifier (legacy `0/1/2` table).
    public var androidDeviceStateID: Int? {
        switch self {
        case .phone, .folded: 0
        case .halfOpen: 1
        case .unfolded: 2
        case .tablet, .desktop: nil
        }
    }

    /// Parses `adb shell cmd device_state print-states` output into a posture-to-state-ID lookup table.
    /// Android API 36+ foldables (e.g. `7.6in Foldable`) may shift state IDs to `1/2/3` instead of `0/1/2`.
    public static func parseAndroidDeviceStates(_ output: String) -> [DevicePosture: Int] {
        var states: [DevicePosture: Int] = [:]
        let pattern = /DeviceState\{[^}]*identifier\s*=\s*([0-9]+)[^}]*name\s*=\s*['"]?([A-Za-z0-9_-]+)['"]?/
        for match in output.matches(of: pattern) {
            guard let id = Int(match.1) else { continue }
            let name = String(match.2)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
                .replacingOccurrences(of: "-", with: "_")
            switch name {
            case "CLOSED", "FOLDED":
                if states[.folded] == nil { states[.folded] = id }
                if states[.phone] == nil { states[.phone] = id }
            case "HALF_OPENED", "HALF_OPEN", "TENT", "TABLETOP":
                if states[.halfOpen] == nil { states[.halfOpen] = id }
            case "OPENED", "OPEN", "FLAT", "UNFOLDED":
                if states[.unfolded] == nil { states[.unfolded] = id }
            default:
                continue
            }
        }
        return states
    }

    /// Resolves the Android `cmd device_state state <id>` numeric identifier for this posture
    /// from `adb shell cmd device_state print-states` output, falling back to the legacy `0/1/2` table.
    public func androidDeviceStateID(fromPrintStates output: String?) -> Int? {
        guard let fallback = androidDeviceStateID else { return nil }
        guard let output, !output.isEmpty else { return fallback }
        return Self.parseAndroidDeviceStates(output)[self] ?? fallback
    }

    public static func parse(_ raw: String) -> DevicePosture? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if let direct = DevicePosture(rawValue: normalized) {
            return direct
        }
        switch normalized {
        case "closed": return .folded
        case "open", "flat": return .unfolded
        case "halfopen", "tent", "tabletop": return .halfOpen
        default: return nil
        }
    }
}

// MARK: - Errors

public enum LiveRuntimeError: Error, LocalizedError, Equatable, Sendable {
    case sandboxRestricted(String)
    case invalidInput(String)
    case invalidRemoteHost(String)
    case adapterNotImplemented(platform: LivePlatform, note: String)
    case missingTool(platform: LivePlatform, tool: String, detail: String)
    case routeNotFound(String)
    case flowNotFound(String)
    case platformNotSupportedForRoute(routeId: String, platform: LivePlatform)
    case sessionNotFound(platform: LivePlatform)
    case commandFailed(command: String, exitCode: Int32, stderr: String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .sandboxRestricted(let msg):
            return "Sandbox restriction: \(msg)"
        case .invalidInput(let msg):
            return "Invalid runtime input: \(msg)"
        case .invalidRemoteHost(let host):
            return "Invalid SSH host alias '\(host)': must match ^[A-Za-z0-9][A-Za-z0-9._@-]{0,127}$ with no shell metacharacters or leading '-'."
        case .adapterNotImplemented(let platform, let note):
            return "Live adapter for '\(platform.rawValue)' is not implemented: \(note)"
        case .missingTool(let platform, let tool, let detail):
            return "Missing required tool '\(tool)' for '\(platform.rawValue)': \(detail)"
        case .routeNotFound(let id):
            return "Route '\(id)' not found in route manifest."
        case .flowNotFound(let id):
            return "Flow '\(id)' not found in route manifest."
        case .platformNotSupportedForRoute(let routeId, let platform):
            return "Route '\(routeId)' does not declare support for platform '\(platform.rawValue)'."
        case .sessionNotFound(let platform):
            return "No active live session found for platform '\(platform.rawValue)'."
        case .commandFailed(let command, let exitCode, let stderr):
            let suffix = stderr.isEmpty ? "" : ": \(stderr)"
            return "Command '\(command)' failed with exit code \(exitCode)\(suffix)"
        case .ioFailed(let detail):
            return "I/O error: \(detail)"
        }
    }
}

// MARK: - Capability Probe & Session Models

public struct LiveToolProbe: Codable, Equatable, Hashable, Sendable {
    public let tool: String
    public let available: Bool
    public let path: String?
    public let version: String?

    public init(tool: String, available: Bool, path: String? = nil, version: String? = nil) {
        self.tool = tool
        self.available = available
        self.path = path
        self.version = version
    }
}

public struct LiveCapabilityStatus: Codable, Equatable, Hashable, Sendable {
    public let platform: LivePlatform
    public let tier: Int
    public let available: Bool
    public let implemented: Bool
    public let host: String
    public let tools: [LiveToolProbe]
    public let devices: [String]
    public let notes: String?

    public init(
        platform: LivePlatform,
        tier: Int,
        available: Bool,
        implemented: Bool,
        host: String,
        tools: [LiveToolProbe],
        devices: [String] = [],
        notes: String? = nil
    ) {
        self.platform = platform
        self.tier = tier
        self.available = available
        self.implemented = implemented
        self.host = host
        self.tools = tools
        self.devices = devices
        self.notes = notes
    }
}

public struct LiveStartOptions: Codable, Equatable, Hashable, Sendable {
    public let device: String?
    public let posture: DevicePosture?
    public let host: String?
    public let port: Int?
    public let proxyJump: String?
    public let baseURL: String?
    public let viewportWidth: Int?
    public let viewportHeight: Int?
    public let bundleId: String?
    public let allowHostWindow: Bool

    public init(
        device: String? = nil,
        posture: DevicePosture? = nil,
        host: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        baseURL: String? = nil,
        viewportWidth: Int? = nil,
        viewportHeight: Int? = nil,
        bundleId: String? = nil,
        allowHostWindow: Bool = false
    ) {
        self.device = device
        self.posture = posture
        self.host = host
        self.port = port
        self.proxyJump = proxyJump
        self.baseURL = baseURL
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.bundleId = bundleId
        self.allowHostWindow = allowHostWindow
    }
}

public struct LiveSession: Codable, Equatable, Hashable, Sendable {
    public let sessionId: String
    public let platform: LivePlatform
    public let device: String?
    public let posture: DevicePosture?
    public let host: String
    public let status: String
    public let startedAt: String
    public let metadata: [String: String]

    public init(
        sessionId: String,
        platform: LivePlatform,
        device: String?,
        posture: DevicePosture?,
        host: String,
        status: String,
        startedAt: String,
        metadata: [String: String] = [:]
    ) {
        self.sessionId = sessionId
        self.platform = platform
        self.device = device
        self.posture = posture
        self.host = host
        self.status = status
        self.startedAt = startedAt
        self.metadata = metadata
    }
}

public enum LiveInputAction: Equatable, Hashable, Sendable {
    case tap(x: Double?, y: Double?, target: String?)
    case type(text: String, target: String?)
    case key(name: String)
    case swipe(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int?)
    case posture(DevicePosture)
    case wait(durationMs: Int)

    public var actionName: String {
        switch self {
        case .tap: "tap"
        case .type: "type"
        case .key: "key"
        case .swipe: "swipe"
        case .posture: "posture"
        case .wait: "wait"
        }
    }
}

public struct LiveActionReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let platform: LivePlatform
    public let sessionId: String?
    public let action: String
    public let detail: String
    public let commands: [String]
    public let artifactPath: String?

    public init(
        ok: Bool,
        platform: LivePlatform,
        sessionId: String? = nil,
        action: String,
        detail: String,
        commands: [String] = [],
        artifactPath: String? = nil
    ) {
        self.ok = ok
        self.platform = platform
        self.sessionId = sessionId
        self.action = action
        self.detail = detail
        self.commands = commands
        self.artifactPath = artifactPath
    }
}

// MARK: - Unified Cross-Platform Accessibility Tree Models

/// Bounding rectangle in logical/physical screen pixels for a live UI element.
public struct LiveAXBounds: Codable, Equatable, Hashable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public var isVisible: Bool { width > 0 && height > 0 }
    public var centerPoint: (x: Double, y: Double) {
        (Double(x) + Double(width) / 2.0, Double(y) + Double(height) / 2.0)
    }

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Unified accessibility / UI element node returned by `faber live ax-tree` across all 7 platforms.
public struct LiveAXNode: Codable, Equatable, Hashable, Sendable {
    public let automationId: String
    public let name: String
    public let controlType: String
    public let bounds: LiveAXBounds
    public let isEnabled: Bool
    public let hasKeyboardFocus: Bool
    /// Native visibility when the guest can distinguish an offscreen node from a visible rectangle.
    public let isOffscreen: Bool?
    public let isInteractive: Bool?
    /// Optional guest observations. A missing measurement carries no default style.
    public let rowGroup, fgColor, bgColor: String?
    public let fontSizePt: Double?
    public let fontCJKVerified: Bool?
    /// Explicit per-item toggle/checkbox state (`on` | `off` | `unknown`).
    /// Legacy guest helpers omit this key; consumers must treat missing toggle state on toggle controls as `.unknown`.
    public let toggleState: ToggleState?
    public let children: [LiveAXNode]

    public init(
        automationId: String,
        name: String,
        controlType: String,
        bounds: LiveAXBounds,
        isEnabled: Bool,
        hasKeyboardFocus: Bool,
        isOffscreen: Bool? = nil,
        isInteractive: Bool? = nil,
        rowGroup: String? = nil,
        fgColor: String? = nil,
        bgColor: String? = nil,
        fontSizePt: Double? = nil,
        fontCJKVerified: Bool? = nil,
        toggleState: ToggleState? = nil,
        children: [LiveAXNode] = []
    ) {
        self.automationId = automationId
        self.name = name
        self.controlType = controlType
        self.bounds = bounds
        self.isEnabled = isEnabled
        self.hasKeyboardFocus = hasKeyboardFocus
        self.isOffscreen = isOffscreen
        self.isInteractive = isInteractive
        self.rowGroup = rowGroup
        self.fgColor = fgColor
        self.bgColor = bgColor
        self.fontSizePt = fontSizePt
        self.fontCJKVerified = fontCJKVerified
        self.toggleState = toggleState
        self.children = children
    }

    public func clipped(toMaxDepth maxDepth: Int) -> LiveAXNode {
        if children.isEmpty { return self }
        return LiveAXNode(
            automationId: automationId,
            name: name,
            controlType: controlType,
            bounds: bounds,
            isEnabled: isEnabled,
            hasKeyboardFocus: hasKeyboardFocus,
            isOffscreen: isOffscreen,
            isInteractive: isInteractive,
            rowGroup: rowGroup, fgColor: fgColor, bgColor: bgColor,
            fontSizePt: fontSizePt, fontCJKVerified: fontCJKVerified,
            toggleState: toggleState,
            children: maxDepth <= 1 ? [] : children.map { $0.clipped(toMaxDepth: maxDepth - 1) }
        )
    }

    /// Resolves a semantic `--target` query (automationId, resource-id suffix, ARIA label, name, or title)
    /// to the best matching element with visible bounds.
    public func findTarget(_ rawQuery: String) -> LiveAXNode? {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let lowerQuery = query.lowercased()

        func resourceSuffix(_ id: String) -> String {
            if let range = id.range(of: ":id/", options: .backwards) {
                return String(id[range.upperBound...]).lowercased()
            }
            return id.lowercased()
        }

        func collect(_ node: LiveAXNode, depth: Int, into list: inout [(node: LiveAXNode, depth: Int)]) {
            list.append((node, depth))
            for child in node.children {
                collect(child, depth: depth + 1, into: &list)
            }
        }

        var flat: [(node: LiveAXNode, depth: Int)] = []
        collect(self, depth: 0, into: &flat)

        // Score candidates: higher score wins; ties prefer enabled, visible, deeper (more specific) element.
        func score(_ item: (node: LiveAXNode, depth: Int)) -> Int? {
            let n = item.node
            let lowerId = n.automationId.lowercased()
            let suffixId = resourceSuffix(n.automationId)
            let lowerName = n.name.lowercased()

            let matchTier: Int
            if !lowerId.isEmpty && (lowerId == lowerQuery || suffixId == lowerQuery) {
                matchTier = 400
            } else if !lowerName.isEmpty && lowerName == lowerQuery {
                matchTier = 300
            } else if !lowerId.isEmpty && lowerId.contains(lowerQuery) {
                matchTier = 200
            } else if !lowerName.isEmpty && lowerName.contains(lowerQuery) {
                matchTier = 100
            } else {
                return nil
            }

            let visibleBonus = n.bounds.isVisible ? 40 : 0
            let enabledBonus = n.isEnabled ? 20 : 0
            return matchTier + visibleBonus + enabledBonus + min(item.depth, 15)
        }

        return flat
            .compactMap { item -> (node: LiveAXNode, score: Int)? in
                guard let s = score(item) else { return nil }
                return (item.node, s)
            }
            .filter { $0.node.bounds.isVisible }
            .max(by: { $0.score < $1.score })?.node
    }
}

/// Machine-readable receipt returned by `faber live ax-tree --platform <p> [--json]`.
public struct LiveAXTreeReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let platform: LivePlatform
    public let host: String
    public let process: String?
    public let title: String?
    public let tree: LiveAXNode
    public let commands: [String]

    public init(
        ok: Bool = true,
        platform: LivePlatform = .windows,
        host: String,
        process: String? = nil,
        title: String? = nil,
        tree: LiveAXNode,
        commands: [String] = []
    ) {
        self.ok = ok
        self.platform = platform
        self.host = host
        self.process = process
        self.title = title
        self.tree = tree
        self.commands = commands
    }
}

public struct LiveCaptureReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let platform: LivePlatform
    public let routeId: String?
    public let theme: LiveTheme?
    public let fixture: String?
    public let outputPath: String
    public let bytes: Int
    public let commands: [String]
    public let note: String?
    public let visualGrade: GraderReceipt?

    public init(
        ok: Bool,
        platform: LivePlatform,
        routeId: String? = nil,
        theme: LiveTheme? = nil,
        fixture: String? = nil,
        outputPath: String,
        bytes: Int,
        commands: [String] = [],
        note: String? = nil,
        visualGrade: GraderReceipt? = nil
    ) {
        self.ok = ok
        self.platform = platform
        self.routeId = routeId
        self.theme = theme
        self.fixture = fixture
        self.outputPath = outputPath
        self.bytes = bytes
        self.commands = commands
        self.note = note
        self.visualGrade = visualGrade
    }
}

// MARK: - Unified LiveSurfaceAdapter Protocol

public protocol LiveSurfaceAdapter: Sendable {
    var platform: LivePlatform { get }
    var isImplemented: Bool { get }

    func probe(host: String?) -> LiveCapabilityStatus
    func start(options: LiveStartOptions) throws -> LiveSession
    func stop(sessionId: String, host: String?) throws -> LiveActionReceipt
    func navigate(
        route: RouteDefinition,
        deepLink: String,
        fixture: String?,
        theme: LiveTheme?,
        session: LiveSession?
    ) throws -> LiveActionReceipt
    func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt
    func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt
}

public extension LiveSurfaceAdapter {
    func normalizedRemoteHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty || trimmed == "local") ? nil : trimmed
    }

    func normalizedHostLabel(_ raw: String?) -> String {
        normalizedRemoteHost(raw) ?? "local"
    }

    func sessionHost(_ session: LiveSession?) -> String? {
        normalizedRemoteHost(session?.host)
    }

    func executeWaitAction(milliseconds ms: Int, session: LiveSession?, surfaceLabel: String) -> LiveActionReceipt {
        if ms > 0 {
            Thread.sleep(forTimeInterval: Double(min(ms, 30_000)) / 1000.0)
        }
        return LiveActionReceipt(
            ok: true,
            platform: platform,
            sessionId: session?.sessionId,
            action: "wait",
            detail: "Waited \(ms)ms on \(surfaceLabel).",
            commands: []
        )
    }
}
