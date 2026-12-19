import FaberRust
import FaberProtocol
import Foundation
import Observation

/// One user-selected file. The revision and its rendered pixels always change together.
@MainActor @Observable
public final class ReviewSession<Image: Sendable>: Identifiable {
    public struct Frame: Sendable {
        public let revision: ReviewRevision
        public let image: Image
    }

    public let id = UUID()
    private let file: URL
    private let daemon: any PNGReviewClient
    private let canConnect: Bool
    private var openRequest: ReviewRequest?
    private var retryMark: ReviewRequest?
    private var heldRevisionID: String?
    private var cursor: Int?
    private var historyPages = 1
    public private(set) var hasEarlierHistory = false
    private var previewStamp: Date?
    private var previewCheckedAt: Date?

    public private(set) var frame: Frame?
    public private(set) var output: ReviewOutput?
    public private(set) var revisions: [ReviewRevision] = []
    public private(set) var issues: [ReviewIssue] = []
    public private(set) var replies: [ReviewEvent] = []
    public private(set) var revoked = false
    public private(set) var problem: String?
    public private(set) var writeProblem: String?
    public private(set) var busy = false
    public private(set) var pin: CGPoint?
    public var draft = ""
    public var zoom: Double = 1

    public var title: String { revoked ? "Access removed" : file.lastPathComponent }
    public var previewOnly: Bool { plan().preview }
    public var canEnableReview: Bool { plan().enable }
    public var hasDraft: Bool { pin != nil || !draft.isEmpty }
    public var canLeave: Bool { plan().leave }
    public var hasNewer: Bool { output != nil && frame != nil && output?.revisionId != frame?.revision.id }
    public var visibleIssues: [ReviewIssue] { issues.filter { $0.revisionId == frame?.revision.id } }

    private let decode: @Sendable (Data, ReviewRevision) async throws -> Image
    private var refreshing = false

    private func plan(cancelled: Bool = false, selected: Bool = false, moved: Bool = false,
                      expired: Bool = false, note: Bool = false, sameMark: Bool = false,
                      receipt: ReviewReceipt? = nil) -> ReviewSessionPolicy {
        ReviewSessionPolicy(revoked: revoked, opening: openRequest != nil, online: output != nil,
                            connectedBuild: canConnect, busy: busy, draft: hasDraft,
                            hasFrame: frame != nil, newer: hasNewer, held: heldRevisionID != nil,
                            earlier: hasEarlierHistory, cancelled: cancelled, selected: selected,
                            moved: moved, expired: expired, note: note, sameMark: sameMark,
                            denied: receipt?.code == "denied", ok: receipt?.ok == true,
                            gap: receipt?.code == "gap")
    }

    private var targetID: String? { plan().useHeld ? heldRevisionID : output?.revisionId }

    public init(file: URL, daemon: any PNGReviewClient,
                enableReview: Bool, canConnect: Bool,
                decode: @escaping @Sendable (Data, ReviewRevision) async throws -> Image) {
        self.decode = decode
        self.file = file
        self.daemon = daemon
        self.canConnect = canConnect
        if enableReview { startReview() }
    }

    public func startReview() {
        guard canEnableReview else { return }
        openRequest = ReviewRequest(op: .open, operationId: UUID().uuidString, path: file.path, following: true, foreground: true)
        problem = nil
        writeProblem = nil
    }

    public func monitor() async {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        while !Task.isCancelled && !revoked {
            await refresh()
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    public func refresh() async {
        let effect = faber_review_refresh_v1(revoked, refreshing, openRequest != nil, output != nil, cursor != nil)
        guard effect != 0 else { return }
        refreshing = true
        defer { refreshing = false }
        if effect == 1, let openRequest {
            do {
                let result = try await daemon.review(openRequest)
                // A temporarily unreadable file can still have reviewable history on disk.
                let opening = plan(receipt: result)
                _ = accept(result)
                guard opening.opened, let id = result.outputId else { return }
                self.openRequest = nil
                output = ReviewOutput(id: id, title: title, following: true, revisionId: result.revisionId)
                frame = nil
            } catch {
                // Only the initially selected file has a preview fallback. Never bypass a revoked grant.
                self.openRequest = nil
                writeProblem = "Review unavailable. Start the Faber daemon and enable review to add notes."
            }
        }
        let next = faber_review_refresh_v1(revoked, false, openRequest != nil, output != nil, cursor != nil)
        if next == 2 { await refreshPreview(); return }
        guard let id = output?.id else { return }
        do {
            var needsHistory = next == 4
            if next == 3, let cursor {
                let status = try await daemon.review(ReviewRequest(op: .status, outputId: id))
                guard acceptRead(status, output: id) else { return }
                let now = Date().timeIntervalSince1970
                let expired = issues.contains {
                    faber_review_expired_v1($0.agent != nil, $0.expiresAt ?? .nan, now)
                }
                needsHistory = plan(moved: cursor != status.cursor, expired: expired).reload
            }
            if needsHistory {
                var snapshot = try await daemon.review(ReviewRequest(op: .get, outputId: id))
                guard acceptRead(snapshot, output: id), let current = snapshot.outputs.first(where: { $0.id == id }) else { return }
                for _ in 1..<historyPages {
                    guard let offset = snapshot.nextOffset else { break }
                    let page = try await daemon.review(ReviewRequest(op: .get, outputId: id, offset: offset))
                    // An intervening write shifts page boundaries. Retry on the next tick.
                    guard acceptRead(page, output: id), plan(moved: page.cursor != snapshot.cursor, receipt: page).acceptPage else { return }
                    snapshot.revisions.insert(contentsOf: page.revisions, at: 0)
                    snapshot.issues.insert(contentsOf: page.issues, at: 0)
                    snapshot.events.insert(contentsOf: page.events, at: 0)
                    snapshot.nextOffset = page.nextOffset
                }
                hasEarlierHistory = snapshot.nextOffset != nil
                cursor = snapshot.cursor
                output = current
                revisions = snapshot.revisions
                issues = snapshot.issues
                replies = snapshot.events.filter { faber_review_reply_v1($0.op.tag) }
            }
            problem = output?.problem
            let target = targetID
            guard let target, frame?.revision.id != target,
                  let revision = revisions.first(where: { $0.id == target }) else { return }
            let evidence = try await daemon.review(ReviewRequest(op: .evidence, outputId: id, revisionId: target))
            guard acceptRead(evidence, output: id, revision: target), let data = evidence.data else { return }
            let next = try await Frame(revision: revision, image: decode(data, revision))
            // A pointer down, edit or history selection during the read must win.
            guard plan(cancelled: Task.isCancelled, selected: targetID == target).install else { return }
            frame = next
        } catch {
            if !revoked { problem = "Unable to refresh the review. Retrying…" }
        }
    }

    private func acceptRead(_ receipt: ReviewReceipt, output id: String, revision: String? = nil) -> Bool {
        let matches = receipt.outputId == id && (revision == nil || receipt.revisionId == revision)
        let accepted = accept(receipt)
        let valid = faber_review_advance_v1(output?.id == id, matches, accepted, Task.isCancelled)
        if accepted && !matches { problem = "Review response belongs to another output or revision." }
        return valid
    }

    private func refreshPreview() async {
        do {
            let file = self.file
            let decode = self.decode
            let digest = frame?.revision.digest
            let lastStamp = previewStamp
            let elapsed = previewCheckedAt.map { Date().timeIntervalSince($0) } ?? .infinity
            let result = try await Task.detached(priority: .utility) { () -> (Frame?, Date?)? in
                let url = file.deletingLastPathComponent().resolvingSymlinksInPath()
                    .appendingPathComponent(file.lastPathComponent)
                let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                guard faber_review_preview_v1(stamp != nil, stamp == lastStamp, elapsed) else { return nil }
                let png = try ReviewPNG.read(url)
                guard digest != png.digest else { return (nil, stamp) }
                let revision = ReviewRevision(id: png.digest, outputId: "", digest: png.digest,
                                              width: png.width, height: png.height, sequence: 0)
                return (try await Frame(revision: revision, image: decode(png.data, revision)), stamp)
            }.value
            guard previewOnly, !Task.isCancelled, let (next, stamp) = result else { return }
            previewStamp = stamp
            previewCheckedAt = .now
            if let next { frame = next }
            problem = nil
        } catch {
            previewStamp = nil
            if previewOnly { problem = error.localizedDescription }
        }
    }

    public func loadEarlierHistory() {
        guard plan().earlier else { return }
        hasEarlierHistory = false
        historyPages += 1
        cursor = nil
    }

    public func hold() {
        if let frame { heldRevisionID = frame.revision.id }
    }

    public func select(_ revision: ReviewRevision?) {
        guard plan().select else { return }
        heldRevisionID = revision?.id
    }

    public func placePin(_ point: CGPoint) {
        guard plan().pin else { return }
        hold()
        pin = CGPoint(x: faber_review_point_v1(point.x), y: faber_review_point_v1(point.y))
    }

    public func clearDraft() {
        draft = ""
        pin = nil
        retryMark = nil
        writeProblem = nil
        if !plan().keepHold { heldRevisionID = nil }
    }

    public func save() async {
        let note = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard plan(note: note).save, let output, let frame else { return }
        hold()
        var request = ReviewRequest(op: .mark, operationId: retryMark?.operationId, outputId: output.id,
                                    revisionId: frame.revision.id, note: draft,
                                    x: pin.map { Double($0.x) }, y: pin.map { Double($0.y) }, zoom: zoom)
        if !plan(note: note, sameMark: request == retryMark).reuse { request.operationId = UUID().uuidString }
        retryMark = request
        if await write(request) { clearDraft() }
    }

    public func changeAccess(_ action: ReviewOp) async {
        let effect = faber_review_amend_v1(action.tag, plan().changeAccess)
        guard let output, effect != 0 else { return }
        let request = ReviewRequest(op: action, operationId: UUID().uuidString, outputId: output.id,
                                    foreground: effect == 1 ? true : nil)
        if await write(request) {
            if effect == 3 { removeAccess() }
            else { self.output?.following = effect == 1 }
        }
    }

    private func write(_ request: ReviewRequest) async -> Bool {
        busy = true
        defer { busy = false }
        writeProblem = nil
        do {
            try request.validate()
            let result = try await daemon.review(request)
            return accept(result, writing: true)
        } catch let error as ReviewValidationError {
            writeProblem = error.localizedDescription
            return false
        } catch {
            if !revoked { writeProblem = "Couldn’t confirm the change. Try again." }
            return false
        }
    }

    private func accept(_ result: ReviewReceipt, writing: Bool = false) -> Bool {
        guard !revoked else { return false }
        let decision = plan(receipt: result)
        if decision.accept { return true }
        if decision.remove {
            removeAccess()
        } else {
            let reason = [result.message, result.recovery].filter { !$0.isEmpty }.joined(separator: " ")
            if writing { writeProblem = reason }
            else { problem = reason }
        }
        return false
    }

    private func removeAccess() {
        revoked = true
        cursor = nil
        hasEarlierHistory = false
        heldRevisionID = nil
        output = nil
        openRequest = nil
        frame = nil
        revisions = []
        issues = []
        replies = []
        problem = nil
        clearDraft()
    }
}
