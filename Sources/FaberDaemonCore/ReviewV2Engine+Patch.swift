import CryptoKit
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

extension ReviewV2Engine {
    static func resolvePatchTarget(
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


    func runPatch(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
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


    static let maxBundleManifestBytes = 16 * 1024 * 1024

    func stageCASBundleDirectory(packet: ReviewPacketV2) -> (tempDir: URL, bundleURL: URL)? {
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

    func stageCASBlobWithOriginalExtension(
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

    static func stageVerifiedBytes(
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

    static func patchInputDigest(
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

}
