import FaberSpecRegistry
import FaberConformance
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
        case .desktop: (1440, 900)
        }
    }

    /// Android `cmd device_state state <id>` numeric state identifier.
    public var androidDeviceStateID: Int? {
        switch self {
        case .phone, .folded: 0
        case .halfOpen: 1
        case .unfolded: 2
        case .tablet, .desktop: nil
        }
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
