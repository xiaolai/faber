import CryptoKit
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

extension ReviewV2Engine {
    func runReadOnlyBladeAction(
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


    func markAnchor(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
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

    func recordDecision(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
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


    func promoteScar(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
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

}
