#if DirectStudio && !FABER_APP_STORE
import AppKit
import FaberRuntime
import Foundation
import FaberProtocol

// MARK: - Click-to-Pin Issues & Export

extension LiveWallViewModel {
    func pinnedIssues(for platform: LivePlatform) -> [PinnedIssue] {
        pinnedIssues.filter { LiveWallPolicy.visible(platform: $0.platform == platform, route: $0.routeId == selectedRouteId) }
    }

    @discardableResult
    func addPinnedIssue(
        platform: LivePlatform,
        normalizedX: Double,
        normalizedY: Double,
        note: String? = nil
    ) -> PinnedIssue? {
        let draft = LiveWallPolicy.draft(route: selectedRoute?.id, note: note, draft: draftPinNote, title: platform.shortTitle)
        let issue = PinnedIssue(
            routeId: draft.route,
            platform: platform,
            fixture: fixture.rawValue,
            theme: appearance,
            posture: posture.devicePosture,
            normalizedPoint: NormalizedSurfacePoint(x: normalizedX, y: normalizedY),
            note: draft.note
        )
        guard commitPins(consumeDraft: draft.consume, { $0.addPinnedIssue(issue) }) else { return nil }
        return issue
    }

    func updatePinnedIssueNote(id: UUID, note: String) {
        editPins(.update, id: id, note: note)
    }

    func removePinnedIssue(id: UUID) {
        editPins(.remove, id: id)
    }

    func clearPinnedIssues() {
        lastExportFeedback = nil
        editPins(.clear)
    }

    private func editPins(_ operation: LiveWallPolicy.Edit, id: UUID? = nil, note: String = "") {
        commitPins { state in
            let stored = state.pinnedIssues
            guard let plan = LiveWallPolicy.edits(operation, matches: stored?.map { $0.id == id }) else { return }
            state.pinnedIssues = zip(stored ?? [], plan).compactMap { issue, action in
                switch action {
                case .keep: return issue
                case .remove: return nil
                case .update:
                    var updated = issue
                    updated.note = note
                    return updated
                }
            }
        }
    }

    /// Apply only this edit to the current locked state. A GUI snapshot
    /// may be older than a concurrent CLI or MCP addition.
    @discardableResult
    private func commitPins(consumeDraft: Bool = false, _ edit: (inout LiveWallState) -> Void) -> Bool {
        var matched = false
        let receipt = writeWallState { state in
            matched = LiveWallPolicy.pinWrite(repoPath: state.repoPath, current: repoURL)
            guard matched else {
                throw NSError(domain: "Faber.LiveWall", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "The shared project changed. Reload it before editing pins."
                ])
            }
            edit(&state)
        }
        let action = LiveWallPolicy.pinReceipt(saved: receipt != nil, matched: matched, draft: consumeDraft)
        guard action != .reject, let receipt else { return false }
        pinnedIssues = receipt.normalizedPinnedIssues()
        if action == .consume { draftPinNote = "" }
        return true
    }

    func exportPinnedIssuesJSON() -> String {
        PinnedIssueExporter.exportJSON(app: manifest.app, issues: pinnedIssues)
    }

    func exportPinnedIssuesMarkdown() -> String {
        PinnedIssueExporter.exportMarkdown(app: manifest.app, issues: pinnedIssues)
    }

    @discardableResult
    func copyPinnedIssuesToPasteboard(format: PinnedIssueExportFormat? = nil) -> String {
        let fmt: PinnedIssueExportFormat = LiveWallPolicy.exportJSON(request: format.map { $0 == .json },
            preferred: exportFormat == .json) ? .json : .markdown
        let payload = (fmt == .json) ? exportPinnedIssuesJSON() : exportPinnedIssuesMarkdown()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(payload, forType: .string)
        lastExportFeedback = "Copied \(pinnedIssues.count) issue(s) as \(fmt.displayName)"
        return payload
    }
}
#endif
