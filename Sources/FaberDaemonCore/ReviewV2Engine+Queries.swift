import CryptoKit
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

extension ReviewV2Engine {
    func getPacket(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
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


    func getContext(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
        let res = try getPacket(request)
        guard res.ok, let pkt = res.packet else { return res }
        let openCount = res.anchors.filter { $0.status == "open" }.count
        let hint = "Resume \(pkt.bladeId) rev \(pkt.revisionId): \(openCount) open anchor(s), \(res.patches.filter(\.committed).count) committed human patch(es), latest check \(pkt.checkReceipts.first?.status.rawValue ?? "SKIPPED")."
        var out = res
        out.repairHint = hint
        return out
    }

    func listPackets() throws -> ReviewV2Receipt {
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

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func isMissingTableError(_ error: Error) -> Bool {
        error.localizedDescription.lowercased().contains("no such table")
    }

    func decodePacketsWithTimestamps(_ rows: [[String?]]) -> [(packet: ReviewPacketV2, createdAtMs: Int64)] {
        rows.compactMap { row in
            guard let json = row.first ?? nil,
                  let pkt = try? JSONDecoder().decode(ReviewPacketV2.self, from: Data(json.utf8)) else {
                return nil
            }
            let ts = (row.count > 1 ? row[1] : nil).flatMap(Int64.init) ?? 0
            return (pkt, ts)
        }
    }

    func getAttention() throws -> ReviewV2Receipt {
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

    struct MatchedOperationInfo {
        let operationId: String
        let patchId: String?
        let state: Int
        let createdAtMs: Int64
    }

    enum TraceLookupOutcome {
        case found(entry: (packet: ReviewPacketV2, createdAtMs: Int64), matchedBy: String, opInfo: MatchedOperationInfo?)
        case ambiguous(String)
        case notFound
    }

    func resolveRevisionEntries(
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

    func resolveOperationEntries(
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

    func getTrace(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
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


    func loadCachedViewIR(packet: ReviewPacketV2) -> ReviewViewIR? {
        guard let viewRef = packet.derivedArtifacts.first(where: { $0.role == "view_ir" }),
              let data = try? artifacts.read(viewRef.digest),
              let decoded = try? JSONDecoder().decode(ReviewViewIR.self, from: data) else {
            return nil
        }
        return decoded
    }

    func renderView(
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

    func nextSequence(outputId: String) throws -> Int {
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

    func loadLatestOrSpecificPacket(packetId: String?, outputId: String?) throws -> ReviewPacketV2? {
        let rows = try ledger.readOnlyQuery { () -> [[String?]] in
            if let pid = packetId { return try ledger.query(sql(13), [pid]) }
            if let oid = outputId { return try ledger.query(sql(11), [oid]) }
            return []
        }
        guard let raw = rows.first?.first ?? nil else { return nil }
        return try JSONDecoder().decode(ReviewPacketV2.self, from: Data(raw.utf8))
    }

    func loadAnchors(outputId: String) throws -> [ReviewAnchorRecord] {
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

    func loadDecisions(outputId: String) throws -> [ReviewDecisionRecord] {
        let rows = try ledger.readOnlyQuery { try ledger.query(sql(18), [outputId, "50"]) }
        return rows.compactMap { row in
            guard let s = row.first ?? nil else { return nil }
            return try? JSONDecoder().decode(ReviewDecisionRecord.self, from: Data(s.utf8))
        }
    }

    func loadPatches(outputId: String) throws -> [ReviewPatchRecord] {
        let rows = try ledger.readOnlyQuery { try ledger.query(sql(20), [outputId, "50"]) }
        return rows.compactMap { row in
            guard let s = row.first ?? nil else { return nil }
            return try? JSONDecoder().decode(ReviewPatchRecord.self, from: Data(s.utf8))
        }
    }

    func loadScars(outputId: String) throws -> [ReviewScarRecord] {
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

    func runPython(_ args: [String]) throws -> [String: JSONValue] {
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


    func encodeJSON<T: Encodable>(_ value: T) throws -> String {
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


    static func inferredExtension(for mediaType: String) -> String {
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

    static func inferredLeafMediaType(for relPath: String) -> String {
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

    static func str(_ v: JSONValue?) -> String? {
        if case .string(let s) = v { return s }
        return nil
    }

    static func int(_ v: JSONValue?) -> Int? {
        switch v {
        case .integer(let n): return Int(exactly: n)
        case .unsigned(let n): return Int(exactly: n)
        case .number(let n): return n.isFinite ? Int(exactly: n) : nil
        default: return nil
        }
    }
}
