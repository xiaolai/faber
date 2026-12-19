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
    ) -> PinnedIssue {
        let issue = PinnedIssue(
            routeId: selectedRoute?.id ?? "unknown",
            platform: platform,
            fixture: fixture.rawValue,
            theme: appearance,
            posture: posture.devicePosture,
            normalizedPoint: NormalizedSurfacePoint(x: normalizedX, y: normalizedY),
            note: LiveWallPolicy.pinNote(note, draft: draftPinNote, title: platform.shortTitle)
        )
        if note == nil {
            draftPinNote = ""
        }
        commitPins { $0.addPinnedIssue(issue) }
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
            var handled = false
            guard let stored = state.pinnedIssues else {
                if operation == .clear { state.pinnedIssues = [] }
                return
            }
            state.pinnedIssues = stored.compactMap { issue in
                switch LiveWallPolicy.pin(operation, matches: issue.id == id, handled: handled) {
                case .keep: return issue
                case .remove: return nil
                case .update:
                    handled = true
                    var updated = issue
                    updated.note = note
                    return updated
                }
            }
        }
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
