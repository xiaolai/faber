import FaberProtocol
import Testing

struct WorkbenchWorkflowTests {
    @Test func pinSyncDistinguishesMissingReceiptsFromLocalVerification() {
        typealias Flow = WorkbenchWorkflow
        #expect(Flow.verifyRemote(connected: true, pending: false))
        #expect(!Flow.verifyRemote(connected: true, pending: true))
        #expect(!Flow.verifyRemote(connected: false, pending: false))
        #expect(Flow.acknowledge(current: true, present: true, expected: true, valid: false) == .report)
        #expect(Flow.acknowledge(current: false, present: true, expected: true, valid: false) == .ignore)
        #expect(Flow.acknowledge(current: true, present: false, expected: true, valid: true) == .ignore)
        #expect(Flow.acknowledge(current: true, present: true, expected: true, valid: true) == .apply)
    }

    @Test func comparisonSortsWithinDeviceClassAndKeepsExplicitCrossClassColumns() {
        let rows: [WorkbenchWorkflow.CompareCandidate] = [
            (.web, true, false, false, false), (.linux, false, true, false, false),
            (.android, true, false, true, false), (.ios, true, false, false, false),
            (.harmony, true, false, false, true), (.android, true, false, true, false)
        ]
        let mobile = WorkbenchWorkflow.comparison(rows, phone: true, cross: false)
        #expect(mobile.candidates == [3, 2, 5, 4, 0])
        #expect(mobile.columns == [3, 2, 5])
        #expect(mobile.focus == 2)
        let desktop = WorkbenchWorkflow.comparison(rows, phone: false, cross: true)
        #expect(desktop.focus == 1)
        #expect(desktop.columns == nil)
        let none = WorkbenchWorkflow.comparison([], phone: false, cross: false)
        #expect(none.focus == nil)
        #expect(none.columns == [])
        #expect(WorkbenchWorkflow.initialCapture(.harmony) == .sampledPreview)
        #expect(!WorkbenchWorkflow.restoreProject(explicit: true))
    }

    @Test func syncAndDispatchFailuresRemainVisible() {
        typealias Flow = WorkbenchWorkflow
        #expect(Flow.syncReply(current: false, failed: true) == .ignore)
        #expect(Flow.syncReply(current: true, ticket: false, failed: false) == .ignore)
        #expect(Flow.syncReply(current: true, failed: true) == .report)
        #expect(Flow.syncReply(current: true, failed: true, preserve: false) == .disconnect)
        #expect(Flow.changeStatus("settled", error: "failed") == .failed)
        #expect(Flow.changeStatus("unrecognized", error: nil) == .failed)
        #expect(Flow.changeStatus("sampled", error: nil) == .sampled)
        #expect(Flow.changeStatus("SETTLED", error: nil) == .settled)
        #expect(Flow.failure(remote: true, uncertain: false).issues)
        #expect(Flow.idle(asleep: false, frame: true, error: true) == .issues)
    }

    @Test func hostEventBoundaries() {
        typealias Flow = WorkbenchWorkflow
        #expect(!Flow.acceptPinReply(current: false, identity: true, pending: true, present: true))
        #expect(!Flow.acceptPinReply(current: true, identity: true, pending: true, present: false))
        #expect(Flow.acceptPinReply(current: true, identity: true, pending: true, present: true))
        #expect(Flow.previewEffect(current: false, same: true, scroll: true, previous: true) == .reject)
        #expect(Flow.previewEffect(current: true, same: true, scroll: true, previous: true) == .merge)
        #expect(Flow.rebind(changed: true, media: true) == .clearMedia)
        #expect(Flow.rebind(changed: false, media: true) == .keep)
        #expect(Flow.workspace(icon: true, atlas: false) == .icon)
        #expect(Flow.workspace(icon: false, atlas: true) == .atlas)
        #expect(Flow.eraMatches(.macos, keys: ["apple"]))
        #expect(Flow.eraMatches(.ios, keys: ["apple"]))
        #expect(!Flow.eraMatches(.android, keys: ["apple"]))
        #expect([FaberPlatform.ios, .android, .harmony, .web, .linux].map(Flow.phoneRank) == [0, 1, 2, 3, 4])
        #expect(!Flow.removeColumn(count: 1, member: true))
        #expect(!Flow.removeColumn(count: 2, member: false))
        #expect(Flow.removeColumn(count: 2, member: true))
        #expect(Flow.focusRank(selected: true, frame: false, session: false) == 0)
    }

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
                    #expect(request.timeoutMs == 20_000)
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

extension WorkbenchWorkflowTests {
    @Test func pinSelectionUsesCaptureTransformAndExcludesHiddenLayers() throws {
        let frame = try InspectFrame(clean: .init(image: "a.png", px: [400, 320]), unit: .csspx,
                                     toPx: [2, 0, 0, 2, 20, 10], captureKind: .settledStill)
        let rect = try AgentRect(x: 2, y: 2, width: 10, height: 10)
        func node(_ index: Int) -> InspectNode {
            InspectNode(ref: "@e\(index)", role: "button", name: "Save", bounds: rect,
                        interactive: index == 5, enabled: true)
        }
        var nodes = (1...5).map(node)
        nodes[0].visible = false
        let observation = try InspectObservation(
            session: "s-pin", epoch: 1, snapshot: "pin", revision: 1, platform: .web,
            frame: frame, nodes: nodes, consistency: .instrumented, settle: .stable)
        let hit = WorkbenchWorkflow.pinSelection(in: observation, nx: 30.0 / 400, ny: 20.0 / 320)
        #expect(hit.nodes.compactMap(\.ref) == ["@e5", "@e2", "@e3"])
        #expect(hit.gap == nil)
        let area = WorkbenchWorkflow.pinSelection(in: nil, nx: -1, ny: 2)
        #expect(area.nx == 0 && area.ny == 1 && area.nodes.isEmpty)
    }
}

extension WorkbenchWorkflowTests {
    @Test func assemblyUsesOneReproductionCommandAndOnlyHumansResolve() throws {
        func make(_ evidence: PinRecord.Evidence? = nil, note: String = "draft") throws -> PinRecord {
            try PinRecord.assemble(id: "pin-a", project: "p", session: nil, target: "it's", platform: .linux,
                device: .desktop, screen: "route $x",
                scenario: .init(name: "scene", appearance: "Light", type: "base", locale: "en", viewport: [800, 600]),
                desktopTitle: "Linux", appliedAppearance: "Dark", nx: 0.2, ny: 0.3, node: nil, rules: [],
                note: note, evidence: evidence)
        }
        let draft = try make(note: "  first\nsecond")
        let stored = try make(.init(node: "a", context: "b", digest: "hash"))
        #expect(draft.note == "first")
        #expect(draft.session == "offline-it's")
        #expect(stored.nodeCrop == "a" && stored.contextCrop == "b")
        #expect(stored.beforeSha256 == "hash")
        #expect(draft.reproduce == stored.reproduce)
        #expect(draft.reproduce.contains(#"--id 'it'\''s' --route 'route $x' --theme dark --width 800 --height 600"#))
        #expect(throws: (any Error).self) { try make(note: "not\0valid") }
        let verified = try #require(try stored.applying(.verified(.cleared, "after")))
        #expect(verified.status == .open)
        let resolved = try #require(try verified.applying(.resolved("now")))
        #expect(resolved.status == .resolved && resolved.resolvedSha == "after")
        #expect(try resolved.applying(.verified(.stillFailing, nil)) == nil)
        #expect(try resolved.applying(.resolved("later")) == nil)
    }
}

@Test func queueDoesNotSynthesizeInvalidScrollDeltas() throws {
    let action = try ActRequest.Action(op: .scroll, norm: [0.5, 0.5], delta: [32000, -33000])
    let plan = WorkbenchWorkflow.dispatch(current: true, same: true, action: action, previous: action, count: 1)
    #expect(plan.operation == .append)
    let small = try ActRequest.Action(op: .scroll, norm: [0, 0], delta: [1, 1])
    let merged = WorkbenchWorkflow.dispatch(current: true, same: true, action: small, previous: action, count: 1)
    #expect(merged.operation == .merge)
    #expect(merged.delta == [32001, -32999])
    #expect(WorkbenchWorkflow.dispatch(current: false, same: true, action: small, previous: small, count: 1).operation == .reject)
    #expect(WorkbenchWorkflow.resubscribe(media: "reset", last: "other", sampled: true) == .keep)
    #expect(WorkbenchWorkflow.resubscribe(media: "reset", last: "reset", sampled: true) == .sampled)
}

extension WorkbenchWorkflowTests {
    @Test func drainingDiscardsOnlyFailedSource() {
        #expect(WorkbenchWorkflow.drain(failure: true, same: true) == .drop)
        #expect(WorkbenchWorkflow.drain(failure: true, same: false) == .keep)
        #expect(WorkbenchWorkflow.drain(current: true, head: true) == .send)
        #expect(WorkbenchWorkflow.drain(current: false, head: true) == .drop)
        #expect(WorkbenchWorkflow.provision("INCOMPATIBLE"))
        #expect(!WorkbenchWorkflow.provision("READY"))
    }
}

extension WorkbenchWorkflowTests {
    @Test func queuedPayloadsPreserveOrderAcrossSources() throws {
        var queue = PreviewPayloads<Int>()
        let scroll = try ActRequest.Action(op: .scroll, norm: [0, 0], delta: [2, 1])
        let tap = try ActRequest.Action(op: .tap, norm: [0, 0])
        #expect(queue.enqueue(tap, source: 1, current: true) == .append)
        #expect(queue.enqueue(scroll, source: 2, current: true) == .append)
        #expect(queue.enqueue(scroll, source: 2, current: true) == .merge)
        #expect(queue.enqueue(tap, source: 3, current: true) == .append)
        queue.failed(1)
        let first = queue.take()
        #expect(first?.0 == 2)
        #expect(first?.1.delta == [4, 2])
        #expect(queue.take()?.0 == 3)
        #expect(queue.take() == nil)
        for _ in 0..<128 {
            #expect(queue.enqueue(tap, source: 1, current: true) == .append)
        }
        #expect(queue.enqueue(tap, source: 1, current: true) == .cancel)
        #expect(queue.take() == nil)
    }
}

extension WorkbenchWorkflowTests {
    @Test func resetMaskRetainsNonMediaDiagnostic() {
        let reset = WorkbenchWorkflow.reset(changed: true, media: false)
        #expect(reset == [.media, .epoch, .observations, .scene, .settings])
        #expect(WorkbenchWorkflow.reset(changed: false, media: true).isEmpty)
        #expect(WorkbenchWorkflow.reset(changed: true, media: true).contains(.diagnostic))
        #expect(WorkbenchWorkflow.browser("WEB-Chrome") == "Google Chrome")
        #expect(WorkbenchWorkflow.browser("web-web-Safari") == nil)
        #expect(!WorkbenchWorkflow.recomputeSummary(0))
    }
}

extension WorkbenchWorkflowTests {
    @Test func pinUploadAndScreenPriority() {
        #expect(WorkbenchWorkflow.pinScreen(applied: "actual", selected: "requested", first: nil) == "actual")
        #expect(WorkbenchWorkflow.pinScreen(applied: nil, selected: "", first: nil) == "default")
        #expect(WorkbenchWorkflow.save(connected: true, session: false, resolved: true) == .resolve)
        #expect(WorkbenchWorkflow.save(connected: true, session: false, resolved: false) == .local)
        #expect(WorkbenchWorkflow.save(connected: true, session: true, resolved: false) == .add)
    }
}

extension WorkbenchWorkflowTests {
    @Test func projectReplacementAndSampleEvidence() {
        #expect(WorkbenchWorkflow.projectReset(primary: false, posture: true) == [.generation, .pins, .viewport, .review, .scope])
        #expect(WorkbenchWorkflow.cells(existing: true, declared: true, count: 2) == .keep)
        #expect(WorkbenchWorkflow.cells(existing: false, declared: true, count: 2) == .declared)
        #expect(WorkbenchWorkflow.cells(existing: false, declared: false, count: 9) == .samples(4))
        #expect(WorkbenchWorkflow.reviewDefaults.status == "INCOMPARABLE")
        #expect(!WorkbenchWorkflow.restore(saved: true, available: false))
    }
}

extension WorkbenchWorkflowTests {
    @Test func applicationAndDesktopOptions() {
        #expect(WorkbenchWorkflow.appRank(.ios, value: "app.example") == 2)
        #expect(WorkbenchWorkflow.appRank(.macos, value: "https://example.test") == nil)
        #expect(WorkbenchWorkflow.appRank(.macos, value: "app.Exe") == nil)
        #expect(WorkbenchWorkflow.appRank(.linux, value: "app.example") == nil)
        #expect(WorkbenchWorkflow.linuxPair(gnome: true, kde: false, validRoute: true) == .unavailable)
        #expect(WorkbenchWorkflow.linuxPair(gnome: true, kde: true, validRoute: false) == .reset)
        #expect(WorkbenchWorkflow.viewport(chosen: [], current: nil, fallback: [1280, 800]) == [1280, 800])
    }
}

extension WorkbenchWorkflowTests {
    @Test func externalSessionEpochAndObservation() {
        #expect(WorkbenchWorkflow.external(context: false, epoch: true, applying: false, matched: true, error: false) == .ignore)
        #expect(WorkbenchWorkflow.external(context: true, epoch: true, applying: false, matched: false, error: false) == .mismatch)
        #expect(WorkbenchWorkflow.external(context: true, epoch: true, applying: false, matched: true, error: false) == .inspect)
        #expect(WorkbenchWorkflow.observed(route: true, desktop: true, focused: true) == .target)
        #expect(WorkbenchWorkflow.outcome(remote: false, transport: true, ambiguous: false) == .uncertain)
    }
}
