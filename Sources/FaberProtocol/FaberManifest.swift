import Foundation
#if FABER_RUST_CORE
import FaberRust
#endif

/// An optional desktop profile within the Linux platform.
public enum LinuxDesktop: String, Codable, CaseIterable, Sendable {
    case gnome, kde

    public var defaultDevice: String { "\(FaberRuntimeProfile.current.vmNamePrefix)faber-linux-\(rawValue)" }
    public var title: String {
        switch self {
        case .gnome: "GNOME"
        case .kde: "KDE Plasma"
        }
    }
    public var toolkit: String {
        switch self {
        case .gnome: "gtk4"
        case .kde: "kirigami"
        }
    }
}

/// The v1 project harness. Commands describe argument vectors only. Parsing a
/// project never runs a build, resolves a host, or launches an app.
public struct FaberManifest: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let defaultRelativePath = "faber.yaml"
    public static let legacyRelativePath = "contracts/faber.routes.json"

    public let version: Int
    public let project: Project
    public let platforms: PlatformEras?
    public let tokenPrefixes: [String]?
    public let exclude: [String]?
    public let tokenFiles: [String]?
    public let targets: [String: Target]
    public let fixtures: [String: [String: Fixture]]
    public let routes: [String: Route]
    public let flows: [String: [FlowStep]]
    public let matrix: [String: Scenario]
    public let diff: Diff?

    enum CodingKeys: String, CodingKey {
        case version, project, platforms
        case tokenPrefixes = "token_prefixes"
        case exclude
        case tokenFiles = "token_files"
        case targets, fixtures, routes, flows, matrix, diff
    }

    public struct Project: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
    }

    public struct Command: Codable, Equatable, Sendable {
        public enum Location: String, Codable, Sendable { case build, target }
        public let on: Location
        public let argv: [String]
        public let cwd: String?
        public let timeoutMs: Int
    }

    public struct Target: Codable, Equatable, Sendable {
        public let platform: FaberPlatform
        public let desktop: LinuxDesktop?
        public let toolkit: String?
        /// Legacy route manifests may provide no default URL or bundle ID.
        public let app: String?
        public let sourcePaths: [String]?
        public let posture: FaberPosture?
        public let viewport: [Int]?
        public let build: Command?
        public let install: Command?
        public let launchArgs: [String]?
    }

    public struct Fixture: Codable, Equatable, Sendable {
        public let ready: String?
        public let seed: Command?
    }

    public struct Route: Codable, Equatable, Sendable {
        public let title: String
        public let targets: [String: Binding]
    }

    public struct Binding: Codable, Equatable, Sendable {
        public let open: String
        public let ready: String?
        /// A legacy fixture's query parameters and seed data are route-specific.
        public let fixtures: [String: RouteFixtureOptions]?
    }

    public struct RouteFixtureOptions: Codable, Equatable, Sendable {
        public let description: String?
        public let queryParams: [String: String]?
        public let seedData: String?
        public let theme: Theme?
    }

    public struct FlowStep: Codable, Equatable, Sendable {
        public let from: String
        public let action: FlowAction
        public let to: String
        public let expect: FlowExpectation?
    }

    public struct FlowAction: Codable, Equatable, Sendable {
        public enum Operation: String, Codable, Sendable { case tap, type, key, swipe, scroll, back, wait, posture }
        public let op: Operation
        public let target: String?
        public let x: Double?
        public let y: Double?
        public let endX: Double?
        public let endY: Double?
        public let text: String?
        public let key: String?
        public let posture: FaberPosture?
        public let durationMs: Int?
        public let delta: [Double]?
    }

    public struct FlowExpectation: Codable, Equatable, Sendable {
        public let route: String?
        public let assertions: [String]?
    }

    public enum Theme: String, Codable, Sendable { case light, dark }
    public enum Contrast: String, Codable, Sendable { case normal, increased, high }

    public struct Scenario: Codable, Equatable, Sendable {
        public let target: String
        public let route: String
        public let fixture: String?
        public let theme: Theme?
        public let contrast: Contrast?
        public let locale: String?
        public let textScale: Double?
    }

    public struct Diff: Codable, Equatable, Sendable {
        public let ignoreRegions: [IgnoreRegion]
    }

    public struct IgnoreRegion: Codable, Equatable, Sendable {
        public let target: String
        public let route: String
        /// Normalized x, y, width, height within a single frame.
        public let rect: [Double]
        public let reason: String
    }

    public static func parse(yaml: String) throws -> Self {
        let data = try JSONEncoder().encode(YAMLParser.parse(yaml))
        return try JSONDecoder().decode(Self.self, from: data)
    }

    public static func load(from url: URL) throws -> Self {
        if url.lastPathComponent == "faber.routes.json" {
            return try Self(legacyJSON: Data(contentsOf: url))
        }
        return try parse(yaml: String(contentsOf: url, encoding: .utf8))
    }

    /// Only absence selects the legacy contract. A present, invalid or unreadable
    /// faber.yaml must surface its own error instead of running another project.
    public static func load(fromRepo root: URL) throws -> Self {
        do {
            return try load(from: root.appendingPathComponent(defaultRelativePath))
        } catch CocoaError.fileReadNoSuchFile {
            return try load(from: root.appendingPathComponent(legacyRelativePath))
        }
    }
}

public struct ManifestError: LocalizedError, Equatable, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
}

extension FaberManifest {
    public init(from decoder: Decoder) throws {
        let fields = try decoder.strictFields(CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        project = try fields.decode(Project.self, forKey: .project)
        platforms = try fields.decodeIfPresent(PlatformEras.self, forKey: .platforms)
        tokenPrefixes = try fields.decodeIfPresent([String].self, forKey: .tokenPrefixes)
        exclude = try fields.decodeIfPresent([String].self, forKey: .exclude)
        tokenFiles = try fields.decodeIfPresent([String].self, forKey: .tokenFiles)
        targets = try fields.decode([String: Target].self, forKey: .targets)
        fixtures = try fields.decodeIfPresent([String: [String: Fixture]].self, forKey: .fixtures) ?? [:]
        routes = try fields.decodeIfPresent([String: Route].self, forKey: .routes) ?? [:]
        flows = try fields.decodeIfPresent([String: [FlowStep]].self, forKey: .flows) ?? [:]
        matrix = try fields.decodeIfPresent([String: Scenario].self, forKey: .matrix) ?? [:]
        diff = try fields.decodeIfPresent(Diff.self, forKey: .diff)
        try validate()
    }

    /// Referential and geometric constraints that JSON Schema cannot express.
    func validate() throws {
        #if FABER_RUST_CORE
        // Codable supplies defaults and wire types. Normalize identifiers using
        // the same canonical equivalence as Swift dictionary lookup.
        let data = try JSONEncoder().encode(self)
        let canonical = String(decoding: data, as: UTF8.self).precomposedStringWithCanonicalMapping
        var message = "Invalid manifest"
        let valid = canonical.utf8CString.withUnsafeBufferPointer { bytes in
            withUnsafeMutablePointer(to: &message) { output in
                faber_project_validate_v1(UnsafeRawPointer(bytes.baseAddress!).assumingMemoryBound(to: UInt8.self),
                                          bytes.count - 1, output) { ctx, _, _, _, ptr, count, _, _ in
                    ctx!.assumingMemoryBound(to: String.self).pointee =
                        String(decoding: UnsafeBufferPointer(start: ptr, count: count), as: UTF8.self)
                }
            }
        }
        guard valid == 1 else { throw ManifestError(message) }
        #else
        guard version == Self.currentVersion else { throw ManifestError("Unsupported faber.yaml version \(version)") }
        guard !project.id.isBlank, !project.name.isBlank else { throw ManifestError("A project needs an id and name") }
        guard tokenPrefixes?.contains(where: \.isBlank) != true else {
            throw ManifestError("token_prefixes entries must be non-blank")
        }
        guard exclude?.contains(where: \.isBlank) != true else {
            throw ManifestError("exclude entries must be non-blank")
        }
        guard tokenFiles?.contains(where: \.isBlank) != true else {
            throw ManifestError("token_files entries must be non-blank")
        }
        guard !targets.isEmpty else { throw ManifestError("At least one target is required") }
        for (id, target) in targets {
            guard !id.isBlank, id != "title", target.app?.isBlank != true,
                  target.sourcePaths?.contains(where: \.isBlank) != true else {
                throw ManifestError("Invalid id, app or source path in targets.\(id)")
            }
            guard ProjectTargetPolicy(platform: target.platform, posture: target.posture).validPosture else {
                throw ManifestError("Invalid posture for targets.\(id)")
            }
            if let size = target.viewport, size.count != 2 || !size.allSatisfy({ (1...65535).contains($0) }) {
                throw ManifestError("targets.\(id).viewport must contain two dimensions in 1...65535")
            }
        }
        for (id, bindings) in fixtures {
            guard !id.isBlank, !bindings.isEmpty, bindings.allSatisfy({ targets[$0.key] != nil && $0.value.ready?.isBlank != true }) else {
                throw ManifestError("Invalid target or ready marker in fixtures.\(id)")
            }
        }
        for (id, route) in routes {
            guard !id.isBlank, !route.title.isBlank, !route.targets.isEmpty else { throw ManifestError("Invalid route \(id)") }
            for (target, binding) in route.targets {
                guard targets[target] != nil, !binding.open.isBlank, binding.ready?.isBlank != true,
                      binding.fixtures?.keys.allSatisfy({ fixtures[$0]?[target] != nil }) != false else {
                    throw ManifestError("Invalid binding in routes.\(id).\(target)")
                }
            }
        }
        for (id, steps) in flows {
            guard !id.isBlank, !steps.isEmpty else { throw ManifestError("Empty flow or id in flows.\(id)") }
            // A step can observe a route that has no direct open binding.
            for step in steps {
                guard !step.from.isBlank, !step.to.isBlank, step.expect?.route?.isBlank != true,
                      (step.action.durationMs ?? 0) >= 0 else { throw ManifestError("Invalid step in flows.\(id)") }
                let action = step.action
                switch action.op {
                case .tap where action.target?.isBlank != false && (action.x == nil || action.y == nil),
                     .scroll where action.delta?.count != 2,
                     .type where action.text?.isEmpty != false,
                     .key where action.key?.isBlank != false,
                     .posture where action.posture == nil,
                     .swipe where [action.x, action.y, action.endX, action.endY].contains(nil):
                    throw ManifestError("Missing \(action.op.rawValue) argument in flows.\(id)")
                default: break
                }
            }
        }
        for (id, cell) in matrix {
            guard !id.isBlank, targets[cell.target] != nil, routes[cell.route]?.targets[cell.target] != nil,
                  (cell.textScale ?? 1) > 0, cell.locale?.isBlank != true,
                  cell.fixture.map({ fixtures[$0]?[cell.target] != nil }) != false else {
                throw ManifestError("Invalid target, route, fixture, scale or locale in matrix.\(id)")
            }
        }
        for region in diff?.ignoreRegions ?? [] {
            let r = region.rect
            guard targets[region.target] != nil, routes[region.route]?.targets[region.target] != nil, !region.reason.isBlank,
                  r.count == 4, r[0] >= 0, r[1] >= 0, r[2] > 0, r[3] > 0, r[0] + r[2] <= 1, r[1] + r[3] <= 1 else {
                throw ManifestError("Invalid binding or normalized rectangle in diff.ignoreRegions for \(region.route)")
            }
        }
        #endif
    }
}

private extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension FaberManifest.Project {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
    }
}

extension FaberManifest.Command {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        on = try c.decode(Location.self, forKey: .on)
        argv = try c.decode([String].self, forKey: .argv)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        timeoutMs = try c.decode(Int.self, forKey: .timeoutMs)
        guard argv.first?.isBlank == false, !argv.contains(where: { $0.contains("\0") }),
              cwd?.isBlank != true, timeoutMs > 0 else {
            throw ManifestError("Commands need a nonempty executable, valid arguments and positive timeoutMs")
        }
    }
}

extension FaberManifest.Target {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        platform = try c.decode(FaberPlatform.self, forKey: .platform)
        desktop = try c.decodeIfPresent(LinuxDesktop.self, forKey: .desktop)
        toolkit = try c.decodeIfPresent(String.self, forKey: .toolkit)
        guard platform == .linux || (desktop == nil && toolkit == nil) else {
            throw ManifestError("Only Linux targets can declare desktop or toolkit")
        }
        guard toolkit == nil || desktop?.toolkit == toolkit else {
            throw ManifestError("Linux toolkit requires a matching desktop (gnome/gtk4 or kde/kirigami)")
        }
        app = try c.decodeIfPresent(String.self, forKey: .app)
        sourcePaths = try c.decodeIfPresent([String].self, forKey: .sourcePaths)
        posture = try c.decodeIfPresent(FaberPosture.self, forKey: .posture)
        viewport = try c.decodeIfPresent([Int].self, forKey: .viewport)
        build = try c.decodeIfPresent(FaberManifest.Command.self, forKey: .build)
        install = try c.decodeIfPresent(FaberManifest.Command.self, forKey: .install)
        launchArgs = try c.decodeIfPresent([String].self, forKey: .launchArgs)
    }
}

extension FaberManifest.Fixture {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        ready = try c.decodeIfPresent(String.self, forKey: .ready)
        seed = try c.decodeIfPresent(FaberManifest.Command.self, forKey: .seed)
    }
}

extension FaberManifest.Route {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: ProtocolField.self)
        title = try c.decode(String.self, forKey: ProtocolField(stringValue: "title"))
        var bindings = [String: FaberManifest.Binding]()
        for key in c.allKeys where key.stringValue != "title" {
            bindings[key.stringValue] = try c.decode(FaberManifest.Binding.self, forKey: key)
        }
        targets = bindings
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: ProtocolField.self)
        try c.encode(title, forKey: ProtocolField(stringValue: "title"))
        for (id, binding) in targets { try c.encode(binding, forKey: ProtocolField(stringValue: id)) }
    }
}

extension FaberManifest.Binding {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        open = try c.decode(String.self, forKey: .open)
        ready = try c.decodeIfPresent(String.self, forKey: .ready)
        fixtures = try c.decodeIfPresent([String: FaberManifest.RouteFixtureOptions].self, forKey: .fixtures)
    }
}

extension FaberManifest.RouteFixtureOptions {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        queryParams = try c.decodeIfPresent([String: String].self, forKey: .queryParams)
        seedData = try c.decodeIfPresent(String.self, forKey: .seedData)
        theme = try c.decodeIfPresent(FaberManifest.Theme.self, forKey: .theme)
    }
}

extension FaberManifest.FlowStep {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        from = try c.decode(String.self, forKey: .from)
        action = try c.decode(FaberManifest.FlowAction.self, forKey: .action)
        to = try c.decode(String.self, forKey: .to)
        expect = try c.decodeIfPresent(FaberManifest.FlowExpectation.self, forKey: .expect)
    }
}

extension FaberManifest.FlowAction {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        op = try c.decode(Operation.self, forKey: .op)
        target = try c.decodeIfPresent(String.self, forKey: .target)
        x = try c.decodeIfPresent(Double.self, forKey: .x)
        y = try c.decodeIfPresent(Double.self, forKey: .y)
        endX = try c.decodeIfPresent(Double.self, forKey: .endX)
        endY = try c.decodeIfPresent(Double.self, forKey: .endY)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        posture = try c.decodeIfPresent(FaberPosture.self, forKey: .posture)
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
        delta = try c.decodeIfPresent([Double].self, forKey: .delta)
    }
}

extension FaberManifest.FlowExpectation {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        route = try c.decodeIfPresent(String.self, forKey: .route)
        assertions = try c.decodeIfPresent([String].self, forKey: .assertions)
    }
}

extension FaberManifest.Scenario {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        target = try c.decode(String.self, forKey: .target)
        route = try c.decode(String.self, forKey: .route)
        fixture = try c.decodeIfPresent(String.self, forKey: .fixture)
        theme = try c.decodeIfPresent(FaberManifest.Theme.self, forKey: .theme)
        contrast = try c.decodeIfPresent(FaberManifest.Contrast.self, forKey: .contrast)
        locale = try c.decodeIfPresent(String.self, forKey: .locale)
        textScale = try c.decodeIfPresent(Double.self, forKey: .textScale)
    }
}

extension FaberManifest.Diff {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        ignoreRegions = try c.decode([FaberManifest.IgnoreRegion].self, forKey: .ignoreRegions)
    }
}

extension FaberManifest.IgnoreRegion {
    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        target = try c.decode(String.self, forKey: .target)
        route = try c.decode(String.self, forKey: .route)
        rect = try c.decode([Double].self, forKey: .rect)
        reason = try c.decode(String.self, forKey: .reason)
    }
}
