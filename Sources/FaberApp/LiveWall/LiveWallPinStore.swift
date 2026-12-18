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
        pinnedIssues.append(issue)
        if note == nil {
            draftPinNote = ""
        }
        persistPinnedIssuesToSharedStore()
        return issue
    }

    func updatePinnedIssueNote(id: UUID, note: String) {
        guard let idx = pinnedIssues.firstIndex(where: { $0.id == id }) else { return }
        pinnedIssues[idx].note = note
        persistPinnedIssuesToSharedStore()
    }

    func removePinnedIssue(id: UUID) {
        pinnedIssues.removeAll { $0.id == id }
        persistPinnedIssuesToSharedStore()
    }

    func clearPinnedIssues() {
        pinnedIssues.removeAll()
        lastExportFeedback = nil
        persistPinnedIssuesToSharedStore()
    }

    private func persistPinnedIssuesToSharedStore() {
        let snapshot = pinnedIssues
        _ = try? sessionManager.liveWallStateStore.update { state in
            state.pinnedIssues = snapshot
        }
        lastWallStateModToken = sessionManager.liveWallStateStore.modificationToken()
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
