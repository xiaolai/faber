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

    private func sql(_ id: UInt32) throws -> String {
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

    private struct ReviewV2Failure: Error, LocalizedError {
        let receipt: ReviewV2Receipt

        var errorDescription: String? { receipt.message }
    }

    private struct PatchTarget {
        let liveDigest: String
        let baseDigest: String
        let bundleDigest: String?
    }

    private static func resolvePatchTarget(
        url: URL,
        packet: ReviewPacketV2?,
        requestedBaseDigest: String?,
        maxBundleBytes: UInt64
    ) throws -> Result<PatchTarget, ReviewV2Failure> {
        var entryStat = stat()
        guard lstat(url.path, &entryStat) == 0 else {
            return .failure(ReviewV2Failure(receipt: .failure("gap", "Unable to inspect source at \(url.lastPathComponent).")))
        }
        let mode = entryStat.st_mode & S_IFMT
        if mode == S_IFLNK {
            return .failure(ReviewV2Failure(receipt: .failure("denied", "Refusing to patch symlink '\(url.lastPathComponent)'.")))
        }
        if mode == S_IFREG {
            if let packet, packet.derivedArtifacts.contains(where: { $0.role == "bundle_manifest" }) {
                return .failure(ReviewV2Failure(receipt: .failure("conflict", "Packet references a directory bundle; patch the bundle root rather than an individual file.")))
            }
            let maxBytes = Int(min(maxBundleBytes, UInt64(Int.max)))
            let liveBytes: Data
            do {
                (liveBytes, _) = try ArtifactStore.readRegularFile(at: url.path, maxBytes: maxBytes)
            } catch ArtifactStore.Failure.objectTooLarge {
                return .failure(ReviewV2Failure(receipt: .failure("gap", "Artifact exceeds blade maxArtifactBytes quota.")))
            } catch ArtifactStore.Failure.corruptObject {
                return .failure(ReviewV2Failure(receipt: .failure("denied", "Refusing to patch non-regular file '\(url.lastPathComponent)'.")))
            } catch let err as POSIXError where err.code == .ELOOP {
                return .failure(ReviewV2Failure(receipt: .failure("denied", "Refusing to patch symlink '\(url.lastPathComponent)'.")))
            }
            let liveDigest = ArtifactStore.sha256(liveBytes)
            return .success(PatchTarget(liveDigest: liveDigest, baseDigest: requestedBaseDigest ?? liveDigest, bundleDigest: nil))
        }
        guard mode == S_IFDIR else {
            return .failure(ReviewV2Failure(receipt: .failure("invalidRequest", "Unsupported source type for patching '\(url.lastPathComponent)'.")))
        }
        guard url.pathExtension.lowercased() == "icon" else {
            return .failure(ReviewV2Failure(receipt: .failure("invalidRequest", "Directory patching is supported only for .icon bundles.")))
        }
        guard let bundleReal = BladeMerkleDigest.realPath(of: url.path) else {
            return .failure(ReviewV2Failure(receipt: .failure("gap", "Unable to resolve .icon bundle path for '\(url.lastPathComponent)'.")))
        }
        let iconJSONURL = url.appendingPathComponent("icon.json")
        var iconStat = stat()
        guard lstat(iconJSONURL.path, &iconStat) == 0 else {
            return .failure(ReviewV2Failure(receipt: .failure("gap", "Bundle '\(url.lastPathComponent)' is missing icon.json.")))
        }
        guard (iconStat.st_mode & S_IFMT) == S_IFREG else {
            return .failure(ReviewV2Failure(receipt: .failure("denied", "Refusing to patch non-regular or symlinked icon.json inside '\(url.lastPathComponent)'.")))
        }
        let bundlePrefix = bundleReal.hasSuffix("/") ? bundleReal : bundleReal + "/"
        guard let iconReal = BladeMerkleDigest.realPath(of: iconJSONURL.path),
              iconReal.hasPrefix(bundlePrefix) else {
            return .failure(ReviewV2Failure(receipt: .failure("denied", "icon.json escapes .icon bundle root.")))
        }
        guard let liveBundle = ReviewBundleManifestDigest.compute(
            directoryURL: url,
            maxFiles: Self.maxBundleFiles,
            maxTotalBytes: maxBundleBytes
        ) else {
            return .failure(ReviewV2Failure(receipt: .failure("conflict", "Unable to verify .icon bundle manifest integrity.")))
        }
        guard let iconManifestEntry = liveBundle.manifest.files.first(where: { $0.path == "icon.json" }) else {
            return .failure(ReviewV2Failure(receipt: .failure("conflict", "Verified .icon bundle manifest is missing icon.json.")))
        }
        let bundleMatchesPacket: Bool
        if let packet {
            bundleMatchesPacket = packet.derivedArtifacts.contains(where: { $0.role == "bundle_manifest" })
                && packet.sourceRef.digest == liveBundle.digest
        } else {
            bundleMatchesPacket = true
        }
        guard bundleMatchesPacket else {
            return .failure(ReviewV2Failure(receipt: .failure("conflict", "Stale .icon bundle manifest; reload artifact before patching.")))
        }
        let fd = open(iconReal, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return .failure(ReviewV2Failure(receipt: .failure("denied", "Unable to safely open icon.json inside '\(url.lastPathComponent)'.")))
        }
        defer { close(fd) }
        var openedStat = stat()
        guard fstat(fd, &openedStat) == 0, (openedStat.st_mode & S_IFMT) == S_IFREG else {
            return .failure(ReviewV2Failure(receipt: .failure("denied", "icon.json is not a regular file.")))
        }
        let liveBytes: Data
        do {
            liveBytes = try ArtifactStore.readAll(fd: fd, maxBytes: iconManifestEntry.bytes)
        } catch {
            return .failure(ReviewV2Failure(receipt: .failure("conflict", "icon.json changed during .icon bundle verification; reload artifact before patching.")))
        }
        let iconJSONDigest = ArtifactStore.sha256(liveBytes)
        // Pin the opened icon.json bytes strictly to the verified bundle manifest snapshot (zero TOCTOU).
        guard liveBytes.count == iconManifestEntry.bytes, iconJSONDigest == iconManifestEntry.sha256 else {
            return .failure(ReviewV2Failure(receipt: .failure("conflict", "icon.json changed during .icon bundle verification; reload artifact before patching.")))
        }

        let trimmedBase = requestedBaseDigest?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let requested = trimmedBase, !requested.isEmpty {
            if requested == liveBundle.digest || requested == iconJSONDigest {
                return .success(PatchTarget(liveDigest: iconJSONDigest, baseDigest: iconJSONDigest, bundleDigest: liveBundle.digest))
            }
            return .success(PatchTarget(liveDigest: iconJSONDigest, baseDigest: requested, bundleDigest: liveBundle.digest))
        }
        return .success(PatchTarget(liveDigest: iconJSONDigest, baseDigest: iconJSONDigest, bundleDigest: liveBundle.digest))
    }

    private func openArtifact(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
        guard let rawPath = request.path, rawPath.hasPrefix("/"), !rawPath.utf8.contains(0) else {
            return .failure("invalidRequest", "open requires an absolute local path.")
        }
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure("gap", "Artifact does not exist at \(url.path).", retry: true)
        }
        let projectRoot = request.projectRoot.map { URL(fileURLWithPath: $0) }
        guard let (blade, mediaType, entryMode, singleBinding) = resolveBlade(requestedId: request.bladeId, artifactURL: url, projectRoot: projectRoot) else {
            return .failure("gap", "No trusted blade matched \(url.lastPathComponent).", recovery: "List blades with 'faber review blades --json'.")
        }

        // Enforce Rust magic-byte & capability lattice gate on BOTH auto-match and explicit bladeId dispatch.
        var isDirOpen: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirOpen)
        var magicOK = true
        if !isDirOpen.boolValue {
            let head: Data
            do {
                head = try ArtifactStore.readRegularFilePrefix(at: url.path, maxBytes: 4096)
            } catch ArtifactStore.Failure.corruptObject {
                return .failure("denied", "Refusing to open non-regular artifact '\(url.lastPathComponent)'.")
            } catch let err as POSIXError where err.code == .ELOOP {
                return .failure("denied", "Refusing to open symlink artifact '\(url.lastPathComponent)'.")
            } catch {
                return .failure("gap", "Unable to read artifact header for '\(url.lastPathComponent)'.")
            }
            if let deniedReason = Self.checkMagicGate(header: head, mediaType: mediaType, trusted: blade.trusted) {
                magicOK = false
                _ = registry.evaluateAdmission(blade: blade, entryMode: entryMode, singleBinding: singleBinding, magicOK: false)
                return .failure("denied", deniedReason)
            }
        }

        // Unified Rattle T2-4 admission gate (`op: 0`) for BOTH auto-match (`entry_mode = 0`) and explicit `bladeId` (`entry_mode = 1`).
        if case .failure(let admErr) = registry.evaluateAdmission(
            blade: blade,
            entryMode: entryMode,
            singleBinding: singleBinding,
            magicOK: magicOK
        ) {
            return .failure("denied", admErr.localizedDescription)
        }

        // Canonical source bytes hashed and stored in CAS ArtifactStore (or generalized directory bundle manifest).
        let storedSource = try storeSource(
            url: url,
            mediaType: mediaType,
            quota: blade.manifest.quotaPolicy,
            trusted: blade.trusted
        )
        let sourceDigest = storedSource.digest
        let byteCount = storedSource.totalBytes
        let outputId = request.outputId ?? "out_\(sourceDigest.prefix(12))"
        let seq = try nextSequence(outputId: outputId)
        let revisionId = "rev_\(seq)_\(sourceDigest.prefix(8))"
        let packetId = "pkt_\(UUID().uuidString.prefix(12).lowercased())"

        // Stage 1: inspect (fail-honest SKIPPED on missing tool / error; preserve structured findings[]).
        let checkReceipt: ReviewCheckReceiptV2
        if let inspRaw = try? registry.admitAndInvoke(
            blade: blade,
            entryMode: entryMode,
            method: "inspect",
            params: ["sourcePath": .string(url.path)],
            singleBinding: singleBinding,
            magicOK: magicOK
        ) {
            let statusStr = Self.str(inspRaw["status"]) ?? "SKIPPED"
            let status = ReviewCheckStatus(rawValue: statusStr) ?? .skipped
            let parsedFindings = Self.parseFindings(inspRaw["findings"])
            let fallbackAdvisory = parsedFindings.all.filter { $0.severity.lowercased() != "blocking" }.count
            let counts = Self.tallyCheckCounts(
                findings: parsedFindings.all,
                claimedBlocking: Self.int(inspRaw["blocking"]),
                claimedAdvisory: Self.int(inspRaw["advisory"]) ?? fallbackAdvisory
            )
            checkReceipt = ReviewCheckReceiptV2(
                source: Self.str(inspRaw["source"]) ?? blade.manifest.id,
                status: status,
                blocking: counts.blocking,
                advisory: counts.advisory,
                digest: Self.str(inspRaw["digest"]) ?? sourceDigest,
                summary: Self.str(inspRaw["summary"]),
                findings: parsedFindings.capped,
                truncated: parsedFindings.truncated ? true : nil
            )
        } else {
            checkReceipt = ReviewCheckReceiptV2(
                source: blade.manifest.id,
                status: .skipped,
                blocking: 0,
                advisory: 0,
                digest: sourceDigest,
                summary: "Blade inspect unavailable"
            )
        }

        // Stage 2: render Tier-1 review-view.v1 declarative IR and snapshot it immutably in CAS.
        var packet = ReviewPacketV2(
            packetId: packetId,
            outputId: outputId,
            revisionId: revisionId,
            sequence: seq,
            bladeId: blade.manifest.id,
            slot: "main",
            round: 1,
            sourceRef: ReviewArtifactRef(digest: sourceDigest, mediaType: mediaType, bytes: byteCount),
            sourceTitle: url.lastPathComponent,
            derivedArtifacts: storedSource.derivedArtifacts,
            checkReceipts: [checkReceipt]
        )

        let viewIR = try renderView(
            blade: blade,
            packet: packet,
            sourceURL: url,
            viewMode: request.viewMode,
            entryMode: entryMode,
            singleBinding: singleBinding,
            magicOK: magicOK
        )
        let viewIRMediaType = "application/vnd.faber.review-view.v1+json"
        let viewIRData = Data(try encodeJSON(viewIR).utf8)
        let viewIRDigest = try artifacts.put(viewIRData)
        packet.derivedArtifacts.append(
            ReviewDerivedArtifact(
                role: "view_ir",
                digest: viewIRDigest,
                mediaType: viewIRMediaType,
                bytes: viewIRData.count
            )
        )
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let payloadJSON = try encodeJSON(packet)
        var protectedDigests: Set<String> = [sourceDigest, viewIRDigest]
        for ref in packet.derivedArtifacts where ref.role == "source" || ref.role == "view_ir" || ref.role == "bundle_manifest" {
            protectedDigests.insert(ref.digest)
        }

        try ledger.reviewTransaction {
            try ledger.query(sql(10), [
                packet.packetId, packet.outputId, packet.revisionId, String(packet.sequence),
                packet.bladeId, packet.slot, String(packet.round), packet.sourceRef.digest,
                packet.sourceRef.mediaType, payloadJSON, String(nowMs),
            ])
            try ledger.query(sql(23), [
                sourceDigest, packet.outputId, packet.packetId, storedSource.primaryDerivedRole,
                storedSource.primaryDerivedMediaType, String(storedSource.primaryDerivedBytes), String(nowMs),
            ])
            for leaf in storedSource.leafDerivedRows where leaf.digest != sourceDigest {
                try ledger.query(sql(23), [
                    leaf.digest, packet.outputId, packet.packetId, leaf.role,
                    leaf.mediaType, String(leaf.bytes), String(nowMs),
                ])
            }
            if viewIRDigest != sourceDigest && !storedSource.leafDerivedRows.contains(where: { $0.digest == viewIRDigest }) {
                try ledger.query(sql(23), [
                    viewIRDigest, packet.outputId, packet.packetId, "view_ir",
                    viewIRMediaType, String(viewIRData.count), String(nowMs),
                ])
            }
            try enforceDerivedQuotaLocked(
                outputId: packet.outputId,
                maxFolderBytes: blade.manifest.quotaPolicy.maxFolderBytes,
                protectedPacketId: packet.packetId,
                protectedDigests: protectedDigests
            )
        }

        return ReviewV2Receipt(
            message: "Opened \(url.lastPathComponent) with \(blade.manifest.id).",
            packet: packet,
            view: viewIR
        )
    }

    private func getPacket(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
        let packet = try loadLatestOrSpecificPacket(packetId: request.packetId, outputId: request.outputId)
        guard let packet else {
            return .failure("denied", "No packet found for outputId/packetId.")
        }
        let anchors = try loadAnchors(outputId: packet.outputId)
        let decisions = try loadDecisions(outputId: packet.outputId)
        let patches = try loadPatches(outputId: packet.outputId)
        let scars = try loadScars(outputId: packet.outputId)
        var view: ReviewViewIR?
        let requestedHook = request.actionHook?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hook = requestedHook, !hook.isEmpty {
            return try runReadOnlyBladeAction(
                hook: hook,
                actionId: request.actionId,
                request: request,
                packet: packet,
                anchors: anchors,
                decisions: decisions,
                patches: patches,
                scars: scars
            )
        }
        let wantsLiveViewMode = request.viewMode.map { !$0.isEmpty } ?? false
        if !wantsLiveViewMode, let cached = loadCachedViewIR(packet: packet) {
            view = cached
        } else {
            let projectRoot = request.projectRoot.map { URL(fileURLWithPath: $0) }
            var stagedTempDir: URL?
            defer {
                if let stagedTempDir { try? FileManager.default.removeItem(at: stagedTempDir) }
            }
            let sourceURL: URL?
            if let rawPath = request.path, FileManager.default.fileExists(atPath: rawPath) {
                sourceURL = URL(fileURLWithPath: rawPath)
            } else if !packet.derivedArtifacts.contains(where: { $0.role == "bundle_manifest" }) {
                let staged = stageCASBlobWithOriginalExtension(
                    digest: packet.sourceRef.digest,
                    sourceTitle: packet.sourceTitle,
                    mediaType: packet.sourceRef.mediaType
                )
                stagedTempDir = staged?.tempDir
                sourceURL = staged?.fileURL
            } else {
                sourceURL = nil
            }
            if let sourceURL,
               let (blade, _, entryMode, singleBinding) = resolveBlade(requestedId: packet.bladeId, artifactURL: sourceURL, projectRoot: projectRoot),
               blade.trusted,
               singleBinding {
                view = try? renderView(
                    blade: blade,
                    packet: packet,
                    sourceURL: sourceURL,
                    viewMode: request.viewMode,
                    entryMode: entryMode,
                    singleBinding: singleBinding
                )
                if let title = packet.sourceTitle, !title.isEmpty {
                    view?.title = title
                }
            }
            if view == nil, let cached = loadCachedViewIR(packet: packet) {
                view = cached
            }
        }
        return ReviewV2Receipt(
            packet: packet,
            view: view,
            anchors: anchors,
            decisions: decisions,
            patches: patches,
            scars: scars
        )
    }

    private func runReadOnlyBladeAction(
        hook: String,
        actionId: String?,
        request: ReviewV2Request,
        packet: ReviewPacketV2,
        anchors: [ReviewAnchorRecord],
        decisions: [ReviewDecisionRecord],
        patches: [ReviewPatchRecord],
        scars: [ReviewScarRecord]
    ) throws -> ReviewV2Receipt {
        guard hook == "inspect" || hook == "render" || hook == "match" else {
            return .failure("invalidRequest", "Unsupported read-only blade actionHook '\(hook)'.")
        }
        let projectRoot = request.projectRoot.map { URL(fileURLWithPath: $0) }
        let isBundle = packet.derivedArtifacts.contains(where: { $0.role == "bundle_manifest" })
        var stagedTempDir: URL?
        defer {
            if let stagedTempDir { try? FileManager.default.removeItem(at: stagedTempDir) }
        }
        let sourceURL: URL
        if let rawPath = request.path, !rawPath.isEmpty {
            guard rawPath.hasPrefix("/"), !rawPath.utf8.contains(0) else {
                return .failure("invalidRequest", "Blade action '\(hook)' requires an absolute local path.")
            }
            let candidate = URL(fileURLWithPath: rawPath).standardizedFileURL
            guard FileManager.default.fileExists(atPath: candidate.path) else {
                return .failure("gap", "Source artifact no longer exists at \(candidate.lastPathComponent).")
            }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir)
            if isDir.boolValue != isBundle {
                return .failure("conflict", "Source kind changed on disk; re-open the artifact before running '\(hook)'.")
            }
            if isDir.boolValue {
                guard let computed = ReviewBundleManifestDigest.compute(
                    directoryURL: candidate,
                    maxFiles: Self.maxBundleFiles,
                    maxTotalBytes: UInt64(max(packet.sourceRef.bytes, 0))
                ), computed.digest == packet.sourceRef.digest else {
                    return .failure("conflict", "Source bundle digest changed on disk; re-open the artifact before running '\(hook)'.")
                }
                guard let stagedBundle = stageCASBundleDirectory(packet: packet) else {
                    return .failure("conflict", "Unable to stage verified bundle snapshot for '\(hook)'.")
                }
                stagedTempDir = stagedBundle.tempDir
                sourceURL = stagedBundle.bundleURL
            } else {
                let expectedBytes = max(packet.sourceRef.bytes, 0)
                let diskBytes: Data
                let st: stat
                do {
                    (diskBytes, st) = try ArtifactStore.readRegularFile(at: candidate.path, maxBytes: expectedBytes)
                } catch {
                    return .failure("conflict", "Source artifact changed or is no longer a regular file; re-open before running '\(hook)'.")
                }
                guard UInt64(max(st.st_size, 0)) == UInt64(expectedBytes), diskBytes.count == expectedBytes else {
                    return .failure("conflict", "Source file size changed on disk; re-open the artifact before running '\(hook)'.")
                }
                let diskDigest = ArtifactStore.sha256(diskBytes)
                guard diskDigest == packet.sourceRef.digest else {
                    return .failure("conflict", "Source file digest changed on disk; re-open the artifact before running '\(hook)'.")
                }
                guard let staged = Self.stageVerifiedBytes(
                    diskBytes,
                    digest: diskDigest,
                    sourceTitle: candidate.lastPathComponent,
                    mediaType: packet.sourceRef.mediaType
                ) else {
                    return .failure("gap", "Unable to stage verified source snapshot for '\(hook)'.")
                }
                stagedTempDir = staged.tempDir
                sourceURL = staged.fileURL
            }
        } else if !isBundle,
                  let staged = stageCASBlobWithOriginalExtension(
                    digest: packet.sourceRef.digest,
                    sourceTitle: packet.sourceTitle,
                    mediaType: packet.sourceRef.mediaType
                  ) {
            stagedTempDir = staged.tempDir
            sourceURL = staged.fileURL
        } else {
            return .failure("gap", "Source artifact is unavailable locally for live '\(hook)' execution.")
        }

        guard let (blade, mediaType, entryMode, singleBinding) = resolveBlade(
            requestedId: packet.bladeId,
            artifactURL: sourceURL,
            projectRoot: projectRoot
        ), blade.trusted, singleBinding else {
            return .failure("gap", "No unique trusted blade '\(packet.bladeId)' is available for '\(hook)'.")
        }

        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDir)
        var magicOK = true
        if !isDir.boolValue {
            let head: Data
            do {
                head = try ArtifactStore.readRegularFilePrefix(at: sourceURL.path, maxBytes: 4096)
            } catch ArtifactStore.Failure.corruptObject {
                return .failure("denied", "Refusing to inspect non-regular artifact '\(sourceURL.lastPathComponent)'.")
            } catch let err as POSIXError where err.code == .ELOOP {
                return .failure("denied", "Refusing to inspect symlink artifact '\(sourceURL.lastPathComponent)'.")
            } catch {
                return .failure("gap", "Unable to read artifact header for '\(sourceURL.lastPathComponent)'.")
            }
            if let deniedReason = Self.checkMagicGate(header: head, mediaType: mediaType, trusted: blade.trusted) {
                magicOK = false
                _ = registry.evaluateAdmission(blade: blade, entryMode: entryMode, singleBinding: singleBinding, magicOK: false)
                return .failure("denied", deniedReason)
            }
        }

        let label = actionId ?? hook
        switch hook {
        case "match":
            var params: [String: JSONValue] = ["path": .string(sourceURL.path)]
            if let actionId, !actionId.isEmpty { params["actionId"] = .string(actionId) }
            let matchRaw = try registry.admitAndInvoke(
                blade: blade,
                entryMode: entryMode,
                method: "match",
                params: params,
                singleBinding: singleBinding,
                magicOK: magicOK
            )
            let matched = (matchRaw["matches"].flatMap { if case .bool(let b) = $0 { return b }; return nil }) ?? false
            let confidence = Self.int(matchRaw["confidence"]) ?? 0
            let matchedType = Self.str(matchRaw["mediaType"]) ?? mediaType
            guard matched else {
                return .failure("gap", "Blade '\(blade.manifest.id)' did not match '\(packet.sourceTitle ?? packet.packetId)' during '\(label)'.")
            }
            return ReviewV2Receipt(
                message: "Matched \(blade.manifest.id) (\(matchedType), confidence=\(confidence)) via \(label).",
                packet: packet,
                view: loadCachedViewIR(packet: packet),
                anchors: anchors,
                decisions: decisions,
                patches: patches,
                scars: scars
            )
        case "inspect":
            var params: [String: JSONValue] = ["sourcePath": .string(sourceURL.path)]
            if let actionId, !actionId.isEmpty { params["actionId"] = .string(actionId) }
            let inspRaw = try registry.admitAndInvoke(
                blade: blade,
                entryMode: entryMode,
                method: "inspect",
                params: params,
                singleBinding: singleBinding,
                magicOK: magicOK
            )
            let statusStr = Self.str(inspRaw["status"]) ?? "SKIPPED"
            let status = ReviewCheckStatus(rawValue: statusStr) ?? .skipped
            let parsedFindings = Self.parseFindings(inspRaw["findings"])
            let fallbackAdvisory = parsedFindings.all.filter { $0.severity.lowercased() != "blocking" }.count
            let counts = Self.tallyCheckCounts(
                findings: parsedFindings.all,
                claimedBlocking: Self.int(inspRaw["blocking"]),
                claimedAdvisory: Self.int(inspRaw["advisory"]) ?? fallbackAdvisory
            )
            let blockingCount = counts.blocking
            let advisoryCount = counts.advisory
            let liveReceipt = ReviewCheckReceiptV2(
                source: Self.str(inspRaw["source"]) ?? blade.manifest.id,
                status: status,
                blocking: blockingCount,
                advisory: advisoryCount,
                digest: Self.str(inspRaw["digest"]) ?? packet.sourceRef.digest,
                summary: Self.str(inspRaw["summary"]),
                findings: parsedFindings.capped,
                truncated: parsedFindings.truncated ? true : nil
            )
            var updatedPacket = packet
            let otherSourceBlockers = packet.checkReceipts.filter {
                $0.source != liveReceipt.source && ($0.blocking > 0 || $0.status == .fail)
            }
            let sameSourceBlockers = packet.checkReceipts.filter {
                $0.source == liveReceipt.source && ($0.blocking > 0 || $0.status == .fail)
            }
            // Keep read-only packet/context strictly non-mutating (never overwrite SQLite or SEALED state),
            // and never hide prior unresolved blockers on any non-PASS live check or from other sources.
            if status != .pass {
                updatedPacket.checkReceipts = [liveReceipt] + sameSourceBlockers + otherSourceBlockers
            } else {
                updatedPacket.checkReceipts = [liveReceipt] + otherSourceBlockers
            }
            return ReviewV2Receipt(
                message: "Inspected via \(label): \(status.rawValue) (\(blockingCount) blocking, \(advisoryCount) advisory).",
                packet: updatedPacket,
                view: loadCachedViewIR(packet: packet),
                anchors: anchors,
                decisions: decisions,
                patches: patches,
                scars: scars
            )
        case "render":
            var liveView = try renderView(
                blade: blade,
                packet: packet,
                sourceURL: sourceURL,
                viewMode: request.viewMode,
                actionId: actionId,
                entryMode: entryMode,
                singleBinding: singleBinding,
                magicOK: magicOK
            )
            if let title = packet.sourceTitle, !title.isEmpty {
                liveView.title = title
            }
            return ReviewV2Receipt(
                message: "Re-rendered '\(packet.sourceTitle ?? packet.packetId)' via \(label).",
                packet: packet,
                view: liveView,
                anchors: anchors,
                decisions: decisions,
                patches: patches,
                scars: scars
            )
        default:
            return .failure("invalidRequest", "Unsupported read-only blade actionHook '\(hook)'.")
        }
    }

    private func getContext(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
        let res = try getPacket(request)
        guard res.ok, let pkt = res.packet else { return res }
        let openCount = res.anchors.filter { $0.status == "open" }.count
        let hint = "Resume \(pkt.bladeId) rev \(pkt.revisionId): \(openCount) open anchor(s), \(res.patches.filter(\.committed).count) committed human patch(es), latest check \(pkt.checkReceipts.first?.status.rawValue ?? "SKIPPED")."
        var out = res
        out.repairHint = hint
        return out
    }

    private func listPackets() throws -> ReviewV2Receipt {
        let rows: [[String?]]
        do {
            rows = try ledger.readOnlyQuery {
                try ledger.query(sql(27), ["50"])
            }
        } catch {
            if ledger.readOnly { return ReviewV2Receipt(packets: []) }
            throw error
        }
        let packets: [ReviewPacketV2] = rows.compactMap { row in
            guard let json = row.count > 5 ? row[5] : nil else { return nil }
            return try? JSONDecoder().decode(ReviewPacketV2.self, from: Data(json.utf8))
        }
        return ReviewV2Receipt(packets: packets)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func isMissingTableError(_ error: Error) -> Bool {
        error.localizedDescription.lowercased().contains("no such table")
    }

    private func decodePacketsWithTimestamps(_ rows: [[String?]]) -> [(packet: ReviewPacketV2, createdAtMs: Int64)] {
        rows.compactMap { row in
            guard let json = row.first ?? nil,
                  let pkt = try? JSONDecoder().decode(ReviewPacketV2.self, from: Data(json.utf8)) else {
                return nil
            }
            let ts = (row.count > 1 ? row[1] : nil).flatMap(Int64.init) ?? 0
            return (pkt, ts)
        }
    }

    private func getAttention() throws -> ReviewV2Receipt {
        let packetRows: [[String?]]
        let anchorRows: [[String?]]
        let approvedRows: [[String?]]
        do {
            (packetRows, anchorRows, approvedRows) = try ledger.readOnlyQuery {
                let packets = try ledger.query(sql(31))
                let openAnchors = try ledger.query(sql(37))
                let approved = try ledger.query(sql(38))
                return (packets, openAnchors, approved)
            }
        } catch {
            if ledger.readOnly && Self.isMissingTableError(error) {
                return ReviewV2Receipt(attention: ReviewAttentionQueueV2(
                    totalPackets: 0,
                    attentionCount: 0,
                    blockingTotal: 0,
                    openIssuesTotal: 0,
                    items: []
                ))
            }
            throw error
        }

        var latestByOutput: [String: (packet: ReviewPacketV2, createdAtMs: Int64)] = [:]
        for entry in decodePacketsWithTimestamps(packetRows) {
            let oid = entry.packet.outputId
            if let existing = latestByOutput[oid] {
                if entry.packet.sequence > existing.packet.sequence
                    || (entry.packet.sequence == existing.packet.sequence && entry.createdAtMs > existing.createdAtMs)
                    || (entry.packet.sequence == existing.packet.sequence && entry.createdAtMs == existing.createdAtMs && entry.packet.packetId < existing.packet.packetId) {
                    latestByOutput[oid] = entry
                }
            } else {
                latestByOutput[oid] = entry
            }
        }

        var openAnchorCounts: [String: Int] = [:]
        for row in anchorRows {
            guard row.count >= 2, let oid = row[0], let count = row[1].flatMap(Int.init) else { continue }
            openAnchorCounts[oid] = max(0, count)
        }

        var approvedPairs: Set<String> = []
        for row in approvedRows {
            guard row.count >= 2, let oid = row[0], let rev = row[1] else { continue }
            approvedPairs.insert("\(oid)|\(rev)")
        }

        var items: [ReviewAttentionItemV2] = []
        for (oid, entry) in latestByOutput {
            let pkt = entry.packet
            let blockingCount = pkt.checkReceipts.reduce(0) { acc, receipt in
                acc + Self.tallyCheckCounts(
                    findings: receipt.findings,
                    claimedBlocking: receipt.blocking,
                    claimedAdvisory: receipt.advisory
                ).blocking
            }
            let advisoryCount = pkt.checkReceipts.reduce(0) { acc, receipt in
                acc + Self.tallyCheckCounts(
                    findings: receipt.findings,
                    claimedBlocking: receipt.blocking,
                    claimedAdvisory: receipt.advisory
                ).advisory
            }
            let checkFailed = pkt.checkReceipts.contains { $0.status == .fail }
            let checkStatus: ReviewCheckStatus = checkFailed
                ? .fail
                : (pkt.checkReceipts.contains { $0.status == .pass } ? .pass : .skipped)
            let approved = approvedPairs.contains("\(oid)|\(pkt.revisionId)")
            let openIssuesCount = openAnchorCounts[oid] ?? 0

            var reasons: [String] = []
            if blockingCount > 0 { reasons.append("blocking") }
            if checkFailed { reasons.append("check_failed") }
            if !approved { reasons.append("unapproved") }
            if openIssuesCount > 0 { reasons.append("open_issues") }
            guard !reasons.isEmpty else { continue }

            items.append(ReviewAttentionItemV2(
                packet: pkt,
                blockingCount: blockingCount,
                advisoryCount: advisoryCount,
                checkStatus: checkStatus,
                checkFailed: checkFailed,
                approved: approved,
                openIssuesCount: openIssuesCount,
                reasons: reasons,
                createdAtMs: entry.createdAtMs
            ))
        }

        items.sort { lhs, rhs in
            if lhs.blockingCount != rhs.blockingCount {
                return lhs.blockingCount > rhs.blockingCount
            }
            if lhs.checkFailed != rhs.checkFailed {
                return lhs.checkFailed
            }
            if lhs.createdAtMs != rhs.createdAtMs {
                return lhs.createdAtMs > rhs.createdAtMs
            }
            return lhs.packet.packetId < rhs.packet.packetId
        }

        let queue = ReviewAttentionQueueV2(
            totalPackets: latestByOutput.count,
            attentionCount: items.count,
            blockingTotal: items.reduce(0) { $0 + $1.blockingCount },
            openIssuesTotal: items.reduce(0) { $0 + $1.openIssuesCount },
            items: items
        )
        return ReviewV2Receipt(
            message: "\(queue.attentionCount) of \(queue.totalPackets) artifact(s) need attention.",
            packets: items.map(\.packet),
            attention: queue
        )
    }

    private struct MatchedOperationInfo {
        let operationId: String
        let patchId: String?
        let state: Int
        let createdAtMs: Int64
    }

    private enum TraceLookupOutcome {
        case found(entry: (packet: ReviewPacketV2, createdAtMs: Int64), matchedBy: String, opInfo: MatchedOperationInfo?)
        case ambiguous(String)
        case notFound
    }

    private func resolveRevisionEntries(
        _ revisionId: String,
        expectedOutputId: String?
    ) throws -> TraceLookupOutcome {
        let entries = decodePacketsWithTimestamps(try ledger.query(sql(32), [revisionId]))
        let filtered = expectedOutputId.map { oid in entries.filter { $0.packet.outputId == oid } } ?? entries
        guard !filtered.isEmpty else { return .notFound }
        let distinctOutputs = Set(filtered.map(\.packet.outputId))
        if distinctOutputs.count > 1 {
            return .ambiguous("Ambiguous revisionId '\(revisionId)' matches multiple outputs; supply outputId or packetId.")
        }
        return .found(entry: filtered[0], matchedBy: "revisionId", opInfo: nil)
    }

    private func resolveOperationEntries(
        _ operationId: String,
        expectedOutputId: String?,
        expectedPacketId: String?,
        expectedRevisionId: String?
    ) throws -> TraceLookupOutcome {
        let rows = try ledger.query(sql(40), [operationId])
        let filteredRows = expectedOutputId.map { oid in
            rows.filter { ($0.first ?? nil) == oid }
        } ?? rows
        guard !filteredRows.isEmpty else { return .notFound }
        let distinctOutputs = Set(filteredRows.compactMap { $0.first ?? nil })
        if distinctOutputs.count > 1 {
            return .ambiguous("Ambiguous operationId '\(operationId)' matches multiple outputs; supply outputId.")
        }
        guard let row = filteredRows.first, row.count >= 5,
              let oid = row[0] else {
            return .notFound
        }
        let patchId = row[1]
        let state = row[2].flatMap(Int.init) ?? 0
        let responseJSON = row[3]
        let opTs = row[4].flatMap(Int64.init) ?? 0
        let opInfo = MatchedOperationInfo(operationId: operationId, patchId: patchId, state: state, createdAtMs: opTs)

        var recordedPacketId: String?
        var recordedRevisionId: String?
        if let responseJSON,
           let receipt = try? JSONDecoder().decode(ReviewV2Receipt.self, from: Data(responseJSON.utf8)) {
            recordedPacketId = receipt.packet?.packetId
            recordedRevisionId = receipt.patch?.baseRevisionId ?? receipt.packet?.revisionId
        }
        if let expectedPid = expectedPacketId, let recordedPid = recordedPacketId, expectedPid != recordedPid {
            return .notFound
        }
        if let expectedRev = expectedRevisionId, let recordedRev = recordedRevisionId, expectedRev != recordedRev {
            return .notFound
        }
        if recordedPacketId == nil && recordedRevisionId == nil {
            if let patchId, !patchId.isEmpty {
                let patchRows = try ledger.query(sql(35), [oid])
                let matchedPatch = patchRows.compactMap { r -> ReviewPatchRecord? in
                    guard let s = r.first ?? nil else { return nil }
                    return try? JSONDecoder().decode(ReviewPatchRecord.self, from: Data(s.utf8))
                }.first { $0.patchId == patchId }
                recordedRevisionId = matchedPatch?.baseRevisionId
            }
        }
        guard recordedPacketId != nil || recordedRevisionId != nil else {
            return .ambiguous("Operation '\(operationId)' on output '\(oid)' has no persisted packet or revision receipt (state=\(state)).")
        }
        let targetPacketId = recordedPacketId ?? expectedPacketId
        let targetRevisionId = recordedRevisionId ?? expectedRevisionId
        let entry: (packet: ReviewPacketV2, createdAtMs: Int64)?
        if let pid = targetPacketId,
           let exact = decodePacketsWithTimestamps(try ledger.query(sql(39), [pid])).first,
           exact.packet.outputId == oid {
            entry = exact
        } else if let rid = targetRevisionId,
                  let byRev = decodePacketsWithTimestamps(try ledger.query(sql(32), [rid])).first(where: { $0.packet.outputId == oid }) {
            entry = byRev
        } else {
            entry = nil
        }
        guard let resolved = entry else { return .notFound }
        if let expectedRev = expectedRevisionId, resolved.packet.revisionId != expectedRev {
            return .notFound
        }
        if let expectedPid = expectedPacketId, resolved.packet.packetId != expectedPid {
            return .notFound
        }
        return .found(entry: resolved, matchedBy: "operationId", opInfo: opInfo)
    }

    private func getTrace(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
        let explicitOperationId = Self.nonEmpty(request.operationId)
        let explicitPacketId = Self.nonEmpty(request.packetId)
        let explicitRevisionId = Self.nonEmpty(request.revisionId)
        let explicitOutputId = Self.nonEmpty(request.outputId)
        let genericTraceId = Self.nonEmpty(request.traceId)
        guard explicitOperationId != nil || explicitPacketId != nil || explicitRevisionId != nil || explicitOutputId != nil || genericTraceId != nil else {
            return .failure("invalidRequest", "trace requires operationId, outputId, packetId, revisionId, or traceId.")
        }

        let queryId = explicitOperationId ?? explicitPacketId ?? explicitRevisionId ?? explicitOutputId ?? genericTraceId!
        let outcome: TraceLookupOutcome
        do {
            outcome = try ledger.readOnlyQuery { () -> TraceLookupOutcome in
                if let opId = explicitOperationId {
                    return try resolveOperationEntries(
                        opId,
                        expectedOutputId: explicitOutputId,
                        expectedPacketId: explicitPacketId,
                        expectedRevisionId: explicitRevisionId
                    )
                }
                if let pid = explicitPacketId {
                    let rows = try ledger.query(sql(39), [pid])
                    guard let entry = decodePacketsWithTimestamps(rows).first else { return .notFound }
                    if let expectedOid = explicitOutputId, entry.packet.outputId != expectedOid { return .notFound }
                    if let expectedRev = explicitRevisionId, entry.packet.revisionId != expectedRev { return .notFound }
                    return .found(entry: entry, matchedBy: "packetId", opInfo: nil)
                }
                if let rid = explicitRevisionId {
                    return try resolveRevisionEntries(rid, expectedOutputId: explicitOutputId)
                }
                if let oid = explicitOutputId {
                    let rows = try ledger.query(sql(33), [oid])
                    guard let entry = decodePacketsWithTimestamps(rows).last else { return .notFound }
                    return .found(entry: entry, matchedBy: "outputId", opInfo: nil)
                }
                if let tid = genericTraceId {
                    if let entry = decodePacketsWithTimestamps(try ledger.query(sql(33), [tid])).last {
                        return .found(entry: entry, matchedBy: "outputId", opInfo: nil)
                    }
                    if let entry = decodePacketsWithTimestamps(try ledger.query(sql(39), [tid])).first {
                        return .found(entry: entry, matchedBy: "packetId", opInfo: nil)
                    }
                    let revOutcome = try resolveRevisionEntries(tid, expectedOutputId: nil)
                    if case .notFound = revOutcome {
                        return try resolveOperationEntries(tid, expectedOutputId: nil, expectedPacketId: nil, expectedRevisionId: nil)
                    }
                    return revOutcome
                }
                return .notFound
            }
        } catch {
            if ledger.readOnly && Self.isMissingTableError(error) {
                return .failure("notFound", "No review trace found for '\(queryId)'.")
            }
            throw error
        }

        let focusEntry: (packet: ReviewPacketV2, createdAtMs: Int64)
        let matchedBy: String
        let opInfo: MatchedOperationInfo?
        switch outcome {
        case .notFound:
            return .failure("notFound", "No review trace found for '\(queryId)'.")
        case .ambiguous(let message):
            return .failure("conflict", message)
        case .found(let entry, let by, let info):
            focusEntry = entry
            matchedBy = by
            opInfo = info
        }

        let pkt = focusEntry.packet
        let (revisionRows, decisionRows, patchRows, scarRows) = try ledger.readOnlyQuery {
            (
                try ledger.query(sql(33), [pkt.outputId]),
                try ledger.query(sql(34), [pkt.outputId]),
                try ledger.query(sql(35), [pkt.outputId]),
                try ledger.query(sql(36), [pkt.outputId])
            )
        }
        let revisionsWithTs = decodePacketsWithTimestamps(revisionRows)
        let revisions = revisionsWithTs.map(\.packet)
        let anchors = try loadAnchors(outputId: pkt.outputId)
        let decisions: [ReviewDecisionRecord] = decisionRows.compactMap { row in
            guard let s = row.first ?? nil else { return nil }
            return try? JSONDecoder().decode(ReviewDecisionRecord.self, from: Data(s.utf8))
        }
        let patches: [ReviewPatchRecord] = patchRows.compactMap { row in
            guard let s = row.first ?? nil else { return nil }
            return try? JSONDecoder().decode(ReviewPatchRecord.self, from: Data(s.utf8))
        }
        let scars: [ReviewScarRecord] = scarRows.compactMap { row in
            guard let s = row.first ?? nil else { return nil }
            return try? JSONDecoder().decode(ReviewScarRecord.self, from: Data(s.utf8))
        }
        let findings = ReviewFindingV2.disambiguated(pkt.checkReceipts.flatMap(\.findings))

        var timeline: [ReviewTraceEventV2] = [
            ReviewTraceEventV2(
                id: "packet:\(pkt.packetId)",
                stage: "packet",
                timestampMs: focusEntry.createdAtMs,
                title: pkt.sourceTitle ?? pkt.packetId,
                detail: "Output \(pkt.outputId) · Blade \(pkt.bladeId) · Round \(pkt.round)",
                status: pkt.checkReceipts.first?.status.rawValue,
                referenceId: pkt.packetId
            ),
        ]
        for rev in revisionsWithTs {
            timeline.append(ReviewTraceEventV2(
                id: "revision:\(rev.packet.packetId)",
                stage: "revision",
                timestampMs: rev.createdAtMs,
                title: "Revision \(rev.packet.revisionId) (#\(rev.packet.sequence))",
                detail: "Source \(rev.packet.sourceRef.digest.prefix(12))… · \(rev.packet.sourceRef.mediaType)",
                status: rev.packet.packetId == pkt.packetId ? "CURRENT" : nil,
                referenceId: rev.packet.revisionId
            ))
        }
        for (idx, receipt) in pkt.checkReceipts.enumerated() {
            let summary = receipt.summary ?? "\(receipt.blocking) blocking, \(receipt.advisory) advisory"
            timeline.append(ReviewTraceEventV2(
                id: "check:\(pkt.packetId):\(idx)",
                stage: "check",
                timestampMs: focusEntry.createdAtMs,
                title: "Check \(receipt.source)",
                detail: summary,
                status: receipt.status.rawValue,
                referenceId: String(receipt.digest.prefix(12))
            ))
        }
        for finding in findings {
            timeline.append(ReviewTraceEventV2(
                id: "finding:\(finding.id)",
                stage: "finding",
                timestampMs: focusEntry.createdAtMs,
                title: finding.ruleId ?? finding.id,
                detail: finding.anchor.map { "\(finding.message) [\($0)]" } ?? finding.message,
                status: finding.severity.uppercased(),
                referenceId: finding.anchor ?? finding.id
            ))
        }
        for anchor in anchors {
            timeline.append(ReviewTraceEventV2(
                id: "anchor:\(anchor.anchorId)",
                stage: "anchor",
                timestampMs: anchor.createdAtMs,
                title: "Anchor (\(anchor.scheme))",
                detail: "\(anchor.note) [\(anchor.uri)]",
                status: anchor.status.uppercased(),
                referenceId: anchor.anchorId
            ))
        }
        for patch in patches {
            timeline.append(ReviewTraceEventV2(
                id: "patch:\(patch.patchId)",
                stage: "patch",
                timestampMs: nil,
                title: "Patch \(patch.opName)",
                detail: patch.previewSummary,
                status: patch.committed ? "COMMITTED" : "DRY_RUN",
                referenceId: patch.patchId
            ))
        }
        if let opInfo {
            let stateLabel: String = {
                switch opInfo.state {
                case 2: "IN_FLIGHT"
                case 3: "COMMITTED"
                case 4: "FAILED"
                default: "STATE_\(opInfo.state)"
                }
            }()
            timeline.append(ReviewTraceEventV2(
                id: "operation:\(opInfo.operationId)",
                stage: "patch",
                timestampMs: opInfo.createdAtMs,
                title: "Operation \(opInfo.operationId)",
                detail: opInfo.patchId.map { "Linked patch \($0)" } ?? "Recorded in review_v2_patch_ops",
                status: stateLabel,
                referenceId: opInfo.operationId
            ))
        }
        for decision in decisions {
            timeline.append(ReviewTraceEventV2(
                id: "decision:\(decision.decisionId)",
                stage: "decision",
                timestampMs: decision.createdAtMs,
                title: "Decision \(decision.action)",
                detail: decision.note.isEmpty ? "Actor \(decision.actor) · Round \(decision.round)" : "\(decision.note) (\(decision.actor))",
                status: decision.action.uppercased(),
                referenceId: decision.decisionId
            ))
        }
        for scar in scars {
            timeline.append(ReviewTraceEventV2(
                id: "scar:\(scar.scarId)",
                stage: "scar",
                timestampMs: nil,
                title: "Scar \(scar.ruleId)",
                detail: scar.appliedTo.map { "\(scar.ruleTier) → \($0)" } ?? scar.detail,
                status: scar.status.uppercased(),
                referenceId: scar.scarId
            ))
        }

        let trace = ReviewTraceV2(
            queryId: queryId,
            matchedBy: matchedBy,
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            bladeId: pkt.bladeId,
            sourceTitle: pkt.sourceTitle,
            packet: pkt,
            revisions: revisions,
            checkReceipts: pkt.checkReceipts,
            findings: findings,
            anchors: anchors,
            patches: patches,
            decisions: decisions,
            scars: scars,
            timeline: timeline
        )
        return ReviewV2Receipt(
            message: "Resolved trace for '\(queryId)' via \(matchedBy).",
            packet: pkt,
            anchors: anchors,
            decisions: decisions,
            patches: patches,
            scars: scars,
            trace: trace
        )
    }

    private func markAnchor(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
        guard let uri = request.anchor, let scheme = ReviewAnchorValidator.validate(uri) else {
            return .failure("invalidRequest", "Invalid or unsafe Anchor URI (rejected by Rust core/anchor validator).")
        }
        guard let note = request.note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure("invalidRequest", "Anchor feedback note is required.")
        }
        guard let pkt = try loadLatestOrSpecificPacket(packetId: request.packetId, outputId: request.outputId) else {
            return .failure("denied", "Packet/output not found.")
        }
        let record = ReviewAnchorRecord(
            anchorId: "anc_\(UUID().uuidString.prefix(10).lowercased())",
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            revisionId: request.revisionId ?? pkt.revisionId,
            scheme: scheme.rawValue,
            uri: uri,
            note: note,
            kind: request.kind ?? "taste"
        )
        _ = try ledger.reviewTransaction {
            try ledger.query(sql(15), [
                record.anchorId, record.outputId, record.packetId, record.revisionId,
                record.scheme, record.uri, record.note, record.kind, record.status,
                String(record.createdAtMs),
            ])
        }
        let chip = MochieAnchorChip(
            packetId: pkt.packetId,
            revisionId: record.revisionId,
            bladeId: pkt.bladeId,
            anchor: uri,
            excerpt: String(note.prefix(140)),
            note: note
        )
        return ReviewV2Receipt(message: "Pinned \(scheme.rawValue) anchor.", packet: pkt, anchors: [record], anchorChip: chip)
    }

    private func recordDecision(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
        // For approvals, capture the exact packet/revision identity and run live fail-closed
        // blade re-inspection strictly against immutable CAS-staged bytes OUTSIDE BEGIN IMMEDIATE.
        var approvedPacketId: String?
        var approvedRevisionId: String?
        if request.op == .approve {
            guard let candidate = try loadLatestOrSpecificPacket(packetId: request.packetId, outputId: request.outputId) else {
                return .failure("denied", "Packet/output not found.")
            }
            approvedPacketId = candidate.packetId
            approvedRevisionId = request.revisionId ?? candidate.revisionId
            let persistedBlocking = candidate.checkReceipts.reduce(0) { acc, receipt in
                acc + Self.tallyCheckCounts(
                    findings: receipt.findings,
                    claimedBlocking: receipt.blocking,
                    claimedAdvisory: receipt.advisory
                ).blocking
            }
            let hasPersistedFail = candidate.checkReceipts.contains { $0.status == .fail }
            if persistedBlocking > 0 || hasPersistedFail {
                return .failure("conflict", "Approval rejected: \(max(persistedBlocking, 1)) unresolved blocking finding(s) on '\(candidate.revisionId)'.")
            }
            let isBundle = candidate.derivedArtifacts.contains(where: { $0.role == "bundle_manifest" })
            let staged: (tempDir: URL, targetURL: URL)
            if isBundle {
                guard let casBundle = stageCASBundleDirectory(packet: candidate) else {
                    return .failure("conflict", "Approval rejected: unable to reconstruct verified bundle from CAS for live inspection.")
                }
                staged = (tempDir: casBundle.tempDir, targetURL: casBundle.bundleURL)
            } else {
                guard let casFile = stageCASBlobWithOriginalExtension(
                    digest: candidate.sourceRef.digest,
                    sourceTitle: candidate.sourceTitle,
                    mediaType: candidate.sourceRef.mediaType
                ) else {
                    return .failure("conflict", "Approval rejected: immutable CAS source blob missing for live inspection.")
                }
                staged = (tempDir: casFile.tempDir, targetURL: casFile.fileURL)
            }
            defer { try? FileManager.default.removeItem(at: staged.tempDir) }

            let projectRoot = request.projectRoot.map { URL(fileURLWithPath: $0) }
            guard let (blade, _, entryMode, singleBinding) = resolveBlade(
                requestedId: candidate.bladeId,
                artifactURL: staged.targetURL,
                projectRoot: projectRoot
            ), blade.trusted, singleBinding else {
                return .failure("conflict", "Approval rejected: blade '\(candidate.bladeId)' could not be resolved uniquely and trusted for live verification.")
            }

            // Re-run default inspect plus any explicitly declared inspect action IDs and optional caller actionId.
            var inspectActionIDs: [String?] = [nil]
            if let reqAction = request.actionId, !reqAction.isEmpty {
                inspectActionIDs.append(reqAction)
            }
            for act in (blade.manifest.actions ?? []) where act.hook == "inspect" && !act.id.isEmpty {
                if !inspectActionIDs.contains(act.id) {
                    inspectActionIDs.append(act.id)
                }
            }
            for actId in inspectActionIDs {
                var params: [String: JSONValue] = ["sourcePath": .string(staged.targetURL.path)]
                if let actId { params["actionId"] = .string(actId) }
                let inspRaw: [String: JSONValue]
                do {
                    inspRaw = try registry.admitAndInvoke(
                        blade: blade,
                        entryMode: entryMode,
                        method: "inspect",
                        params: params,
                        singleBinding: singleBinding
                    )
                } catch {
                    return .failure(
                        "conflict",
                        "Approval rejected: live inspection via \(blade.manifest.id) failed (\(error.localizedDescription))."
                    )
                }
                guard let statusStr = Self.str(inspRaw["status"]),
                      let status = ReviewCheckStatus(rawValue: statusStr) else {
                    return .failure(
                        "conflict",
                        "Approval rejected: live inspection via \(blade.manifest.id) returned malformed or missing status."
                    )
                }
                let parsedFindings = Self.parseFindings(inspRaw["findings"])
                let liveBlocking = Self.tallyCheckCounts(
                    findings: parsedFindings.all,
                    claimedBlocking: Self.int(inspRaw["blocking"]),
                    claimedAdvisory: Self.int(inspRaw["advisory"])
                ).blocking
                if status == .fail || liveBlocking > 0 {
                    let count = max(liveBlocking, status == .fail ? 1 : 0)
                    let label = actId ?? blade.manifest.id
                    return .failure(
                        "conflict",
                        "Approval rejected: live inspection via \(label) reported \(count) unresolved blocking finding(s)."
                    )
                }
                guard status == .pass else {
                    let label = actId ?? blade.manifest.id
                    return .failure(
                        "conflict",
                        "Approval rejected: live inspection via \(label) returned \(status.rawValue) (PASS required for approval)."
                    )
                }
            }
        }

        // Wrap packet lookup, exact sealing-count check (>50 safe), and decision insert
        // inside a single BEGIN IMMEDIATE transaction so concurrent decisions cannot race past SEALED.
        return try ledger.reviewTransaction {
            let rows: [[String?]]
            if let pid = request.packetId {
                rows = try ledger.query(sql(13), [pid])
            } else if let oid = request.outputId {
                rows = try ledger.query(sql(11), [oid])
            } else {
                rows = []
            }
            guard let rawPkt = rows.first?.first ?? nil,
                  let pkt = try? JSONDecoder().decode(ReviewPacketV2.self, from: Data(rawPkt.utf8)) else {
                return .failure("denied", "Packet/output not found.")
            }
            if let expectedPid = approvedPacketId, pkt.packetId != expectedPid {
                return .failure("conflict", "Approval rejected: packet changed during live inspection; retry approval.")
            }
            let revId = approvedRevisionId ?? request.revisionId ?? pkt.revisionId
            if let expectedRev = approvedRevisionId, pkt.revisionId != expectedRev {
                return .failure("conflict", "Approval rejected: revision changed during live inspection; retry approval.")
            }
            // INV_ANCHOR_NO_PHANTOM_SIGNOFF enforced in Rust!
            if request.op == .approve {
                let valid = ReviewAnchorValidator.isValidApproval(
                    sameSHA: revId == pkt.revisionId,
                    sameAnchor: true,
                    reanchorState: 0,
                    humanActor: true
                )
                guard valid else {
                    return .failure("conflict", "Approval rejected: revision does not match current packet SHA.")
                }
            }
            // Rattle T2-3 absorbing SEALED review transition (`faber_t2_authority_eval_v1`, op: 8).
            // Query exact SQLite counts with zero row truncation so >50 decisions never lose SEALED.
            let countRows = try ledger.query(sql(28), [pkt.outputId, revId])
            let approvedCount = countRows.first.flatMap { $0.count > 0 ? $0[0] : nil }.flatMap(UInt64.init) ?? 0
            let totalRevCount = countRows.first.flatMap { $0.count > 1 ? $0[1] : nil }.flatMap(UInt64.init) ?? 0
            let curState: UInt64 = approvedCount > 0 ? 2 : 1
            let event: UInt64 = {
                switch request.op {
                case .approve: return 2       // PassSeal
                case .requestChanges: return 3 // Block
                default: return 1             // AddFinding / prefer
                }
            }()
            let blockingUnresolved = pkt.checkReceipts.reduce(UInt64(0)) { acc, receipt in
                acc + UInt64(Self.tallyCheckCounts(
                    findings: receipt.findings,
                    claimedBlocking: receipt.blocking,
                    claimedAdvisory: receipt.advisory
                ).blocking)
            }
            let sealVerdict = SessionAuthorityKernel.reviewSealTransition(
                curState: curState,
                event: event,
                blockingUnresolved: request.op == .approve ? blockingUnresolved : 0,
                blockingWaivedUnauth: 0,
                nextFindingId: totalRevCount + 1,
                lastFindingId: totalRevCount
            )
            if sealVerdict == 3 {
                return .failure("conflict", "Revision '\(revId)' is already sealed (approved) and cannot be altered.")
            }
            if sealVerdict == 4 {
                return .failure("conflict", "Approval rejected: \(blockingUnresolved) unresolved blocking finding(s) on '\(revId)'.")
            }
            let expectedState: UInt64 = (request.op == .approve) ? 2 : 1
            guard sealVerdict == expectedState else {
                return .failure("conflict", "Review transition rejected by T2-3 authority kernel (verdict=\(sealVerdict)).")
            }
            let nextRound = request.op == .requestChanges ? pkt.round + 1 : pkt.round
            let decision = ReviewDecisionRecord(
                decisionId: "dec_\(UUID().uuidString.prefix(10).lowercased())",
                outputId: pkt.outputId,
                packetId: pkt.packetId,
                revisionId: revId,
                action: request.op.rawValue,
                actor: "human",
                note: request.note ?? "",
                round: nextRound
            )
            let json = try encodeJSON(decision)
            try ledger.query(sql(17), [
                decision.decisionId, decision.outputId, decision.packetId, decision.revisionId,
                decision.action, decision.actor, decision.note, String(decision.round), json,
                String(decision.createdAtMs),
            ])
            return ReviewV2Receipt(message: "Recorded \(decision.action) on \(revId).", packet: pkt, decisions: [decision])
        }
    }

    private func runPatch(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
        guard let rawPath = request.path, rawPath.hasPrefix("/"), !rawPath.utf8.contains(0) else {
            return .failure("invalidRequest", "patch requires an absolute local path.")
        }
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure("gap", "Source file missing at \(url.path).")
        }
        let pkt = try loadLatestOrSpecificPacket(packetId: request.packetId, outputId: request.outputId)
        if (request.packetId != nil || request.outputId != nil) && pkt == nil {
            return .failure("denied", "Requested packet/output not found.")
        }
        if let expectedOutput = request.outputId, let pkt, pkt.outputId != expectedOutput {
            return .failure("denied", "Requested packetId does not belong to outputId '\(expectedOutput)'.")
        }
        let bladeId = request.bladeId ?? pkt?.bladeId
        let projectRoot = request.projectRoot.map { URL(fileURLWithPath: $0) }
        guard let (blade, _, entryMode, singleBinding) = resolveBlade(requestedId: bladeId, artifactURL: url, projectRoot: projectRoot),
              blade.trusted,
              singleBinding else {
            return .failure("gap", "No unique matching trusted blade for patch.")
        }

        // Enforce INV_ZERO_SILENT_MUTATION via pure Rust C-ABI gate + T2-3 CAS idempotency gate (op: 6) BEFORE spawning blade.
        let isDryRun = (request.op == .patchPreview) ? true : (request.dryRun ?? true)
        let explicitConfirm = (request.confirm ?? false) && !isDryRun
        let opKey = request.operationId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeOperationId: String? = (!isDryRun && opKey?.isEmpty == false) ? opKey : nil
        let liveDigest: String
        let baseDigest: String
        let bundleDigest: String?
        switch try Self.resolvePatchTarget(
            url: url,
            packet: pkt,
            requestedBaseDigest: request.baseDigest,
            maxBundleBytes: blade.manifest.quotaPolicy.maxArtifactBytes
        ) {
        case .failure(let failure):
            // Preserve T2-3 committed-replay precedence when retrying an already-committed operationId
            // after subsequent disk changes (e.g. sibling asset edits inside a .icon bundle).
            if let opId = activeOperationId, let pkt {
                let candidateBase = request.baseDigest?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let existingRows = try ledger.readOnlyQuery {
                    try ledger.query(sql(29), [opId, pkt.outputId])
                }
                if let row = existingRows.first, row.count >= 3,
                   let prevState = row[1].flatMap(UInt64.init), prevState == 3 {
                    let storedReceipt = row[2].flatMap { try? JSONDecoder().decode(ReviewV2Receipt.self, from: Data($0.utf8)) }
                    var acceptableBases: [String] = []
                    if !candidateBase.isEmpty {
                        acceptableBases.append(candidateBase)
                    }
                    if candidateBase.isEmpty || candidateBase == pkt.sourceRef.digest,
                       let normalizedBase = storedReceipt?.patch?.baseDigest,
                       !normalizedBase.isEmpty,
                       !acceptableBases.contains(normalizedBase) {
                        acceptableBases.append(normalizedBase)
                    }
                    let matched = try acceptableBases.contains { base in
                        try Self.patchInputDigest(
                            outputId: pkt.outputId,
                            packetId: request.packetId ?? pkt.packetId,
                            revisionId: request.revisionId ?? pkt.revisionId,
                            bladeId: blade.manifest.id,
                            baseDigest: base,
                            patchOp: request.patchOp,
                            anchor: request.anchor,
                            patchParams: request.patchParams
                        ) == row[0]
                    }
                    if matched, let storedReceipt {
                        return storedReceipt
                    }
                    return .failure("conflict", "Idempotency conflict: operationId '\(opId)' was already used with different patch inputs.")
                }
            }
            return failure.receipt
        case .success(let target):
            liveDigest = target.liveDigest
            baseDigest = target.baseDigest
            bundleDigest = target.bundleDigest
        }
        let outputId = pkt?.outputId ?? "out_\((bundleDigest ?? liveDigest).prefix(12))"
        let inputDigest = try Self.patchInputDigest(
            outputId: outputId,
            packetId: request.packetId ?? pkt?.packetId,
            revisionId: request.revisionId ?? pkt?.revisionId,
            bladeId: blade.manifest.id,
            baseDigest: baseDigest,
            patchOp: request.patchOp,
            anchor: request.anchor,
            patchParams: request.patchParams
        )

        var reservedPending = false
        if let opId = activeOperationId {
            enum OpReservation {
                case proceed
                case replay(ReviewV2Receipt)
                case reject(ReviewV2Receipt)
            }
            let reservation: OpReservation = try ledger.reviewTransaction {
                let existingRows = try ledger.query(sql(29), [opId, outputId])
                let keySeen: Bool
                let prevState: UInt64
                let inputDigestMatches: Bool
                let storedResponseJSON: String?
                if let row = existingRows.first, row.count >= 3 {
                    keySeen = true
                    inputDigestMatches = (row[0] == inputDigest)
                    prevState = row[1].flatMap(UInt64.init) ?? 5
                    storedResponseJSON = row[2]
                } else {
                    keySeen = false
                    prevState = 0
                    inputDigestMatches = true
                    storedResponseJSON = nil
                }
                let casGate = SessionAuthorityKernel.casIdempotencyGate(
                    keySeen: keySeen,
                    prevState: prevState,
                    inputDigestMatches: inputDigestMatches,
                    dryRun: false,
                    baseRev: baseDigest.isEmpty ? 0 : 1,
                    currentRev: baseDigest == liveDigest ? 1 : 2
                )
                switch casGate {
                case 1:
                    if let storedResponseJSON,
                       let replayed = try? JSONDecoder().decode(ReviewV2Receipt.self, from: Data(storedResponseJSON.utf8)) {
                        return .replay(replayed)
                    }
                    return .reject(.failure("conflict", "Operation '\(opId)' already committed but receipt is missing."))
                case 2:
                    return .reject(.failure("conflict", "Idempotency conflict: operationId '\(opId)' was already used with different patch inputs."))
                case 4:
                    return .reject(.failure("conflict", "Stale baseDigest rejected by T2-3 CAS idempotency gate; reload artifact before patching."))
                case 5:
                    return .reject(.failure("conflict", "Operation '\(opId)' is currently in-flight or indeterminate."))
                case 0:
                    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                    try ledger.query(sql(30), [
                        opId, outputId, inputDigest, "2", nil, nil, String(nowMs),
                    ])
                    return .proceed
                default:
                    return .reject(.failure("conflict", "Patch rejected by T2-3 CAS idempotency gate (verdict=\(casGate))."))
                }
            }
            switch reservation {
            case .replay(let receipt):
                return receipt
            case .reject(let receipt):
                return receipt
            case .proceed:
                reservedPending = true
            }
        } else {
            let casGate = SessionAuthorityKernel.casIdempotencyGate(
                keySeen: false,
                prevState: 0,
                inputDigestMatches: true,
                dryRun: isDryRun,
                baseRev: baseDigest.isEmpty ? 0 : 1,
                currentRev: baseDigest == liveDigest ? 1 : 2
            )
            if !isDryRun && casGate == 4 {
                return .failure("conflict", "Stale baseDigest rejected by T2-3 CAS idempotency gate; reload artifact before patching.")
            }
            guard casGate == 0 || casGate == 3 else {
                return .failure("conflict", "Patch rejected by T2-3 CAS idempotency gate (verdict=\(casGate)).")
            }
        }

        func markOpFailedIfReserved() {
            guard reservedPending, let opId = activeOperationId else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            _ = try? ledger.reviewTransaction {
                try ledger.query(sql(30), [
                    opId, outputId, inputDigest, "4", nil, nil, String(nowMs),
                ])
            }
            reservedPending = false
        }

        let route = faber_review_v2_patch_route(
            4, // ProposePatch
            blade.manifest.capabilities.edit ? 1 : 0,
            0, // source_write_requested = 0 (always write CAS candidate, never silent source mutate!)
            isDryRun ? 1 : 0,
            baseDigest.isEmpty ? 0 : 1,
            baseDigest == liveDigest ? 1 : 2,
            explicitConfirm ? 1 : 0
        )
        switch route {
        case 2:
            markOpFailedIfReserved()
            return .failure("invalidRequest", "Blade '\(blade.manifest.id)' is read-only and does not support editing.")
        case 3:
            markOpFailedIfReserved()
            return .failure("conflict", "Stale baseDigest; reload artifact before patching.")
        case 4, 5:
            break
        case 6:
            markOpFailedIfReserved()
            return .failure("invalidRequest", "Committing a patch requires explicit confirm: true and dryRun: false.")
        default:
            markOpFailedIfReserved()
            return .failure("invalidRequest", "Patch rejected by Rust silent-mutation gate (route=\(route)).")
        }

        var params: [String: JSONValue] = request.patchParams ?? [:]
        params["sourcePath"] = .string(url.path)
        params["baseDigest"] = .string(baseDigest)
        params["dryRun"] = .bool(isDryRun)
        if let opName = request.patchOp { params["op"] = .string(opName) }
        if let anchor = request.anchor { params["anchor"] = .string(anchor) }

        let result: [String: JSONValue]
        do {
            result = try registry.admitAndInvoke(
                blade: blade,
                entryMode: entryMode,
                method: "edit",
                params: params,
                singleBinding: singleBinding
            )
        } catch {
            markOpFailedIfReserved()
            throw error
        }
        let candidateDigest = Self.str(result["candidateDigest"])
        let committed = (route == 5)
        let verifiedCandidateDigest: String?
        if committed {
            // Host-side CAS integrity check: NEVER commit without actual candidate bytes whose
            // independently computed SHA-256 matches any blade-claimed candidateDigest and differs from baseDigest.
            guard case .object(let fwd) = result["forwardPatch"],
                  case .string(let fullText) = fwd["fullText"] else {
                markOpFailedIfReserved()
                return .failure("conflict", "Patch commit rejected: blade response omitted forwardPatch.fullText bytes for CAS storage.")
            }
            let candidateData = Data(fullText.utf8)
            let computedDigest = ArtifactStore.sha256(candidateData)
            if let claimed = candidateDigest, !claimed.isEmpty, claimed != computedDigest {
                markOpFailedIfReserved()
                return .failure("conflict", "Patch commit rejected: computed candidate SHA-256 (\(computedDigest.prefix(12))) does not match blade candidateDigest (\(claimed.prefix(12))).")
            }
            let distinct = faber_review_v2_candidate_distinct(
                1,
                computedDigest != baseDigest ? 2 : 1,
                1
            )
            guard distinct == 1 else {
                markOpFailedIfReserved()
                return .failure("conflict", "Patch produced no distinct candidate digest.")
            }
            let storedDigest: String
            do {
                storedDigest = try artifacts.put(candidateData)
            } catch {
                markOpFailedIfReserved()
                throw error
            }
            let receiptDigest = candidateDigest ?? ""
            let storedTag: UInt64 = storedDigest.isEmpty ? 0 : 1
            let computedTag: UInt64 = computedDigest.isEmpty ? 0 : (computedDigest == storedDigest ? 1 : 2)
            let receiptTag: UInt64 = receiptDigest.isEmpty ? 0 : (receiptDigest == storedDigest ? 1 : 3)
            let verifyCode = SessionAuthorityKernel.casCommitVerify(
                candidateExists: true,
                storedDigestTag: storedTag,
                computedDigestTag: computedTag,
                receiptDigestTag: receiptTag,
                externalAtomic: true
            )
            guard verifyCode == 2, storedDigest == computedDigest else {
                markOpFailedIfReserved()
                return .failure("conflict", "Patch commit rejected by T2-3 CAS commit verification (verdict=\(verifyCode)).")
            }
            verifiedCandidateDigest = storedDigest
        } else {
            verifiedCandidateDigest = candidateDigest
        }
        let patchRec = ReviewPatchRecord(
            patchId: "ptc_\(UUID().uuidString.prefix(10).lowercased())",
            outputId: outputId,
            baseRevisionId: pkt?.revisionId ?? "rev_local",
            baseDigest: baseDigest,
            candidateDigest: verifiedCandidateDigest,
            anchorUri: request.anchor ?? "",
            opName: request.patchOp ?? "edit",
            dryRun: isDryRun,
            committed: committed,
            mutatedSource: false,
            previewSummary: Self.str(result["previewSummary"]) ?? "Patch staged",
            afterSnippet: {
                if case .object(let fwd) = result["forwardPatch"], case .string(let s) = fwd["afterText"] { return s }
                return nil
            }()
        )
        let receipt = ReviewV2Receipt(
            message: committed ? "Patch committed as new CAS candidate (source unchanged)." : "Dry-run patch preview ready (source unchanged).",
            packet: pkt,
            patch: patchRec
        )
        // Strict read-only invariant: dry-run previews (`patchPreview` / `dryRun: true`)
        // MUST mutate zero SQLite rows (matching `faber_review_read` readOnlyHint/idempotentHint).
        if committed && !isDryRun {
            let json = try encodeJSON(patchRec)
            let receiptJSON = try encodeJSON(receipt)
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            do {
                _ = try ledger.reviewTransaction {
                    try ledger.query(sql(19), [
                        patchRec.patchId, patchRec.outputId, patchRec.baseRevisionId, patchRec.baseDigest,
                        patchRec.candidateDigest, patchRec.anchorUri, patchRec.opName,
                        "1", json, String(nowMs),
                    ])
                    if let opId = activeOperationId {
                        try ledger.query(sql(30), [
                            opId, outputId, inputDigest, "3", patchRec.patchId, receiptJSON, String(nowMs),
                        ])
                    }
                }
            } catch {
                markOpFailedIfReserved()
                throw error
            }
            reservedPending = false
        }
        return receipt
    }

    private func promoteScar(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
        guard let root = registry.repoRoot else {
            return .failure("gap", "conformance/hig_flywheel.py not found in installation.")
        }
        let script = root.appendingPathComponent("conformance/hig_flywheel.py")
        guard FileManager.default.fileExists(atPath: script.path) else {
            return .failure("gap", "hig_flywheel.py missing.")
        }
        let ruleTier = request.ruleTier ?? "project_rule"
        let scarId = (request.ruleId ?? "scar-\(UUID().uuidString.prefix(8).lowercased())")
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        let ruleId = request.ruleId ?? "SCAR-\(scarId.uppercased())"
        let bladeId = request.bladeId ?? "faber.doc-v1"
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("faber-scar-inbox-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(
                at: inbox,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            guard chmod(inbox.path, 0o700) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
            }
        } catch {
            return .failure("failed", "Failed to create private scar inbox: \(error.localizedDescription)")
        }
        defer { try? FileManager.default.removeItem(at: inbox) }

        var canonicalProjectRoot: String?
        if request.apply == true, let proj = request.projectRoot {
            guard proj.hasPrefix("/"), !proj.utf8.contains(0),
                  let resolved = BladeMerkleDigest.realPath(of: proj) else {
                return .failure("invalidRequest", "promoteScar projectRoot must be an existing absolute directory path.")
            }
            var projStat = stat()
            guard stat(resolved, &projStat) == 0, (projStat.st_mode & S_IFMT) == S_IFDIR else {
                return .failure("invalidRequest", "promoteScar projectRoot must be an existing directory.")
            }
            canonicalProjectRoot = resolved
        }

        let tierArg = (request.detect?.isEmpty == false) ? "static" : "blade"
        var learnArgs = [
            script.path, "learn",
            "--id=\(scarId)",
            "--rule-id=\(ruleId)",
            "--rule-tier=\(ruleTier)",
            "--blade-id=\(bladeId)",
            "--tier=\(tierArg)",
            "--platform=all",
            "--inbox=\(inbox.path)",
            "--note=\(request.note ?? "Promoted from review issue")",
            "--rationale=\(request.rationale ?? request.note ?? "")",
            "--origin-issue-id=\(request.issueId ?? "")",
            "--json",
        ]
        if let detect = request.detect, !detect.isEmpty { learnArgs.append("--detect=\(detect)") }
        for (flag, raw) in [("--bad", request.badPath), ("--good", request.goodPath), ("--clean", request.cleanPath)] {
            if let value = raw, !value.isEmpty {
                guard value.hasPrefix("/"), !value.utf8.contains(0) else {
                    return .failure("invalidRequest", "promoteScar \(flag) must be an absolute path without NUL bytes.")
                }
                learnArgs.append("\(flag)=\(value)")
            }
        }
        if let cite = request.officialCitation { learnArgs.append("--citation=\(cite)") }
        if let csha = request.citationSha256 { learnArgs.append("--citation-sha256=\(csha)") }

        _ = try runPython(learnArgs)

        var promoteArgs = [script.path, "promote", "--id=\(scarId)", "--inbox=\(inbox.path)", "--json"]
        if request.apply == true {
            promoteArgs.append("--apply")
            if let canonicalProjectRoot {
                promoteArgs.append("--project-root=\(canonicalProjectRoot)")
            }
        }
        let promoteOut = try runPython(promoteArgs)
        let status = Self.str(promoteOut["status"]) ?? "REJECTED"
        let detail = Self.str(promoteOut["detail"]) ?? ""
        let appliedTo = Self.str(promoteOut["appliedTo"])
        let ok = (promoteOut["ok"] == .bool(true))

        let scar = ReviewScarRecord(
            scarId: scarId,
            outputId: request.outputId ?? "local",
            bladeId: bladeId,
            issueId: request.issueId ?? "",
            ruleTier: ruleTier,
            ruleId: ruleId,
            status: status,
            detail: detail,
            appliedTo: appliedTo
        )
        let json = try encodeJSON(scar)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        _ = try ledger.reviewTransaction {
            try ledger.query(sql(21), [
                scar.scarId, scar.outputId, scar.bladeId, scar.issueId,
                scar.ruleTier, scar.status, scar.appliedTo, json, String(nowMs),
            ])
        }
        return ReviewV2Receipt(
            ok: ok,
            code: ok ? "ok" : "invalidRequest",
            message: "\(status): \(detail)",
            scar: scar
        )
    }

    // MARK: - Helpers

    private func resolveBlade(requestedId: String?, artifactURL: URL, projectRoot: URL?) -> (RegisteredBlade, String, UInt64, Bool)? {
        if let id = requestedId {
            let matching = registry.discover(projectRoot: projectRoot).filter { $0.manifest.id == id }
            guard let blade = matching.first else {
                return nil
            }
            let singleBinding = (matching.count == 1)
            let mediaType = blade.manifest.match.mediaTypes?.first ?? "application/octet-stream"
            return (blade, mediaType, 1, singleBinding)
        }
        guard let (blade, mediaType) = registry.match(artifactURL: artifactURL, projectRoot: projectRoot) else {
            return nil
        }
        return (blade, mediaType, 0, true)
    }

    static let maxFindingsPerReceipt = 500
    static let maxBundleFiles = 1024

    struct BundleManifestFileV1: Codable, Equatable, Sendable {
        var path: String
        var bytes: Int
        var sha256: String
    }

    struct BundleManifestV1: Codable, Equatable, Sendable {
        var schema: String = "faber-bundle-manifest.v1"
        var files: [BundleManifestFileV1]
        var totalBytes: Int
    }

    struct DerivedRowEntry {
        var digest: String
        var role: String
        var mediaType: String
        var bytes: Int
    }

    struct StoredSourceResult {
        var digest: String
        var totalBytes: Int
        var primaryDerivedRole: String
        var primaryDerivedMediaType: String
        var primaryDerivedBytes: Int
        var derivedArtifacts: [ReviewDerivedArtifact]
        var leafDerivedRows: [DerivedRowEntry]
    }

    private func storeSource(
        url: URL,
        mediaType: String,
        quota: BladeManifestV1.QuotaPolicy,
        trusted: Bool
    ) throws -> StoredSourceResult {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue {
            return try storeBundleDirectory(url: url, mediaType: mediaType, quota: quota, trusted: trusted)
        }
        let maxBytes = Int(min(quota.maxArtifactBytes, UInt64(Int.max)))
        let data: Data
        do {
            (data, _) = try ArtifactStore.readRegularFile(at: url.path, maxBytes: maxBytes)
        } catch ArtifactStore.Failure.objectTooLarge {
            throw ReviewV2Failure(receipt: .failure("gap", "Artifact exceeds blade maxArtifactBytes quota."))
        } catch ArtifactStore.Failure.corruptObject {
            throw ReviewV2Failure(receipt: .failure("denied", "Refusing to open non-regular artifact '\(url.lastPathComponent)'."))
        } catch let err as POSIXError where err.code == .ELOOP {
            throw ReviewV2Failure(receipt: .failure("denied", "Refusing to open symlink artifact '\(url.lastPathComponent)'."))
        }
        guard faber_review_v2_quota_fits(0, max(UInt64(data.count), 1), quota.maxArtifactBytes) == 1 else {
            throw ReviewV2Failure(receipt: .failure("gap", "Artifact exceeds blade maxArtifactBytes quota."))
        }
        let digest = try artifacts.put(data)
        let stream = data.count > 262_144 ? "mediaURL" : nil
        return StoredSourceResult(
            digest: digest,
            totalBytes: data.count,
            primaryDerivedRole: "source",
            primaryDerivedMediaType: mediaType,
            primaryDerivedBytes: data.count,
            derivedArtifacts: [
                ReviewDerivedArtifact(
                    role: "source",
                    digest: digest,
                    mediaType: mediaType,
                    bytes: data.count,
                    stream: stream
                ),
            ],
            leafDerivedRows: []
        )
    }

    func storeBundleDirectory(
        url: URL,
        mediaType: String = "application/octet-stream",
        quota: BladeManifestV1.QuotaPolicy,
        trusted: Bool = true
    ) throws -> StoredSourceResult {
        let rootReal = url.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = rootReal.path.hasSuffix("/") ? rootReal.path : rootReal.path + "/"
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: rootReal,
            includingPropertiesForKeys: nil,
            options: [],
            errorHandler: { _, err in
                enumerationError = err
                return false
            }
        ) else {
            throw ReviewV2Failure(receipt: .failure("gap", "Unable to enumerate directory bundle at \(url.lastPathComponent)."))
        }

        var collected: [(relPath: String, entryURL: URL)] = []
        while let next = enumerator.nextObject() as? URL {
            if let err = enumerationError {
                throw ReviewV2Failure(receipt: .failure("gap", "Failed reading directory bundle: \(err.localizedDescription)"))
            }
            if next.lastPathComponent == ".DS_Store" { continue }
            let standardized = next.standardizedFileURL
            let relPath: String
            if standardized.path.hasPrefix(rootPrefix) {
                relPath = String(standardized.path.dropFirst(rootPrefix.count))
            } else {
                let realEntry = standardized.resolvingSymlinksInPath()
                guard realEntry.path.hasPrefix(rootPrefix) else {
                    throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: entry escapes bundle root."))
                }
                relPath = String(realEntry.path.dropFirst(rootPrefix.count))
            }

            var st = stat()
            guard lstat(next.path, &st) == 0 else {
                throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: unable to inspect '\(relPath)'."))
            }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK {
                let resolved = next.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path == rootReal.path || resolved.path.hasPrefix(rootPrefix) else {
                    throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: symlink '\(relPath)' escapes bundle root."))
                }
                var targetStat = stat()
                guard lstat(resolved.path, &targetStat) == 0 else {
                    throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: dangling symlink '\(relPath)'."))
                }
                let targetMode = targetStat.st_mode & S_IFMT
                guard targetMode == S_IFREG else {
                    throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: symlink '\(relPath)' must target a regular file inside bundle root."))
                }
                collected.append((relPath: relPath, entryURL: resolved))
            } else if mode == S_IFDIR {
                continue
            } else if mode == S_IFREG {
                collected.append((relPath: relPath, entryURL: next))
            } else {
                throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: unsupported special file '\(relPath)'."))
            }
            if collected.count > Self.maxBundleFiles {
                throw ReviewV2Failure(receipt: .failure("gap", "Directory bundle exceeds \(Self.maxBundleFiles) files limit."))
            }
        }
        if let err = enumerationError {
            throw ReviewV2Failure(receipt: .failure("gap", "Failed reading directory bundle: \(err.localizedDescription)"))
        }

        collected.sort { $0.relPath.utf8.lexicographicallyPrecedes($1.relPath.utf8) }

        var totalBytes: UInt64 = 0
        var manifestFiles: [BundleManifestFileV1] = []
        var seenLeafDigests: Set<String> = []
        var leafRows: [DerivedRowEntry] = []

        for entry in collected {
            guard totalBytes <= quota.maxArtifactBytes else {
                throw ReviewV2Failure(receipt: .failure("gap", "Directory bundle exceeds blade maxArtifactBytes quota."))
            }
            let remaining = Int(min(quota.maxArtifactBytes - totalBytes, UInt64(Int.max)))
            let data: Data
            do {
                (data, _) = try ArtifactStore.readRegularFile(at: entry.entryURL.path, maxBytes: remaining)
            } catch ArtifactStore.Failure.objectTooLarge {
                throw ReviewV2Failure(receipt: .failure("gap", "Directory bundle exceeds blade maxArtifactBytes quota."))
            } catch ArtifactStore.Failure.corruptObject {
                throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: leaf '\(entry.relPath)' is no longer a regular file."))
            } catch let err as POSIXError where err.code == .ELOOP {
                throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: leaf '\(entry.relPath)' is a symlink."))
            }
            let actualSize = UInt64(data.count)
            if actualSize > 0 {
                guard faber_review_v2_quota_fits(totalBytes, actualSize, quota.maxArtifactBytes) == 1 else {
                    throw ReviewV2Failure(receipt: .failure("gap", "Directory bundle exceeds blade maxArtifactBytes quota."))
                }
            } else if quota.maxArtifactBytes == 0 {
                throw ReviewV2Failure(receipt: .failure("gap", "Directory bundle exceeds blade maxArtifactBytes quota."))
            }

            let leafMedia = Self.inferredLeafMediaType(for: entry.relPath)
            if let denied = Self.checkMagicGate(header: data.prefix(4096), mediaType: leafMedia, trusted: trusted) {
                throw ReviewV2Failure(receipt: .failure("denied", "Bundle leaf '\(entry.relPath)': \(denied)"))
            }

            let leafDigest = try artifacts.put(data)
            totalBytes += actualSize
            manifestFiles.append(BundleManifestFileV1(path: entry.relPath, bytes: data.count, sha256: leafDigest))
            if seenLeafDigests.insert(leafDigest).inserted {
                leafRows.append(DerivedRowEntry(digest: leafDigest, role: "bundle_leaf", mediaType: leafMedia, bytes: data.count))
            }
        }

        let totalInt = Int(clamping: totalBytes)
        let manifest = BundleManifestV1(files: manifestFiles, totalBytes: totalInt)
        let manifestData = Data(try encodeJSON(manifest).utf8)
        let manifestDigest = try artifacts.put(manifestData)
        let manifestMediaType = "application/vnd.faber.bundle-manifest.v1+json"
        return StoredSourceResult(
            digest: manifestDigest,
            totalBytes: totalInt,
            primaryDerivedRole: "bundle_manifest",
            primaryDerivedMediaType: manifestMediaType,
            primaryDerivedBytes: manifestData.count,
            derivedArtifacts: [
                ReviewDerivedArtifact(
                    role: "source",
                    digest: manifestDigest,
                    mediaType: mediaType,
                    bytes: totalInt,
                    stream: totalInt > 262_144 ? "mediaURL" : nil
                ),
                ReviewDerivedArtifact(
                    role: "bundle_manifest",
                    digest: manifestDigest,
                    mediaType: manifestMediaType,
                    bytes: manifestData.count
                ),
            ],
            leafDerivedRows: leafRows
        )
    }

    private func loadCachedViewIR(packet: ReviewPacketV2) -> ReviewViewIR? {
        guard let viewRef = packet.derivedArtifacts.first(where: { $0.role == "view_ir" }),
              let data = try? artifacts.read(viewRef.digest),
              let decoded = try? JSONDecoder().decode(ReviewViewIR.self, from: data) else {
            return nil
        }
        return decoded
    }

    private func renderView(
        blade: RegisteredBlade,
        packet: ReviewPacketV2,
        sourceURL: URL,
        viewMode: String?,
        actionId: String? = nil,
        entryMode: UInt64 = 1,
        singleBinding: Bool = true,
        magicOK: Bool = true
    ) throws -> ReviewViewIR {
        var params: [String: JSONValue] = [
            "sourcePath": .string(sourceURL.path),
            "packet": try JSONValue(encoding: packet),
        ]
        if let vm = viewMode { params["viewMode"] = .string(vm) }
        if let actionId, !actionId.isEmpty { params["actionId"] = .string(actionId) }
        let raw = try registry.admitAndInvoke(
            blade: blade,
            entryMode: entryMode,
            method: "render",
            params: params,
            singleBinding: singleBinding,
            magicOK: magicOK
        )
        let data = try JSONEncoder().encode(JSONValue.object(raw))
        return try JSONDecoder().decode(ReviewViewIR.self, from: data)
    }

    private func nextSequence(outputId: String) throws -> Int {
        let rows = try ledger.reviewTransaction {
            try ledger.query(sql(14), [outputId])
        }
        return (rows.first?.first.flatMap { $0 }.flatMap(Int.init) ?? 0) + 1
    }

    func enforceDerivedQuotaLocked(
        outputId: String,
        maxFolderBytes: UInt64,
        protectedPacketId: String? = nil,
        protectedDigests: Set<String> = []
    ) throws {
        let sumRows = try ledger.query(sql(24), [outputId])
        var used = sumRows.first?.first.flatMap { $0 }.flatMap(UInt64.init) ?? 0
        guard used > maxFolderBytes else { return }

        var guardPacketId = protectedPacketId
        var guardDigests = protectedDigests
        if guardPacketId == nil,
           let latestRaw = (try? ledger.query(sql(11), [outputId]))?.first?.first ?? nil,
           let latestPkt = try? JSONDecoder().decode(ReviewPacketV2.self, from: Data(latestRaw.utf8)) {
            guardPacketId = latestPkt.packetId
            guardDigests = Set([latestPkt.sourceRef.digest])
            for ref in latestPkt.derivedArtifacts where ref.role == "source" || ref.role == "view_ir" || ref.role == "bundle_manifest" {
                guardDigests.insert(ref.digest)
            }
        }

        while used > maxFolderBytes {
            let oldest = try ledger.query(sql(25), [outputId, "256"])
            var deletedInBatch = 0
            for row in oldest where used > maxFolderBytes {
                guard let digest = row[0], let pktId = row[1], let bStr = row[2], let b = UInt64(bStr) else { continue }
                if pktId == guardPacketId && guardDigests.contains(digest) {
                    continue
                }
                try ledger.query(sql(26), [digest, pktId])
                used = used > b ? used - b : 0
                deletedInBatch += 1
            }
            if deletedInBatch == 0 {
                break
            }
        }
    }

    private func loadLatestOrSpecificPacket(packetId: String?, outputId: String?) throws -> ReviewPacketV2? {
        let rows = try ledger.readOnlyQuery { () -> [[String?]] in
            if let pid = packetId { return try ledger.query(sql(13), [pid]) }
            if let oid = outputId { return try ledger.query(sql(11), [oid]) }
            return []
        }
        guard let raw = rows.first?.first ?? nil else { return nil }
        return try JSONDecoder().decode(ReviewPacketV2.self, from: Data(raw.utf8))
    }

    private func loadAnchors(outputId: String) throws -> [ReviewAnchorRecord] {
        let rows = try ledger.readOnlyQuery { try ledger.query(sql(16), [outputId]) }
        return rows.compactMap { row in
            guard row.count >= 10,
                  let aid = row[0], let oid = row[1], let pid = row[2], let rid = row[3],
                  let sch = row[4], let uri = row[5], let note = row[6], let kind = row[7],
                  let st = row[8], let tsStr = row[9], let ts = Int64(tsStr) else { return nil }
            return ReviewAnchorRecord(anchorId: aid, outputId: oid, packetId: pid, revisionId: rid,
                                      scheme: sch, uri: uri, note: note, kind: kind, status: st, createdAtMs: ts)
        }
    }

    private func loadDecisions(outputId: String) throws -> [ReviewDecisionRecord] {
        let rows = try ledger.readOnlyQuery { try ledger.query(sql(18), [outputId, "50"]) }
        return rows.compactMap { row in
            guard let s = row.first ?? nil else { return nil }
            return try? JSONDecoder().decode(ReviewDecisionRecord.self, from: Data(s.utf8))
        }
    }

    private func loadPatches(outputId: String) throws -> [ReviewPatchRecord] {
        let rows = try ledger.readOnlyQuery { try ledger.query(sql(20), [outputId, "50"]) }
        return rows.compactMap { row in
            guard let s = row.first ?? nil else { return nil }
            return try? JSONDecoder().decode(ReviewPatchRecord.self, from: Data(s.utf8))
        }
    }

    private func loadScars(outputId: String) throws -> [ReviewScarRecord] {
        let rows = try ledger.readOnlyQuery { try ledger.query(sql(22), [outputId, "50"]) }
        return rows.compactMap { row in
            guard let s = row.first ?? nil else { return nil }
            return try? JSONDecoder().decode(ReviewScarRecord.self, from: Data(s.utf8))
        }
    }

    static func sanitizedPythonEnvironment(from source: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env: [String: String] = [
            "PATH": source["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "PYTHONDONTWRITEBYTECODE": "1",
        ]
        for key in ["HOME", "FABER_HOME", "TMPDIR", "LANG", "LC_ALL"] {
            if let value = source[key], !value.isEmpty {
                env[key] = value
            }
        }
        return env
    }

    private func runPython(_ args: [String]) throws -> [String: JSONValue] {
        let result = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["python3"] + args,
            environment: Self.sanitizedPythonEnvironment(),
            timeout: 60,
            gracePeriod: 1.0,
            stderrRedactor: SafeSubprocess.defaultStderrRedactor
        )
        guard !result.timedOut else {
            throw ReviewV2Failure(receipt: .failure("failed", "hig_flywheel timed out after 60s"))
        }
        guard let decoded = try? JSONDecoder().decode(JSONValue.self, from: result.stdout),
              case .object(let obj) = decoded else {
            let errText = result.stderrTail ?? result.stderrString
            throw ReviewV2Failure(receipt: .failure("failed", "hig_flywheel returned invalid JSON: \(errText)"))
        }
        return obj
    }

    static func checkMagicGate(header: Data, mediaType: String, trusted: Bool) -> String? {
        let bytes = Array(header.prefix(4096))
        let packed: UInt32 = bytes.withUnsafeBufferPointer { ptr in
            faber_blade_magic_gate_v2(ptr.baseAddress, ptr.count, 0, trusted ? 2 : 0, 1, trusted ? 1 : 0)
        }
        let magic = packed >> 8
        let decision = packed & 0xFF
        if magic == 255 {
            return "Rejected fail-closed by faber_blade_magic_gate_v2: polyglot payload detected."
        }
        if decision != 5 && decision != 0 {
            return "Rejected fail-closed by faber_blade_magic_gate_v2 (magic=\(magic), decision=\(decision))."
        }
        let isExec = bytes.starts(with: [0x7F, 0x45, 0x4C, 0x46])
            || bytes.starts(with: [0xFE, 0xED, 0xFA, 0xCE])
            || bytes.starts(with: [0xFE, 0xED, 0xFA, 0xCF])
            || bytes.starts(with: [0xCF, 0xFA, 0xED, 0xFE])
            || bytes.starts(with: [0xCA, 0xFE, 0xBA, 0xBE])
            || bytes.starts(with: [0x4D, 0x5A])
            || bytes.starts(with: [0x23, 0x21])
        if isExec {
            return "Rejected fail-closed by faber_blade_magic_gate_v2: executable header is not an admissible review artifact."
        }
        let strictMagicMedia: Set<String> = [
            "image/png", "application/pdf", "audio/midi", "model/gltf-binary",
            "application/zip", "application/vnd.musicxml+zip",
        ]
        if decision == 0 && strictMagicMedia.contains(mediaType) {
            return "Rejected fail-closed by faber_blade_magic_gate_v2: bytes do not match declared media type '\(mediaType)'."
        }
        return nil
    }

    private func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(data: try encoder.encode(value), encoding: .utf8) ?? "{}"
    }

    static func parseFindings(_ raw: JSONValue?) -> (all: [ReviewFindingV2], capped: [ReviewFindingV2], truncated: Bool) {
        guard case .array(let items) = raw else { return ([], [], false) }
        var parsed: [ReviewFindingV2] = []
        var seenIds: Set<String> = []
        parsed.reserveCapacity(items.count)
        for (idx, item) in items.enumerated() {
            guard case .object(let obj) = item else { continue }
            let rawRuleId = str(obj["ruleId"])
            let rawId = str(obj["id"])
            let anchor = str(obj["anchor"])
            let baseId = (rawId?.isEmpty == false ? rawId : nil) ?? (rawRuleId?.isEmpty == false ? rawRuleId : nil) ?? "finding-\(idx + 1)"
            let id: String
            if seenIds.insert(baseId).inserted {
                id = baseId
            } else {
                let anchoredId = (anchor?.isEmpty == false) ? "\(baseId)@\(anchor!)" : "\(baseId)#\(idx + 1)"
                if seenIds.insert(anchoredId).inserted {
                    id = anchoredId
                } else {
                    let uniqueId = "\(anchoredId)#\(idx + 1)"
                    seenIds.insert(uniqueId)
                    id = uniqueId
                }
            }
            let ruleId = (rawRuleId?.isEmpty == false ? rawRuleId : nil) ?? rawId
            let severity = str(obj["severity"]) ?? "advisory"
            let message = str(obj["message"]) ?? str(obj["detail"]) ?? ""
            parsed.append(ReviewFindingV2(
                id: id,
                severity: severity,
                ruleId: ruleId,
                message: message,
                anchor: anchor,
                excerpt: str(obj["excerpt"]),
                line: int(obj["line"]),
                file: str(obj["file"]),
                remediation: str(obj["remediation"]),
                metric: obj["metric"]
            ))
        }
        if parsed.count > maxFindingsPerReceipt {
            return (parsed, Array(parsed.prefix(maxFindingsPerReceipt)), true)
        }
        return (parsed, parsed, false)
    }

    private static let maxBundleManifestBytes = 16 * 1024 * 1024

    private func stageCASBundleDirectory(packet: ReviewPacketV2) -> (tempDir: URL, bundleURL: URL)? {
        guard let manifestRef = packet.derivedArtifacts.first(where: { $0.role == "bundle_manifest" }) else {
            return nil
        }
        let manifestCap: Int
        if let declared = manifestRef.bytes {
            guard declared >= 0, declared <= Self.maxBundleManifestBytes else { return nil }
            manifestCap = declared
        } else {
            manifestCap = Self.maxBundleManifestBytes
        }
        guard let manifestBytes = try? artifacts.read(manifestRef.digest, maxBytes: manifestCap),
              let manifest = try? JSONDecoder().decode(ReviewBundleManifestV1.self, from: manifestBytes) else {
            return nil
        }
        let maxTotalBytes = max(packet.sourceRef.bytes, 0)
        var stagedBytes = 0
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cas-bundle-\(UUID().uuidString)", isDirectory: true)
        let rawTitle = packet.sourceTitle.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        let bundleName = (!rawTitle.isEmpty && rawTitle != "." && rawTitle != ".." && !rawTitle.contains("/") && !rawTitle.contains("\0"))
            ? rawTitle
            : "bundle"
        let bundleURL = tempDir.appendingPathComponent(bundleName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for file in manifest.files {
                guard !file.path.isEmpty,
                      !file.path.hasPrefix("/"),
                      !file.path.contains("\0"),
                      !file.path.split(separator: "/").contains("..") else {
                    try? FileManager.default.removeItem(at: tempDir)
                    return nil
                }
                let remaining = maxTotalBytes - stagedBytes
                guard file.bytes >= 0, file.bytes <= remaining else {
                    try? FileManager.default.removeItem(at: tempDir)
                    return nil
                }
                let leafBytes = try artifacts.read(file.sha256, maxBytes: file.bytes)
                guard leafBytes.count == file.bytes else {
                    try? FileManager.default.removeItem(at: tempDir)
                    return nil
                }
                stagedBytes += leafBytes.count
                let dest = bundleURL.appendingPathComponent(file.path)
                guard !FileManager.default.fileExists(atPath: dest.path) else {
                    try? FileManager.default.removeItem(at: tempDir)
                    return nil
                }
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try leafBytes.write(to: dest, options: .withoutOverwriting)
            }
            guard let recomputed = ReviewBundleManifestDigest.compute(
                directoryURL: bundleURL,
                maxFiles: Self.maxBundleFiles,
                maxTotalBytes: UInt64(max(packet.sourceRef.bytes, 0))
            ), recomputed.digest == packet.sourceRef.digest else {
                try? FileManager.default.removeItem(at: tempDir)
                return nil
            }
            return (tempDir: tempDir, bundleURL: bundleURL)
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            return nil
        }
    }

    private func stageCASBlobWithOriginalExtension(
        digest: String,
        sourceTitle: String?,
        mediaType: String
    ) -> (tempDir: URL, fileURL: URL)? {
        // Read strictly via ArtifactStore.read so SHA-256 integrity, O_NOFOLLOW, and regular-file checks run;
        // fail closed (return nil) on corruption or missing blob — never pass an unverified CAS path to a blade.
        guard let verifiedBytes = try? artifacts.read(digest) else {
            return nil
        }
        return Self.stageVerifiedBytes(verifiedBytes, digest: digest, sourceTitle: sourceTitle, mediaType: mediaType)
    }

    private static func stageVerifiedBytes(
        _ verifiedBytes: Data,
        digest: String,
        sourceTitle: String?,
        mediaType: String
    ) -> (tempDir: URL, fileURL: URL)? {
        let rawName = sourceTitle.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        let sanitizedBase: String
        if !rawName.isEmpty && rawName != "." && rawName != ".." && !rawName.contains("/") && !rawName.contains("\0") {
            sanitizedBase = rawName
        } else {
            let ext = Self.inferredExtension(for: mediaType)
            sanitizedBase = ext.isEmpty ? digest : "artifact.\(ext)"
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cas-rerender-\(UUID().uuidString.lowercased())", isDirectory: true)
        let destURL = tempDir.appendingPathComponent(sanitizedBase, isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try verifiedBytes.write(to: destURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: destURL.path)
            return (tempDir, destURL)
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            return nil
        }
    }

    private static func patchInputDigest(
        outputId: String,
        packetId: String?,
        revisionId: String?,
        bladeId: String,
        baseDigest: String,
        patchOp: String?,
        anchor: String?,
        patchParams: [String: JSONValue]?
    ) throws -> String {
        var payload: [String: JSONValue] = [
            "outputId": .string(outputId),
            "bladeId": .string(bladeId),
            "baseDigest": .string(baseDigest),
        ]
        if let packetId { payload["packetId"] = .string(packetId) }
        if let revisionId { payload["revisionId"] = .string(revisionId) }
        if let patchOp { payload["patchOp"] = .string(patchOp) }
        if let anchor { payload["anchor"] = .string(anchor) }
        if let patchParams { payload["patchParams"] = .object(patchParams) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return ArtifactStore.sha256(try encoder.encode(payload))
    }

    private static func inferredExtension(for mediaType: String) -> String {
        switch mediaType.lowercased() {
        case "text/markdown": return "md"
        case "text/plain": return "txt"
        case "text/x-diff", "text/x-patch": return "diff"
        case "image/png": return "png"
        case "image/svg+xml": return "svg"
        case "application/pdf": return "pdf"
        case "audio/midi": return "mid"
        case "audio/wav", "audio/x-wav": return "wav"
        case "application/vnd.ludus.score+json": return "score.json"
        case "application/vnd.recordare.musicxml+xml": return "musicxml"
        case "application/vnd.recordare.musicxml": return "mxl"
        case "application/vnd.faber.stage-mock+json": return "json"
        case "application/vnd.apple.icon": return "icon"
        case "application/json": return "json"
        default: return ""
        }
    }

    private static func inferredLeafMediaType(for relPath: String) -> String {
        switch URL(fileURLWithPath: relPath).pathExtension.lowercased() {
        case "png": return "image/png"
        case "pdf": return "application/pdf"
        case "mid", "midi": return "audio/midi"
        case "glb": return "model/gltf-binary"
        case "zip": return "application/zip"
        case "mxl": return "application/vnd.musicxml+zip"
        case "json": return "application/json"
        case "svg": return "image/svg+xml"
        case "md", "markdown": return "text/markdown"
        case "txt": return "text/plain"
        default: return "application/octet-stream"
        }
    }

    private static func str(_ v: JSONValue?) -> String? {
        if case .string(let s) = v { return s }
        return nil
    }

    private static func int(_ v: JSONValue?) -> Int? {
        switch v {
        case .integer(let n): return Int(exactly: n)
        case .unsigned(let n): return Int(exactly: n)
        case .number(let n): return n.isFinite ? Int(exactly: n) : nil
        default: return nil
        }
    }
}
