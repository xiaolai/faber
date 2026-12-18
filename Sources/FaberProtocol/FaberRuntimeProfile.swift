import Foundation

/// Single immutable runtime profile distinguishing Stable (`faber`, `~/.faber`, `review.faber.daemon`)
/// from Dev (`faber-dev`, `~/.faber-dev`, `review.faber.dev.daemon`) per Decision #279.
public struct FaberRuntimeProfile: Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
        case stable
        case dev
    }

    public static let stable = FaberRuntimeProfile(kind: .stable)
    public static let dev = FaberRuntimeProfile(kind: .dev)

    public static var compileTimeIsDev: Bool {
        #if FABER_DEV
        true
        #else
        false
        #endif
    }

    private static let cachedCurrent: FaberRuntimeProfile = resolve()

    /// Task-local override for isolated unit testing without mutating process-wide state.
    @TaskLocal public static var currentOverride: FaberRuntimeProfile?

    /// Process-wide resolved runtime profile (or active task-local override in tests).
    public static var current: FaberRuntimeProfile {
        currentOverride ?? cachedCurrent
    }

    public let kind: Kind

    public init(kind: Kind) {
        self.kind = kind
    }

    /// Pure, deterministic profile resolver.
    /// Precedence:
    /// 1. Compile-time `#if FABER_DEV` → `.dev`
    /// 2. `argv[0]` basename ends with `"-dev"` OR `bundleIdentifier == "review.faber.app.dev"` → `.dev`
    /// 3. `environment["FABER_PROFILE"]` trimmed/lowercased == `"dev"` → `.dev`
    /// 4. Default → `.stable`
    public static func resolve(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        compileTimeDev: Bool = FaberRuntimeProfile.compileTimeIsDev
    ) -> FaberRuntimeProfile {
        if compileTimeDev {
            return .dev
        }
        if let argv0 = arguments.first, !argv0.isEmpty {
            let basename = URL(fileURLWithPath: argv0).lastPathComponent
            if basename.hasSuffix("-dev") {
                return .dev
            }
        }
        if bundleIdentifier == FaberRuntimeProfile.dev.bundleIdentifier {
            return .dev
        }
        if let raw = environment["FABER_PROFILE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
           raw == Kind.dev.rawValue {
            return .dev
        }
        return .stable
    }

    public var isDev: Bool { kind == .dev }

    public var appName: String {
        isDev ? "Faber Dev" : "Faber"
    }

    public var appBundleName: String {
        isDev ? "Faber Dev.app" : "Faber.app"
    }

    public var bundleIdentifier: String {
        isDev ? "review.faber.app.dev" : "review.faber.app"
    }

    public var daemonLabel: String {
        isDev ? "review.faber.dev.daemon" : "review.faber.daemon"
    }

    public var radarLabel: String? {
        isDev ? nil : "review.faber.radar"
    }

    public var legacyDaemonLabels: [String] {
        isDev ? [] : ["com.lixiaolai.faber.daemon"]
    }

    public var dataDirName: String {
        isDev ? ".faber-dev" : ".faber"
    }

    public var dataDir: URL {
        dataDir()
    }

    public func dataDir(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let env = environment["FABER_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return URL(fileURLWithPath: env).standardizedFileURL
        }
        return homeDirectory
            .appendingPathComponent(dataDirName, isDirectory: true)
            .standardizedFileURL
    }

    /// Read-only shared golden VM images / ISOs directory (`~/.faber/vms`, or `$FABER_VM_ROOT`).
    public var sharedGoldenVMRootDir: URL {
        sharedGoldenVMRootDir()
    }

    public func sharedGoldenVMRootDir(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let env = environment["FABER_VM_ROOT"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return URL(fileURLWithPath: env).standardizedFileURL
        }
        return homeDirectory
            .appendingPathComponent(".faber/vms", isDirectory: true)
            .standardizedFileURL
    }

    public var sessionPrefix: String {
        isDev ? "dev-" : ""
    }

    public var vmNamePrefix: String {
        isDev ? "dev-" : ""
    }

    public var cliName: String {
        isDev ? "faber-dev" : "faber"
    }

    public var daemonName: String {
        isDev ? "faberd-dev" : "faberd"
    }

    public var shareDirName: String {
        isDev ? "faber-dev" : "faber"
    }

    public var userDefaultsSuiteName: String? {
        isDev ? bundleIdentifier : nil
    }

    public var selfUpdateEnabled: Bool {
        !isDev
    }
}
