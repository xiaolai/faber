import FaberProtocol
import Foundation

/// Narrow read-only fallback contract allowing `FaberApp`'s `UniversalReviewView`
/// to query local SQLite projections, bundled blades, and CAS artifact bytes when
/// `faberd` is offline — without importing `FaberDaemonCore` or `FaberRuntime`.
public protocol FaberReviewFallbackProviding: Sendable {
    func reviewV2ReadOnly(_ request: ReviewV2Request) async throws -> ReviewV2Receipt
    func loadLocalBlades(projectRoot: String?) async -> [BladeManifestV1]
    func fetchArtifactData(digest: String) async throws -> Data?
    func loadSourcePaths() -> [String: String]
    func persistSourcePath(outputId: String, path: String) throws -> [String: String]
    func verifyLocalSourcePath(
        outputId: String,
        sourceDigest: String,
        sourceBytes: Int,
        isBundle: Bool,
        candidatePath: String?
    ) -> String?
    var defaultSourcePathsStoreURL: URL { get }
}

public extension FaberReviewFallbackProviding {
    func loadSourcePaths() -> [String: String] { [:] }
    func persistSourcePath(outputId: String, path: String) throws -> [String: String] { [outputId: path] }
    func verifyLocalSourcePath(
        outputId: String,
        sourceDigest: String,
        sourceBytes: Int,
        isBundle: Bool,
        candidatePath: String?
    ) -> String? { nil }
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
