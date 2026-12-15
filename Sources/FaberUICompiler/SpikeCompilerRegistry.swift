import FaberSpecRegistry
import FaberTokens
import Foundation

/// Central registry dispatching `FaberUIDocument` compilation to registered zero-runtime platform backends.
public struct SpikeCompilerRegistry: Sendable {
    private let emitters: [PlatformID: any SpikeEmitter]

    /// Creates a registry with the provided platform backends.
    public init(emitters: [any SpikeEmitter]) {
        var map: [PlatformID: any SpikeEmitter] = [:]
        for emitter in emitters {
            map[emitter.platform] = emitter
        }
        self.emitters = map
    }

    /// Default registry configured with all 7 zero-runtime native platform backends.
    public static let `default` = SpikeCompilerRegistry(emitters: [
        MacOSBackend(),
        IOSBackend(),
        AndroidBackend(),
        LinuxBackend(),
        WindowsBackend(),
        HarmonyOSBackend(),
        WebBackend(),
    ])

    /// All platforms currently registered in this compiler registry.
    public var registeredPlatforms: [PlatformID] {
        emitters.keys.sorted { $0.rawValue < $1.rawValue }
    }

    /// Returns the registered emitter for `platform`, if any.
    public func emitter(for platform: PlatformID) -> (any SpikeEmitter)? {
        emitters[platform]
    }

    /// Compiles a single platform target. Enforces `utility.menu-bar` returning explicit `.unsupported` on non-macOS targets.
    public func compile(
        document: FaberUIDocument,
        tokens: ResolvedTokenSet,
        rawTokensJSON: String,
        target: PlatformID
    ) throws -> SpikeCompilationResult {
        if !document.archetype.isSupported(on: target) {
            return .unsupported(
                platform: target,
                archetype: document.archetype,
                reason: "UNSUPPORTED: Archetype '\(document.archetype.rawValue)' is macOS-only and unsupported on '\(target.rawValue)'."
            )
        }
        guard let backend = emitters[target] else {
            return .unsupported(
                platform: target,
                archetype: document.archetype,
                reason: "UNSUPPORTED: No spike backend registered for platform '\(target.rawValue)'."
            )
        }
        return try backend.emit(document: document, tokens: tokens, rawTokensJSON: rawTokensJSON)
    }

    /// Compiles across `targets` (defaults to `document.targets`) in deterministic platform order.
    public func compileAll(
        document: FaberUIDocument,
        tokens: ResolvedTokenSet,
        rawTokensJSON: String,
        targets: [PlatformID]? = nil
    ) throws -> [PlatformID: SpikeCompilationResult] {
        let requested = (targets ?? document.targets).sorted { $0.rawValue < $1.rawValue }
        var results: [PlatformID: SpikeCompilationResult] = [:]
        for target in requested {
            results[target] = try compile(
                document: document,
                tokens: tokens,
                rawTokensJSON: rawTokensJSON,
                target: target
            )
        }
        return results
    }
}
