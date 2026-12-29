import CryptoKit
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

/// Universal Artifact Reviewer v2 Engine (`review.v2`):
/// - Runs strictly additive `review_v2_*` SQLite tables via Rust `faber_review_v2_sql`.
/// - Enforces `INV_ZERO_SILENT_MUTATION` via Rust `faber_review_v2_patch_route`.
/// - Enforces `INV_ANCHOR_NO_PHANTOM_SIGNOFF` & 8-scheme rational Anchor validation via Rust `faber_anchor_validate_v2`.
/// - Enforces Rattle T2-4 admission (`faber_t2_admission_eval_v1`) and T2-3 CAS/seal authority (`faber_t2_authority_eval_v1`).
/// - Dispatches all 8 built-in + trusted custom blades out-of-process via `BladeRegistry`.
/// - Routes `promoteScar` to `conformance/hig_flywheel.py` (`project_rule` vs `spec_rule`).
public struct ReviewV2Engine: Sendable {
    public let ledger: SQLiteLedger
    public let artifacts: ArtifactStore
    public let registry: BladeRegistry

    public init(ledger: SQLiteLedger, artifacts: ArtifactStore, registry: BladeRegistry = BladeRegistry()) {
        self.ledger = ledger
        self.artifacts = artifacts
        self.registry = registry
    }

    /// Runs a strictly read-only `review.v2` projection over `faberd`'s authoritative database
    /// without exposing `SQLiteLedger` directly to GUI plugin targets.
    public static func runReadOnlyProjection(
        _ request: ReviewV2Request,
        paths: DaemonPaths = .standard
    ) throws -> ReviewV2Receipt {
        guard request.op.isReadOnly else {
            return .failure("daemonRequired", "Start faberd to mutate review artifacts.")
        }
        guard FileManager.default.fileExists(atPath: paths.databaseURL.path) else {
            switch request.op {
            case .list:
                return ReviewV2Receipt(packets: [])
            case .attention:
                return ReviewV2Receipt(attention: ReviewAttentionQueueV2(
                    totalPackets: 0,
                    attentionCount: 0,
                    blockingTotal: 0,
                    openIssuesTotal: 0,
                    items: []
                ))
            case .trace:
                return .failure("notFound", "No review database found. Start faberd first.")
            default:
                return .failure("gap", "No review database found. Start faberd first.")
            }
        }
        let ledger = try SQLiteLedger(url: paths.databaseURL, readOnly: true)
        let artifacts = ArtifactStore(root: paths.artifactsURL)
        return ReviewV2Engine(ledger: ledger, artifacts: artifacts).run(request)
    }

    /// Reads and verifies a CAS artifact blob by 64-char SHA-256 hex digest with a hard byte cap.
    public static func readArtifactBlob(
        digest: String,
        paths: DaemonPaths = .standard,
        maxBytes: Int = 10 * 1024 * 1024
    ) -> Data? {
        guard digest.wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
        let store = ArtifactStore(root: paths.artifactsURL)
        return try? store.read(digest, maxBytes: maxBytes)
    }

    static func tallyCheckCounts(
        findings: [ReviewFindingV2],
        claimedBlocking: Int?,
        claimedAdvisory: Int?
    ) -> (blocking: Int, advisory: Int) {
        let foundBlocking = findings.filter { $0.severity.lowercased() == "blocking" }.count
        let foundAdvisory = findings.filter { $0.severity.lowercased() != "blocking" }.count
        let blocking = max(max(0, claimedBlocking ?? 0), foundBlocking)
        let advisory = max(max(0, claimedAdvisory ?? 0), foundAdvisory)
        return (blocking, advisory)
    }

    func sql(_ id: UInt32) throws -> String {
        guard let ptr = faber_review_v2_sql(id) else {
            throw SQLiteLedger.Failure.corruptRecord
        }
        return String(cString: ptr)
    }

    public func ensureSchema() throws {
        try ledger.reviewTransaction {
            for id: UInt32 in 1...7 {
                try ledger.query(sql(id))
            }
        }
    }

    public func run(_ request: ReviewV2Request) -> ReviewV2Receipt {
        do {
            if request.op == .blades {
                let list = registry.discover(projectRoot: request.projectRoot.map { URL(fileURLWithPath: $0) }).map(\.manifest)
                return ReviewV2Receipt(blades: list)
            }
            if ledger.readOnly {
                guard request.op.isReadOnly else {
                    return .failure("daemonRequired", "faberd is not running; start faberd to mutate review state.",
                                    recovery: "Run 'faber daemon status' or launch faberd.")
                }
            } else {
                try ensureSchema()
            }
            switch request.op {
            case .blades:
                return ReviewV2Receipt(blades: [])
            case .open:
                return try openArtifact(request)
            case .list:
                return try listPackets()
            case .attention:
                return try getAttention()
            case .trace:
                return try getTrace(request)
            case .packet:
                return try getPacket(request)
            case .context:
                return try getContext(request)
            case .mark:
                return try markAnchor(request)
            case .approve, .requestChanges, .prefer:
                return try recordDecision(request)
            case .patch, .patchPreview:
                return try runPatch(request)
            case .promoteScar:
                return try promoteScar(request)
            }
        } catch let failure as ReviewV2Failure {
            return failure.receipt
        } catch {
            return .failure("failed", error.localizedDescription)
        }
    }

    struct ReviewV2Failure: Error, LocalizedError {
        let receipt: ReviewV2Receipt

        var errorDescription: String? { receipt.message }
    }

    struct PatchTarget {
        let liveDigest: String
        let baseDigest: String
        let bundleDigest: String?
    }

}

/// Authoritative `faberd`-owned store for `review-source-paths.json` (`outputId -> absolute source path`).
/// Supports seamless read-fallback migration from legacy local files.
public enum ReviewV2SourcePathsStore {
    public static func storeURL(for paths: DaemonPaths = .standard) -> URL {
        paths.rootURL.appendingPathComponent("review-source-paths.json", isDirectory: false).standardizedFileURL
    }

    public static func load(from url: URL) -> [String: String] {
        let store = AtomicLockedJSONStore<[String: String]>(
            fileURL: url,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
        return (try? store.withLock(exclusive: false) {
            guard let data = try store.readDataUnlocked() else { return [:] }
            return try JSONDecoder().decode([String: String].self, from: data)
        }) ?? [:]
    }

    public static func load(paths: DaemonPaths = .standard) -> [String: String] {
        let primary = storeURL(for: paths)
        let current = load(from: primary)
        if !current.isEmpty || FileManager.default.fileExists(atPath: primary.path) {
            return current
        }
        let legacy = FaberRuntimeProfile.current.dataDir.appendingPathComponent("review-source-paths.json", isDirectory: false).standardizedFileURL
        guard legacy != primary else { return current }
        return load(from: legacy)
    }

    @discardableResult
    public static func persist(outputId: String, path: String, at url: URL) throws -> [String: String] {
        let store = AtomicLockedJSONStore<[String: String]>(
            fileURL: url,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
        return try store.withLock(exclusive: true) {
            var current: [String: String]
            if let data = try store.readDataUnlocked() {
                current = try JSONDecoder().decode([String: String].self, from: data)
            } else {
                current = [:]
            }
            current[outputId] = path
            try store.writeUnlocked(current)
            return current
        }
    }

    @discardableResult
    public static func persist(outputId: String, path: String, paths: DaemonPaths = .standard) throws -> [String: String] {
        try persist(outputId: outputId, path: path, at: storeURL(for: paths))
    }
}

public extension ReviewV2Engine {
    /// Verifies a local source path or bundle directory digest against the recorded packet SHA-256.
    /// Moves `CryptoKit` / `ReviewBundleManifestDigest` verification out of SwiftUI view models.
    static func verifyLocalSourcePath(
        outputId: String,
        sourceDigest: String,
        sourceBytes: Int,
        isBundle: Bool,
        candidatePath: String? = nil,
        paths: DaemonPaths = .standard,
        sourcePathsStoreURL: URL? = nil
    ) -> String? {
        guard sourceDigest.wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
        let candidate: String?
        if let explicit = candidatePath?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            candidate = explicit
        } else {
            let map = sourcePathsStoreURL.map { ReviewV2SourcePathsStore.load(from: $0) } ?? ReviewV2SourcePathsStore.load(paths: paths)
            candidate = map[outputId]
        }
        guard let candidate else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir) else { return nil }
        guard isDir.boolValue == isBundle else { return nil }
        let url = URL(fileURLWithPath: candidate)
        if isDir.boolValue {
            guard let computed = ReviewBundleManifestDigest.compute(
                directoryURL: url,
                maxTotalBytes: UInt64(max(sourceBytes, 0))
            ) else { return nil }
            return computed.digest == sourceDigest ? candidate : nil
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: candidate),
              let size = (attrs[.size] as? NSNumber)?.uint64Value,
              size == UInt64(max(sourceBytes, 0)),
              let data = try? Data(contentsOf: url) else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest == sourceDigest ? candidate : nil
    }
}
