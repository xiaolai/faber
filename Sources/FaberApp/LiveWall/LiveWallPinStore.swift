#if DirectStudio && !FABER_APP_STORE
import AppKit
import FaberRuntime
import Foundation

// MARK: - Click-to-Pin Issues & Export

extension LiveWallViewModel {
    func pinnedIssues(for platform: LivePlatform) -> [PinnedIssue] {
        pinnedIssues.filter { $0.platform == platform && $0.routeId == selectedRouteId }
    }

    @discardableResult
    func addPinnedIssue(
        platform: LivePlatform,
        normalizedX: Double,
        normalizedY: Double,
        note: String? = nil
    ) -> PinnedIssue {
        let trimmedDraft = draftPinNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveNote = (note ?? trimmedDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        let issue = PinnedIssue(
            routeId: selectedRoute?.id ?? "unknown",
            platform: platform,
            fixture: fixture.rawValue,
            theme: appearance,
            posture: posture.devicePosture,
            normalizedPoint: NormalizedSurfacePoint(x: normalizedX, y: normalizedY),
            note: effectiveNote.isEmpty ? "Visual issue pinned on \(platform.shortTitle)" : effectiveNote
        )
        if note == nil {
            draftPinNote = ""
        }
        commitPins { $0.addPinnedIssue(issue) }
        return issue
    }

    func updatePinnedIssueNote(id: UUID, note: String) {
        commitPins { state in
            guard let index = state.pinnedIssues?.firstIndex(where: { $0.id == id }) else { return }
            state.pinnedIssues?[index].note = note
        }
    }

    func removePinnedIssue(id: UUID) {
        commitPins { $0.pinnedIssues?.removeAll { issue in issue.id == id } }
    }

    func clearPinnedIssues() {
        lastExportFeedback = nil
        commitPins { $0.clearPinnedIssues() }
    }

    /// Apply only this edit to the current locked state. A GUI snapshot
    /// may be older than a concurrent CLI or MCP addition.
    private func commitPins(_ edit: (inout LiveWallState) -> Void) {
        do {
            let receipt = try sessionManager.liveWallStateStore.update(edit)
            pinnedIssues = receipt.normalizedPinnedIssues()
            // A writer can change the file immediately after the lock is
            // released. Leave its modification token for the next read.
            lastWallStateModToken = nil
        } catch {
            lastSessionError = error.localizedDescription
        }
    }

    func exportPinnedIssuesJSON() -> String {
        PinnedIssueExporter.exportJSON(app: manifest.app, issues: pinnedIssues)
    }

    func exportPinnedIssuesMarkdown() -> String {
        PinnedIssueExporter.exportMarkdown(app: manifest.app, issues: pinnedIssues)
    }

    @discardableResult
    func copyPinnedIssuesToPasteboard(format: PinnedIssueExportFormat? = nil) -> String {
        let fmt = format ?? exportFormat
        let payload = (fmt == .json) ? exportPinnedIssuesJSON() : exportPinnedIssuesMarkdown()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(payload, forType: .string)
        lastExportFeedback = "Copied \(pinnedIssues.count) issue(s) as \(fmt.displayName)"
        return payload
    }
}
#endif
