import FaberRust
import Darwin
import Dispatch
import FaberCore
import FaberProtocol
import Foundation

/// The only file reference is the original local selection. Keep the canonical path
/// private even when exporting a review. Atomic replacement of the leaf is expected.
struct ReviewSource {
    let path: String
    let rootID: String
    var output: ReviewOutput

    static func open(_ path: String, following: Bool) throws -> Self {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        guard faber_flow_review_path_v1(path.hasPrefix("/"), !path.utf8.contains(0),
                                       !path.split(separator: "/").contains(".."),
                                       url.pathExtension.lowercased() == "png") else { throw ReviewFailure.invalid }
        // Foundation may shorten /private/var to the /var symlink, which the
        // descriptor-based reader must reject. Keep the actual canonical path.
        guard let canonical = realpath(url.deletingLastPathComponent().path, nil) else { throw ReviewFailure.denied }
        defer { free(canonical) }
        let parent = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        guard let identity = identity(parent) else { throw ReviewFailure.denied }
        return Self(path: parent.appendingPathComponent(url.lastPathComponent, isDirectory: false).path,
                    rootID: identity,
                    output: .init(id: UUID().uuidString, title: url.lastPathComponent,
                                  following: following, revisionId: nil))
    }

    var url: URL { URL(fileURLWithPath: path, isDirectory: false) }

    var authorized: Bool { Self.identity(url.deletingLastPathComponent()) == rootID }

    private static func identity(_ directory: URL) -> String? {
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        return "\(info.st_dev):\(info.st_ino)"
    }
}

struct ReviewFailure: Error, LocalizedError {
    let receipt: ReviewReceipt

    var errorDescription: String? { receipt.message }

    static let invalid = Self(receipt: .failure("invalidRequest", "Invalid review request.",
                                                recovery: "Check the fields for this operation with describe."))
    static let denied = Self(receipt: .failure("denied", "This output is unavailable or access was revoked.",
                                               recovery: "Explicitly open the PNG from an authorized folder."))
    static func conflict(_ message: String) -> Self {
        Self(receipt: .failure("conflict", message, recovery: "Read the current review and retry with a new operationId."))
    }
    static let gap = Self(receipt: .failure("gap", "The PNG is missing, incomplete, changed, or exceeds the size limit.",
                                           retry: true, recovery: "Save a complete PNG and observe again."))
    static let overBudget = Self(receipt: .failure("gap", "This review folder has reached its 2 GiB evidence budget.",
                                                  recovery: "Keep existing history and open new work in another folder."))
}

extension DaemonRouter {
    func review(_ value: JSONValue) throws -> JSONValue {
        guard let request = try? value.decode(ReviewRequest.self) else {
            return try JSONValue(encoding: ReviewFailure.invalid.receipt)
        }
        let receipt = ReviewEngine(ledger: ledger, artifacts: artifacts).run(request)
        return try JSONValue(encoding: receipt)
    }
}

/// Each request gets a consistent SQLite snapshot. Image I/O runs outside transactions.
/// A capture may publish only against the source and head it started from.
struct ReviewEngine {
    let ledger: SQLiteLedger
    let artifacts: ArtifactStore
    let profile = FaberRuntimeProfile.current.kind.rawValue

    // A call sees only the current owner and the requester. Preserve String equality
    // without assigning persistent numeric IDs or passing pointers across the ABI.
    private func lease(_ issue: ReviewIssue?, requester: String? = nil) throws -> FaberReviewLease {
        guard let issue else { return FaberReviewLease() }
        guard let generation = UInt64(exactly: issue.generation),
              let expiry = UInt64(exactly: ((issue.expiresAt ?? 0) * 1_000).rounded()) else {
            throw ReviewFailure.invalid
        }
        let owner: UInt64 = issue.agent.map { $0 == requester ? 1 : 2 } ?? 0
        return FaberReviewLease(owner: owner, generation: generation, expires_ms: expiry)
    }

    private func clockMillis() throws -> UInt64 {
        guard let value = UInt64(exactly: ledger.nowMs()) else { throw ReviewFailure.invalid }
        return value
    }

    private func fingerprint(_ hex: String) throws -> FaberReviewFingerprint {
        guard hex.utf8.count == 64 else { throw ReviewFailure.invalid }
        var remaining = hex[...]
        func word() throws -> UInt64 {
            guard let value = UInt64(remaining.prefix(16), radix: 16) else { throw ReviewFailure.invalid }
            remaining = remaining.dropFirst(16)
            return value
        }
        return try FaberReviewFingerprint(a: word(), b: word(), c: word(), d: word())
    }

    private func apply(_ request: ReviewRequest, agent: String, mark: inout ReviewIssue) throws {
        let opcode: Int
        switch request.op {
        case .claim: opcode = FABER_CLAIM
        case .renew: opcode = FABER_RENEW
        case .release: opcode = FABER_RELEASE
        case .reply: opcode = FABER_REPLY
        case .deliver: opcode = FABER_DELIVER
        default: throw ReviewFailure.invalid
        }
        let decision = try faber_review_apply_v1(
            lease(mark, requester: agent), clockMillis(), UInt32(opcode), 1, UInt64(request.generation ?? 0), 0)
        switch Int(decision.status) {
        case FABER_ACCEPTED: break
        case FABER_BUSY: throw ReviewFailure.conflict("The review issue already has a lease.")
        case FABER_STALE: throw ReviewFailure.conflict("The review lease expired or belongs to another claim.")
        default: throw ReviewFailure.invalid
        }
        guard let generation = Int(exactly: decision.lease.generation), decision.lease.owner <= 1 else {
            throw ReviewFailure.invalid
        }
        mark.agent = decision.lease.owner == 0 ? nil : agent
        mark.generation = generation
        mark.expiresAt = mark.agent == nil ? nil : Double(decision.lease.expires_ms) / 1_000
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try ledger.reviewTransaction {
            guard try ledger.supportsReviewSchemaLocked() else {
                throw ReviewFailure(receipt: .failure("unsupported", "This review database requires a different version.",
                                                      recovery: "Open it with a compatible Faber build."))
            }
            return try body()
        }
    }

    func run(_ request: ReviewRequest, automatic: Bool = false) -> ReviewReceipt {
        do { try request.validate() } catch { return ReviewFailure.invalid.receipt }
        do {
            let route = faber_review_route_v1(request.op.rawValue, automatic ? 1 : 0)
            guard route != 0 else { throw ReviewFailure.invalid }
            if route == 1 { return try read(request) }
            let digest = ArtifactStore.sha256(Data(try SQLiteLedger.json(request).utf8))
            if route == 2 {
                return try capture(request, digest: digest, automatic: automatic)
            }
            return try transaction {
                let source = try authorized(request.outputId, requireRoot: route != 4)
                if let result = try replay(request, digest: digest) { return result }
                return try mutate(request, digest: digest, source: source)
            }
        } catch let error as ReviewFailure {
            return error.receipt
        } catch {
            return .failure("failed", "Review storage is unavailable.", retry: true,
                            recovery: "Check local storage and retry the same request.")
        }
    }

    private func authorized(_ id: String?, requireRoot: Bool = true) throws -> ReviewSource {
        guard let id, let source = try ledger.reviewSource(id: id, profile: profile),
              faber_flow_review_root_v1(requireRoot, source.authorized) else { throw ReviewFailure.denied }
        return source
    }

    private func replay(_ request: ReviewRequest, digest: String) throws -> ReviewReceipt? {
        guard let key = request.operationId,
              let (id, savedDigest, result) = try ledger.reviewReplay(profile: profile, operation: key) else { return nil }
        let source = try authorized(id)
        let leased = faber_flow_review_lease_v1(result.issueId != nil, faber_review_route_v1(request.op.rawValue, 0) == 5)
        let issue = try result.issueId.flatMap { leased ? try ledger.reviewIssue($0, output: id) : nil }
        guard let generation = UInt64(exactly: result.generation ?? 0),
              let saved = UInt64(exactly: result.cursor),
              let cursor = UInt64(exactly: try ledger.reviewCursor(source.output.id)) else {
            throw ReviewFailure.invalid
        }
        let replay = try faber_review_replay_v1(
            lease(issue, requester: request.agent), clockMillis(), leased ? 1 : 0, generation,
            saved, cursor, fingerprint(savedDigest), fingerprint(digest))
        guard replay == 1 || replay == 2 else {
            throw ReviewFailure.conflict("The operationId already has another request.")
        }
        guard let event = result.events.first,
              faber_flow_review_match_v1(event.op == request.op, event.outputId == id, event.sequence == result.cursor)
        else { throw ReviewFailure.invalid }
        var receipt = result
        receipt.replayed = true
        receipt.current = replay == 2
        return receipt
    }

    private func read(_ request: ReviewRequest) throws -> ReviewReceipt {
        var receipt = try transaction { () throws -> ReviewReceipt in
            if request.op == .describe { return .descriptionReceipt }
            var result = ReviewReceipt()
            if request.op == .list {
                result.outputs = try ledger.reviewSources(profile: profile).filter(\.authorized).prefix(100).map(\.output)
                return result
            }
            let output = try authorized(request.outputId).output
            result.outputId = output.id
            result.revisionId = output.revisionId
            result.cursor = try ledger.reviewCursor(output.id)
            switch request.op {
            case .evidence:
                guard let id = request.revisionId, let revision = try ledger.reviewRevision(id, output: output.id)
                else { throw ReviewFailure.denied }
                result.revisionId = id
                result.revisions = [revision]
            case .events:
                let after = request.after ?? 0
                try ledger.reviewEvents(output: output.id, after: after, receipt: &result)
            case .get, .context, .export:
                result.outputs = [output]
                try ledger.reviewHistory(output: output.id, receipt: &result, offset: request.offset ?? 0)
                for index in result.issues.indices {
                    if try faber_review_active_v1(lease(result.issues[index]), clockMillis()) == 1 { continue }
                    result.issues[index].agent = nil
                    result.issues[index].expiresAt = nil
                }
            case .status:
                if output.foregroundOnly == true && output.following {
                    ledger.reviewActivity[output.id] = .now
                }
                result.outputs = [output]
            default: throw ReviewFailure.invalid
            }
            return result
        }
        if request.op == .evidence, let revision = receipt.revisions.first {
            guard let data = try? artifacts.read(revision.digest) else {
                throw ReviewFailure(receipt: .failure("gap", "The stored image is missing or damaged.",
                                                      recovery: "Restore the original PNG, then observe it again."))
            }
            _ = try transaction { try authorized(revision.outputId) }
            receipt.data = data
        }
        return receipt
    }

    private func mutate(_ request: ReviewRequest, digest: String, source: ReviewSource) throws -> ReviewReceipt {
        var output = source.output
        var issue: ReviewIssue?
        switch request.op {
        case .follow, .unfollow, .stop, .revokeAccess:
            let plan = try ReviewHistoryPlan(request, current: output, original: output)
            plan.apply(to: &output)
            try ledger.updateReviewOutput(output, revoked: plan.revoked)
            ledger.reviewActivity[output.id] = plan.refreshActivity ? .now : nil
        case .mark:
            // The producer may have kept an earlier revision on screen while typing.
            guard let id = request.revisionId, let note = request.note,
                  try ledger.reviewRevision(id, output: output.id) != nil else { throw ReviewFailure.denied }
            let mark = ReviewIssue(id: UUID().uuidString, revisionId: id, note: note,
                                   x: request.x, y: request.y, zoom: request.zoom)
            try ledger.insertReviewIssue(mark, output: output.id)
            issue = mark
        case .claim, .renew, .release, .reply, .deliver:
            guard let issueID = request.issueId, let agent = request.agent,
                  var mark = try ledger.reviewIssue(issueID, output: output.id) else { throw ReviewFailure.denied }
            try apply(request, agent: agent, mark: &mark)
            try ledger.updateReviewIssue(mark, output: output.id)
            issue = mark
        default: throw ReviewFailure.invalid
        }
        return try finish(request, digest: digest, output: output, issue: issue)
    }

    /// Append the event, the immutable operation receipt and any changed head together.
    private func finish(_ request: ReviewRequest, digest: String, output: ReviewOutput,
                        issue: ReviewIssue? = nil, revision: ReviewRevision? = nil,
                        result: ReviewReceipt = .init(), appendEvent: Bool = true, automatic: Bool = false) throws -> ReviewReceipt {
        var receipt = result
        receipt.outputId = output.id
        let plan = try ReviewReceiptPlan(request.op, cursor: ledger.reviewCursor(output.id),
                                         append: appendEvent, automatic: automatic)
        receipt.cursor = plan.cursor
        let emit = faber_flow_review_emit_v1(plan.includeOutput, issue != nil, revision != nil)
        if emit != 0 {
            receipt.outputs = [output]
            receipt.revisionId = plan.includeRevision ? issue?.revisionId ?? output.revisionId : nil
            receipt.issueId = issue?.id
            if emit == 2 || emit == 4, let issue {
                receipt.issues = [issue]
                receipt.generation = issue.generation
            }
            if emit == 3 || emit == 4, let revision { receipt.revisions = [revision] }
        }
        if appendEvent {
            let event = ReviewEvent(sequence: receipt.cursor, op: request.op, outputId: output.id,
                                    revisionId: result.ok ? receipt.revisionId : nil, issueId: issue?.id,
                                    note: result.ok ? request.note : result.message,
                                    agent: request.agent, digest: result.ok ? revision?.digest ?? request.digest : nil,
                                    code: result.ok ? nil : result.code)
            receipt.events = [event]
            try ledger.insertReviewEvent(event, profile: profile, operation: plan.saveOperation ? request.operationId : nil,
                                         digest: digest, receipt: receipt)
        }
        return receipt
    }

    private enum Capture {
        case replay(ReviewReceipt)
        case read(ReviewSource, isNew: Bool)
    }

    private func capture(_ request: ReviewRequest, digest: String, automatic: Bool) throws -> ReviewReceipt {
        let mode = faber_flow_review_capture_v1(automatic, request.op == .open, request.path != nil)
        let initial = try transaction { () throws -> Capture in
            if mode != 1, let receipt = try replay(request, digest: digest) { return .replay(receipt) }
            if mode == 2, let path = request.path {
                let selected = try ReviewSource.open(path, following: request.following ?? true)
                if let existing = try ledger.reviewSource(path: selected.path, rootID: selected.rootID, profile: profile) {
                    return .read(existing, isNew: false)
                }
                return .read(selected, isNew: true)
            }
            let source = try authorized(request.outputId)
            guard faber_flow_review_follow_v1(automatic, source.output.following) else { throw ReviewFailure.denied }
            return .read(source, isNew: false)
        }
        switch initial {
        case .replay(let receipt): return receipt
        case .read(let source, let isNew):
            var capture = snapshot(source, expected: request.digest)
            return try transaction {
                if mode != 1, let receipt = try replay(request, digest: digest) { return receipt }
                if case .success(let png) = capture,
                   try !ledger.reviewBudget(profile: profile, root: source.rootID, digest: png.digest,
                                            bytes: png.data.count, commit: true) {
                    capture = .failure(.overBudget)
                }
                var output: ReviewOutput
                let allowed = isNew && source.authorized
                let exists = try allowed && ledger.reviewSource(path: source.path, rootID: source.rootID, profile: profile) != nil
                switch faber_flow_review_source_v1(isNew, allowed, exists) {
                case 0: output = try authorized(source.output.id).output
                case 2: throw ReviewFailure.conflict("This file was opened concurrently.")
                case 3: output = source.output
                default: throw ReviewFailure.denied
                }
                let head = try output.revisionId.flatMap { try ledger.reviewRevision($0, output: output.id) }
                let png: ReviewPNG?
                let failure: ReviewFailure?
                switch capture {
                case .success(let image): (png, failure) = (image, nil)
                case .failure(let error): (png, failure) = (nil, error)
                }
                let plan = try ReviewHistoryPlan(request, current: output, original: source.output,
                                                 isNew: isNew, automatic: automatic, head: head,
                                                 capturedDigest: png?.digest, failure: failure)
                if isNew { try ledger.insertReviewSource(source, profile: profile) }
                let previous = output
                plan.apply(to: &output)
                var revision = head
                if plan.insertRevision {
                    guard let png else { throw ReviewFailure.invalid }
                    let next = ReviewRevision(id: UUID().uuidString, outputId: output.id,
                                              digest: png.digest, width: png.width, height: png.height,
                                              sequence: plan.sequence)
                    try ledger.insertReviewRevision(next)
                    output.revisionId = next.id
                    revision = next
                }
                output.problem = failure?.receipt.message
                if output != previous { try ledger.updateReviewOutput(output) }
                let receipt = try finish(request, digest: digest, output: output, revision: revision,
                                         result: failure?.receipt ?? ReviewReceipt(),
                                         appendEvent: plan.appendEvent, automatic: automatic)
                if request.op == .open {
                    ledger.reviewActivity[output.id] = plan.refreshActivity ? .now : nil
                }
                return receipt
            }
        }
    }

    private func snapshot(_ source: ReviewSource, expected: String?) -> Result<ReviewPNG, ReviewFailure> {
        do {
            let png = try ReviewPNG.read(source.url, expectedParent: source.rootID)
            let matches = expected.map { $0 == png.digest } ?? true
            let observed = faber_review_apply_v1(FaberReviewLease(), 0, UInt32(FABER_OBSERVE), 0, 0, matches ? 1 : 0)
            let accepted = observed.status == FABER_ACCEPTED && observed.observed == 1
            if !accepted {
                return .failure(.init(receipt: .failure("gap", "The observed PNG differs from the declared digest.",
                                                        retry: true, recovery: "Check the exported file and observe again.")))
            }
            // JSON-escaped base64 can exceed the frame limit even for an 8 MiB file.
            if png.data.count > 5 * 1024 * 1024,
               try JSONEncoder().encode(png.data).count > JSONRPCCodec.maxPayloadSize - 8192 {
                return .failure(.init(receipt: .failure("gap", "This PNG exceeds the evidence transport limit.",
                                                        recovery: "Export a smaller PNG and observe again.")))
            }
            let available = try transaction {
                try ledger.reviewBudget(profile: profile, root: source.rootID, digest: png.digest,
                                        bytes: png.data.count, commit: false)
            }
            guard available else { return .failure(.overBudget) }
            if (try? artifacts.read(png.digest)) == nil {
                guard try artifacts.put(png.data) == png.digest else { return .failure(.gap) }
            }
            return .success(png)
        } catch let error as ReviewPNG.Failure {
            return .failure(.init(receipt: .failure("gap", error.localizedDescription, retry: true,
                                                    recovery: "Save a complete PNG and observe again.")))
        } catch {
            return .failure(.init(receipt: .failure("gap", "Unable to read or preserve this PNG.", retry: true,
                                                    recovery: "Check the file, permissions and local disk space.")))
        }
    }

    func following() throws -> [ReviewSource] {
        try transaction {
            let cutoff = ContinuousClock.now - .seconds(3)
            ledger.reviewActivity = ledger.reviewActivity.filter { $0.value >= cutoff }
            return try ledger.reviewSources(profile: profile).filter {
                let output = $0.output
                let recent = ledger.reviewActivity[output.id] != nil
                return faber_review_watch_v1(output.following ? 1 : 0, output.foregroundOnly == true ? 1 : 0,
                                             recent ? 1 : 0) == 1
            }
        }
    }
}

/// One polling loop per daemon, independent of window count. Remains dormant
/// (zero idle timer wakeups) whenever no review source is actively following.
final class ReviewWatcher: @unchecked Sendable {
    private let engine: ReviewEngine
    private let queue = DispatchQueue(label: "faber.review", qos: .utility)
    private let stateLock = NSLock()
    private var timer: DispatchSourceTimer?
    // Only accessed on `queue`.
    private var stamps: [String: String] = [:]
    private var ticks = 0

    init(engine: ReviewEngine) {
        self.engine = engine
        if let sources = try? engine.following(), !sources.isEmpty {
            wake()
        }
    }

    deinit {
        goDormant()
    }

    var isActive: Bool {
        stateLock.withLock { timer != nil }
    }

    func wake() {
        stateLock.withLock {
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.setEventHandler { [weak self] in self?.poll() }
            source.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(20))
            source.activate()
            timer = source
        }
    }

    private func goDormant() {
        let existing: DispatchSourceTimer? = stateLock.withLock {
            let current = timer
            timer = nil
            return current
        }
        existing?.cancel()
    }

    private func poll() {
        guard let sources = try? engine.following() else { return }
        if sources.isEmpty {
            stamps.removeAll()
            ticks = 0
            goDormant()
            return
        }
        ticks = (ticks + 1) % 20
        let active = Set(sources.map(\.output.id))
        stamps = stamps.filter { active.contains($0.key) }
        for source in sources where source.authorized {
            let id = source.output.id
            var info = stat()
            var stamp: String?
            if lstat(source.path, &info) == 0 {
                stamp = "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec):\(info.st_ctimespec)"
            }
            if ticks != 0, stamp != nil, stamps[id] == stamp, source.output.problem == nil { continue }
            let result = engine.run(.init(op: .observe, operationId: UUID().uuidString, outputId: id), automatic: true)
            stamps[id] = result.ok ? stamp : nil
        }
    }
}
