import FaberProtocol
import Testing

struct WorkbenchWorkflowTests {
    @Test func scopedRouteSelection() {
        let manifest = FaberManifest.starter
        let single = WorkbenchWorkflow.routes(manifest, targets: ["webDesktop"], desktops: [])
        #expect(single.ids.contains("settings"))
        let shared = WorkbenchWorkflow.routes(manifest, targets: ["webDesktop", "webPhone"], desktops: [])
        #expect(shared.ids == ["inbox"])
        #expect(WorkbenchWorkflow.selected("settings", sameScope: true, routes: shared).isEmpty)
        #expect(WorkbenchWorkflow.selected("settings", sameScope: false, routes: shared) == "inbox")
        #expect(WorkbenchWorkflow.routes(manifest, targets: [], desktops: []).ids.isEmpty)
        #expect(WorkbenchWorkflow.primary([(false, 900), (true, 800), (true, 810)]) == 2)
    }

    @Test func previewAndBrowser() {
        #expect(WorkbenchWorkflow.input(current: false, merge: true, count: 1) == .reject)
        #expect(WorkbenchWorkflow.input(current: true, merge: false, count: 128) == .cancel)
        #expect(WorkbenchWorkflow.change(current: false, ownsNew: true, prior: nil, next: "B") == .dispose)
        #expect(WorkbenchWorkflow.change(current: false, ownsNew: false, prior: nil, next: "B") == .ignore)
        #expect(WorkbenchWorkflow.change(current: true, ownsNew: false, prior: "A", next: "B") == .replace)
        let access = WorkbenchWorkflow.access(archived: true, board: "old", revision: true, frames: true,
            working: false, pin: false, history: false, draft: "old")
        #expect(access == .invalidDraft)
    }

    @Test func lifecycleAndRecovery() throws {
        #expect(!WorkbenchWorkflow.allows(.restart, busy: false, session: true))
        #expect(!WorkbenchWorkflow.allows(.startAll, busy: false, verified: false))
        #expect(WorkbenchWorkflow.allows(.startAll, busy: false, verified: true))
        #expect(!WorkbenchWorkflow.pinAllowed(applying: false, missingScene: false, epoch: false))
        var pending: Set<String> = ["removed"]
        let snapshot = try WorkbenchWorkflow.snapshot(pins: [], pending: &pending, pid: 1)
        #expect(snapshot == nil)
        #expect(pending.isEmpty)
    }
}
