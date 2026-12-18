import FaberCore
import FaberProtocol
import Foundation
import ImageIO
import Observation

/// One user-selected file. The revision and its rendered pixels always change together.
@MainActor @Observable
final class PNGReviewSession: Identifiable {
    struct Frame: Sendable {
        let revision: ReviewRevision
        let image: CGImage
    }

    let id = UUID()
    private let file: URL
    private let daemon: any PNGReviewClient
    private let canConnect: Bool
    private var openRequest: ReviewRequest?
    private var retryMark: ReviewRequest?
    private var heldRevisionID: String?
    private var cursor: Int?
    private var historyPages = 1
    private(set) var hasEarlierHistory = false
    private var previewStamp: Date?
    private var previewCheckedAt: Date?

    private(set) var frame: Frame?
    private(set) var output: ReviewOutput?
    private(set) var revisions: [ReviewRevision] = []
    private(set) var issues: [ReviewIssue] = []
    private(set) var replies: [ReviewEvent] = []
    private(set) var revoked = false
    private(set) var problem: String?
    private(set) var writeProblem: String?
    private(set) var busy = false
    private(set) var pin: CGPoint?
    var draft = ""
    var zoom: Double = 1

    var title: String { revoked ? "Access removed" : file.lastPathComponent }
    var previewOnly: Bool { output == nil && openRequest == nil && !revoked }
    var canEnableReview: Bool { canConnect && previewOnly }
    var hasDraft: Bool { pin != nil || !draft.isEmpty }
    var canLeave: Bool { !busy && !hasDraft }
    var hasNewer: Bool { output != nil && frame != nil && output?.revisionId != frame?.revision.id }
    var visibleIssues: [ReviewIssue] { issues.filter { $0.revisionId == frame?.revision.id } }

    init(file: URL, daemon: any PNGReviewClient,
         enableReview: Bool, canConnect: Bool = !WorkbenchMode.isAppStoreBuild) {
        self.file = file
        self.daemon = daemon
        self.canConnect = canConnect
        if enableReview { startReview() }
    }

    func startReview() {
        guard canEnableReview else { return }
        openRequest = ReviewRequest(op: .open, operationId: UUID().uuidString, path: file.path, following: true, foreground: true)
        problem = nil
        writeProblem = nil
    }

    func monitor() async {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        while !Task.isCancelled && !revoked {
            await refresh()
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    func refresh() async {
        guard !revoked else { return }
        if let openRequest {
            do {
                let result = try await daemon.review(openRequest)
                // A temporarily unreadable file can still have reviewable history on disk.
                guard accept(result) || result.code == "gap", let id = result.outputId else { return }
                self.openRequest = nil
                output = ReviewOutput(id: id, title: title, following: true, revisionId: result.revisionId)
                frame = nil
            } catch {
                // Only the initially selected file has a preview fallback. Never bypass a revoked grant.
                self.openRequest = nil
                writeProblem = "Review unavailable. Start the Faber daemon and enable review to add notes."
            }
        }
        guard let id = output?.id else {
            await refreshPreview()
            return
        }
        do {
            var needsHistory = true
            if let cursor {
                let status = try await daemon.review(ReviewRequest(op: .status, outputId: id))
                guard accept(status) else { return }
                needsHistory = cursor != status.cursor || issues.contains {
                    $0.agent != nil && ($0.expiresAt ?? 0) <= Date().timeIntervalSince1970
                }
            }
            if needsHistory {
                var snapshot = try await daemon.review(ReviewRequest(op: .get, outputId: id))
                guard accept(snapshot), let current = snapshot.outputs.first(where: { $0.id == id }) else { return }
                for _ in 1..<historyPages {
                    guard let offset = snapshot.nextOffset else { break }
                    let page = try await daemon.review(ReviewRequest(op: .get, outputId: id, offset: offset))
                    // An intervening write shifts page boundaries. Retry on the next tick.
                    guard accept(page), page.cursor == snapshot.cursor else { return }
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
                replies = snapshot.events.filter { $0.op == .reply || $0.op == .deliver }
            }
            problem = output?.problem
            let target = heldRevisionID ?? output?.revisionId
            guard let target, frame?.revision.id != target,
                  let revision = revisions.first(where: { $0.id == target }) else { return }
            let evidence = try await daemon.review(ReviewRequest(op: .evidence, outputId: id, revisionId: target))
            guard accept(evidence), let data = evidence.data else { return }
            let next = try await Self.decode(data, revision: revision)
            // A pointer down, edit or history selection during the read must win.
            guard !Task.isCancelled, !revoked, !hasDraft, (heldRevisionID ?? output?.revisionId) == target else { return }
            frame = next
        } catch {
            if !revoked { problem = "Unable to refresh the review. Retrying…" }
        }
    }

    private func refreshPreview() async {
        do {
            let file = self.file
            let digest = frame?.revision.digest
            let lastStamp = previewStamp
            let forceRead = previewCheckedAt.map { Date().timeIntervalSince($0) >= 5 } ?? true
            let result = try await Task.detached(priority: .utility) { () -> (Frame?, Date?)? in
                let url = file.deletingLastPathComponent().resolvingSymlinksInPath()
                    .appendingPathComponent(file.lastPathComponent)
                let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                if !forceRead, let stamp, lastStamp == stamp { return nil }
                let png = try ReviewPNG.read(url)
                guard digest != png.digest else { return (nil, stamp) }
                let revision = ReviewRevision(id: png.digest, outputId: "", digest: png.digest,
                                              width: png.width, height: png.height, sequence: 0)
                return (try await Self.decode(png.data, revision: revision), stamp)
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

    @concurrent private static func decode(_ data: Data, revision: ReviewRevision) async throws -> Frame {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == revision.width, image.height == revision.height else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Frame(revision: revision, image: image)
    }

    func loadEarlierHistory() {
        guard hasEarlierHistory else { return }
        hasEarlierHistory = false
        historyPages += 1
        cursor = nil
    }

    func hold() {
        if let frame { heldRevisionID = frame.revision.id }
    }

    func select(_ revision: ReviewRevision?) {
        guard canLeave, !revoked else { return }
        heldRevisionID = revision?.id
    }

    func placePin(_ point: CGPoint) {
        guard !busy, output != nil, frame != nil, !revoked else { return }
        hold()
        pin = CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
    }

    func clearDraft() {
        draft = ""
        pin = nil
        retryMark = nil
        writeProblem = nil
        if !hasNewer { heldRevisionID = nil }
    }

    func save() async {
        guard let output, let frame, !busy, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        hold()
        var request = ReviewRequest(op: .mark, operationId: retryMark?.operationId, outputId: output.id,
                                    revisionId: frame.revision.id, note: draft,
                                    x: pin.map { Double($0.x) }, y: pin.map { Double($0.y) }, zoom: zoom)
        if request != retryMark { request.operationId = UUID().uuidString }
        retryMark = request
        if await write(request) { clearDraft() }
    }

    func changeAccess(_ action: ReviewOp) async {
        guard let output, canLeave, [.stop, .follow, .revokeAccess].contains(action) else { return }
        let request = ReviewRequest(op: action, operationId: UUID().uuidString, outputId: output.id,
                                    foreground: action == .follow ? true : nil)
        if await write(request) {
            if action == .revokeAccess { removeAccess() }
            else { self.output?.following = action == .follow }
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
        if result.ok { return true }
        if result.code == "denied" {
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
