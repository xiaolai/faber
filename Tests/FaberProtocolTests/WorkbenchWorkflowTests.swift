import FaberProtocol
import Testing

struct WorkbenchWorkflowTests {
    @Test func synchronizationAndLifecycleEffects() {
        #expect(WorkbenchEffects.next(.enter, current: true, more: false, ready: false) == .list)
        #expect(WorkbenchEffects.next(.listed, current: true, more: false, ready: false) == .capabilities)
        #expect(WorkbenchEffects.next(.visiting, current: true, more: true, ready: true) == .visit)
        #expect(WorkbenchEffects.next(.visiting, current: true, more: false, ready: true) == .inspect)
        #expect(WorkbenchEffects.next(.visiting, current: true, more: false, ready: false) == .pins)
        #expect(WorkbenchEffects.next(.inspected, current: false, more: false, ready: true) == .finish)
        #expect(WorkbenchEffects.after(.stopped, current: true, ok: false, restart: true) == .reconcile)
        #expect(WorkbenchEffects.after(.stopped, current: true, ok: true, restart: true) == .restart)
        #expect(WorkbenchEffects.after(.subscribed, current: false, ok: true) == .discard)
        #expect(WorkbenchEffects.after(.provisioned, current: true, valid: false, ok: true) == .failed)
        #expect(WorkbenchEffects.after(.probed, current: true, ok: true, bound: true) == .online)
        #expect(WorkbenchEffects.failure(code: -32003, desktop: false, known: true) == nil)
    }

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

extension WorkbenchWorkflowTests {
    @MainActor
    @Test func failedInspectCannotGradeOrReportAStaleFailure() async {
        for invalidate in [true, false] {
            var calls: [String] = []
            var selected = true
            await WorkbenchWorkflow.refresh(session: "S", epoch: 2, current: { selected },
                displayed: { _ in false },
                inspect: { request in
                    calls.append(request.session)
                    selected = !invalidate
                    throw AgentContractError.invalid("missing")
                },
                grade: { _ in calls.append("grade"); return 1 },
                audit: { _ in calls.append("audit"); throw AgentContractError.invalid("unexpected") },
                showObservation: { _ in calls.append("observation") },
                showContrast: { _ in calls.append("contrast") },
                showAudit: { _ in calls.append("receipt") },
                report: { _, name in calls.append(name) })
            #expect(calls == (invalidate ? ["S"] : ["S", "inspect"]))
        }
    }

    @Test func delayedTargetAndMatrixResults() {
        #expect(WorkbenchWorkflow.receipt(current: true, received: true, failed: false, media: false,
                                          epoch: 2, incoming: 1) == .discard)
        #expect(WorkbenchWorkflow.matrix(sandbox: false, path: "faber.yaml", current: false,
                                         capture: false, verdict: "PASS") == .unavailable)
        #expect(WorkbenchWorkflow.matrix(sandbox: false, path: "faber.yaml", capture: true, verdict: "PASS") == .capture)
        #expect(WorkbenchWorkflow.matrix(sandbox: false, path: "faber.yaml") == .capture)
        #expect(WorkbenchWorkflow.matrix(sandbox: false, path: "faber.yaml", verdict: "FAIL") == .formal)
    }
}
