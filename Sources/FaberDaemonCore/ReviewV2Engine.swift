import CryptoKit
import Darwin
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
/// Enforces validation, size/entry caps, and same-profile legacy migration seeding at the store boundary.
public enum ReviewV2SourcePathsStore {
    public static let maxOutputIdBytes = 256
    public static let maxPathBytes = 4096
    public static let maxEntries = 1024
    public static let maxStoreBytes = 2 * 1024 * 1024

    public static func storeURL(for paths: DaemonPaths = .standard) -> URL {
        paths.rootURL.appendingPathComponent("review-source-paths.json", isDirectory: false).standardizedFileURL
    }

    public static func legacyStoreURLIfSameProfile(paths: DaemonPaths = .standard) -> URL? {
        let primaryRoot = paths.rootURL.standardizedFileURL
        let activeProfileRoot = FaberEnvironment.current.dataDir.standardizedFileURL
        guard primaryRoot == activeProfileRoot else { return nil }
        let legacy = FaberRuntimeProfile.current.dataDir
            .appendingPathComponent("review-source-paths.json", isDirectory: false)
            .standardizedFileURL
        let primary = storeURL(for: paths)
        return legacy != primary ? legacy : nil
    }

    public static func validatePath(_ rawPath: String) throws -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= maxPathBytes,
              trimmed.hasPrefix("/"),
              !trimmed.utf8.contains(0),
              !trimmed.split(separator: "/").contains("..") else {
            throw AtomicStoreError.unsafePath("Invalid source path (must be absolute, <= \(maxPathBytes) bytes, no NUL or '..').")
        }
        return trimmed
    }

    public static func validateEntry(outputId: String, path: String) throws -> (outputId: String, path: String) {
        let trimmedId = outputId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty,
              trimmedId.utf8.count <= maxOutputIdBytes,
              !trimmedId.utf8.contains(0) else {
            throw AtomicStoreError.unsafePath("Invalid outputId (must be non-empty, <= \(maxOutputIdBytes) bytes, no NUL).")
        }
        let validatedPath = try validatePath(path)
        return (trimmedId, validatedPath)
    }

    public static func load(from url: URL) -> [String: String] {
        let store = AtomicLockedJSONStore<[String: String]>(
            fileURL: url,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
        return (try? store.withLock(exclusive: false) {
            guard let data = try store.readDataUnlocked(maxBytes: maxStoreBytes) else { return [:] }
            let decoded = try JSONDecoder().decode([String: String].self, from: data)
            guard decoded.count <= maxEntries else { return [:] }
            return decoded
        }) ?? [:]
    }

    public static func load(paths: DaemonPaths = .standard) -> [String: String] {
        let primary = storeURL(for: paths)
        if FileManager.default.fileExists(atPath: primary.path) {
            return load(from: primary)
        }
        guard let legacy = legacyStoreURLIfSameProfile(paths: paths) else {
            return [:]
        }
        return load(from: legacy)
    }

    @discardableResult
    public static func persist(
        outputId: String,
        path: String,
        at url: URL,
        legacyFallbackURL: URL? = nil
    ) throws -> [String: String] {
        let (trimmedId, trimmedPath) = try validateEntry(outputId: outputId, path: path)
        let store = AtomicLockedJSONStore<[String: String]>(
            fileURL: url,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
        return try store.withLock(exclusive: true) {
            var current: [String: String]
            if let data = try store.readDataUnlocked(maxBytes: maxStoreBytes) {
                current = try JSONDecoder().decode([String: String].self, from: data)
            } else if let legacy = legacyFallbackURL?.standardizedFileURL,
                      legacy != url.standardizedFileURL {
                // Seed from legacy profile file on first write so migrating never wipes prior entries.
                current = load(from: legacy)
            } else {
                current = [:]
            }
            if current[trimmedId] == nil && current.count >= maxEntries {
                throw AtomicStoreError.corruptState("Source paths store reached entry cap (\(maxEntries)).")
            }
            current[trimmedId] = trimmedPath
            let encoded = try store.encode(current)
            guard encoded.count <= maxStoreBytes else {
                throw AtomicStoreError.corruptState("Source paths store exceeds \(maxStoreBytes) byte limit.")
            }
            try store.writeDataUnlocked(encoded)
            return current
        }
    }

    @discardableResult
    public static func persist(outputId: String, path: String, paths: DaemonPaths = .standard) throws -> [String: String] {
        try persist(
            outputId: outputId,
            path: path,
            at: storeURL(for: paths),
            legacyFallbackURL: legacyStoreURLIfSameProfile(paths: paths)
        )
    }
}

public extension ReviewV2Engine {
    static let maxVerifyFileBytes = 10 * 1024 * 1024
    static let maxVerifyBundleBytes = 256 * 1024 * 1024

    /// Verifies a local source path or bundle directory digest against the recorded packet SHA-256.
    /// Enforces path validation, exact non-negative byte bounds, and symlink/non-regular-file rejection.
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
        let cap = isBundle ? maxVerifyBundleBytes : maxVerifyFileBytes
        guard sourceBytes >= 0, sourceBytes <= cap else { return nil }

        let rawCandidate: String?
        if let explicit = candidatePath?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            rawCandidate = explicit
        } else {
            let map = sourcePathsStoreURL.map { ReviewV2SourcePathsStore.load(from: $0) } ?? ReviewV2SourcePathsStore.load(paths: paths)
            rawCandidate = map[outputId]
        }
        guard let rawCandidate,
              let candidate = try? ReviewV2SourcePathsStore.validatePath(rawCandidate) else { return nil }

        if isBundle {
            var st = stat()
            guard lstat(candidate, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
            let url = URL(fileURLWithPath: candidate, isDirectory: true)
            guard let computed = ReviewBundleManifestDigest.compute(
                directoryURL: url,
                maxTotalBytes: UInt64(sourceBytes)
            ) else { return nil }
            return computed.digest == sourceDigest ? candidate : nil
        }

        let fd = Darwin.open(candidate, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var fst = stat()
        guard fstat(fd, &fst) == 0,
              (fst.st_mode & S_IFMT) == S_IFREG,
              fst.st_size >= 0,
              fst.st_size == off_t(sourceBytes) else { return nil }

        var hasher = SHA256()
        var totalRead = 0
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                if totalRead + n > sourceBytes { return nil }
                buf.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
                    }
                }
                totalRead += n
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard totalRead == sourceBytes else { return nil }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return digest == sourceDigest ? candidate : nil
    }
}
