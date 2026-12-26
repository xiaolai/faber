import FaberDaemonCore
import FaberPluginHostUI
import FaberProtocol
import FaberRuntime
import Foundation

/// Live host-side implementation of `FaberReviewFallbackProviding` delegating read-only
/// projections and verified CAS blob reads cleanly through `ReviewV2Engine`.
public struct LocalReviewV2FallbackProvider: FaberReviewFallbackProviding {
    public init() {}

    public var defaultSourcePathsStoreURL: URL {
        FaberRuntimeProfile.current.dataDir.appendingPathComponent("review-source-paths.json", isDirectory: false)
    }

    public func loadLocalBlades(projectRoot: String?) async -> [BladeManifestV1] {
        await Task.detached(priority: .userInitiated) {
            BladeRegistry().discover(projectRoot: projectRoot.map { URL(fileURLWithPath: $0) }).map(\.manifest)
        }.value
    }

    public func reviewV2ReadOnly(_ request: ReviewV2Request) async throws -> ReviewV2Receipt {
        let paths = DaemonPaths.standard
        return try await Task.detached(priority: .userInitiated) {
            try ReviewV2Engine.runReadOnlyProjection(request, paths: paths)
        }.value
    }

    public func fetchArtifactData(digest: String) async throws -> Data? {
        guard digest.wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
        let paths = DaemonPaths.standard
        return await Task.detached(priority: .userInitiated) {
            ReviewV2Engine.readArtifactBlob(digest: digest, paths: paths)
        }.value
    }
}

/// Live host-side GUI error mirror bridging `FaberApp` into `LiveWallStateStore`.
public struct LocalGUIErrorMirror: FaberGUIErrorMirroring {
    private let store: LiveWallStateStore?

    public init(store: LiveWallStateStore? = LiveWallStateStore.defaultForGUIErrorMirror()) {
        self.store = store
    }

    public func mirrorGUIError(action: String, message: String?) {
        store?.mirrorGUIError(action: action, message: message)
    }
}

/// Live host-side daemon update safety & path provider decoupling `FaberUpdateController`.
public struct LocalDaemonUpdateProvider: FaberDaemonUpdateProviding {
    public init() {}

    public var standardDaemonDirectory: URL {
        DaemonPaths.standard.directory
    }

    public func activeUpdateBlocker() async -> String? {
        await DaemonUpdateSafety.blocker()
    }
}

/// Factory namespace exported by `FaberPluginUICraft` strictly to `FaberPluginBootstrap`.
public enum FaberReviewV2HostServices {
    public static func makeFallbackProvider() -> any FaberReviewFallbackProviding {
        LocalReviewV2FallbackProvider()
    }

    public static func makeErrorMirror() -> any FaberGUIErrorMirroring {
        LocalGUIErrorMirror()
    }

    public static func makeDaemonUpdateProvider() -> any FaberDaemonUpdateProviding {
        LocalDaemonUpdateProvider()
    }
}
