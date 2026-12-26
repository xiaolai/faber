import FaberProtocol
import Foundation

/// Narrow read-only fallback contract allowing `FaberApp`'s `UniversalReviewView`
/// to query local SQLite projections, bundled blades, and CAS artifact bytes when
/// `faberd` is offline — without importing `FaberDaemonCore` or `FaberRuntime`.
public protocol FaberReviewFallbackProviding: Sendable {
    func reviewV2ReadOnly(_ request: ReviewV2Request) async throws -> ReviewV2Receipt
    func loadLocalBlades(projectRoot: String?) async -> [BladeManifestV1]
    func fetchArtifactData(digest: String) async throws -> Data?
    var defaultSourcePathsStoreURL: URL { get }
}

/// Narrow GUI error mirroring seam decoupling `FaberApp` from `LiveWallStateStore`.
public protocol FaberGUIErrorMirroring: Sendable {
    func mirrorGUIError(action: String, message: String?)
}

/// Narrow daemon update coordination seam decoupling `FaberUpdateController` from `FaberDaemonCore`.
public protocol FaberDaemonUpdateProviding: Sendable {
    var standardDaemonDirectory: URL { get }
    func activeUpdateBlocker() async -> String?
}
