import FaberProtocol
import Foundation
import Testing

@Suite("Live wall policy through the Rust bridge")
struct LiveWallPolicyTests {
    @Test func projectAndWriteFailuresFenceEffects() {
        #expect(LiveWallPolicy.completion(.start, current: false, valid: true) == .stale)
        #expect(LiveWallPolicy.completion(.input, current: false, valid: false) == .stale)
        #expect(LiveWallPolicy.completion(.stop, current: true, valid: false) == .report)
        #expect(LiveWallPolicy.completion(.navigate, current: true, valid: true) == .apply([.route, .persist, .capture]))
        #expect(LiveWallPolicy.completion(.stop, current: true, valid: true) == .apply([.detach]))
        #expect(!LiveWallPolicy.begin(.start, busy: true, missing: false))
        #expect(LiveWallPolicy.begin(.stop, busy: false, missing: true))
        #expect(!LiveWallPolicy.receipt(ok: false, same: true))
        #expect(!LiveWallPolicy.receipt(ok: true, same: true, bytes: 0, path: "last"))
        #expect(!LiveWallPolicy.receipt(ok: true, same: false))
        #expect(!LiveWallPolicy.clearError(cleared: true, remaining: false, failed: true))
        #expect(LiveWallPolicy.clearError(cleared: true, remaining: false, failed: false))
        #expect(!LiveWallPolicy.directTap(direct: false, x: true, y: true))
        #expect(!LiveWallPolicy.directTap(direct: true, x: false, y: true))
        #expect(LiveWallPolicy.directTap(direct: true, x: true, y: true))
    }

    @Test func stateAndPinReceiptsRejectUntrustedSnapshots() {
        #expect(LiveWallPolicy.read(absent: true, decoded: false, supported: false) == .missing)
        #expect(LiveWallPolicy.read(absent: false, decoded: false, supported: false) == .reject)
        #expect(LiveWallPolicy.read(absent: false, decoded: true, supported: false) == .reject)
        #expect(LiveWallPolicy.read(absent: false, decoded: true, supported: true) == .existing)
        #expect(LiveWallPolicy.pinReceipt(saved: false, matched: true, draft: true) == .reject)
        #expect(LiveWallPolicy.pinReceipt(saved: true, matched: false, draft: true) == .reject)
        #expect(LiveWallPolicy.pinReceipt(saved: true, matched: true, draft: true) == .consume)
        #expect(!LiveWallPolicy.incoming(current: true, same: true, newer: false))
        #expect(LiveWallPolicy.incoming(current: true, same: false, newer: false))
    }

    @Test func localGuestAccountingAndErrorRecovery() {
        #expect(LiveWallPolicy.reservation(.web, preview: false, local: true, vm: false) == .webGuest)
        #expect(LiveWallPolicy.reservation(.web, preview: false, local: false, vm: false) == .none)
        #expect(LiveWallPolicy.reservation(.macos, preview: false, local: false, vm: true) == .none)
        #expect(LiveWallPolicy.reservation(.linux, preview: false, local: true, vm: true) == .platform)
        #expect(!LiveWallPolicy.runnersReady([(true, false), (true, true)]))
        #expect(LiveWallPolicy.runnersReady([(false, false), (true, true)]))
        #expect(LiveWallPolicy.clearFrame(failed: true, path: "last", bytes: 0, explicit: false) == .remove)
        #expect(LiveWallPolicy.clearFrame(failed: true, path: "last", bytes: 1, explicit: false) == .restore)
        #expect(!LiveWallPolicy.dismiss(platform: "web", structured: true, same: false, empty: true, legacy: nil))
        #expect(LiveWallPolicy.history(-1) == 0)
        #expect(LiveWallPolicy.history(.max) == 20)
    }

    @Test func backoffStopsAfterThreeTransportRetries() {
        let reset = POSIXError(.ECONNRESET)
        let delays = (0...3).map { LiveWallPolicy.backoff(reset, attempt: UInt64($0)) }
        #expect(delays == [250, 1000, 2250, nil])
        #expect(LiveWallPolicy.backoff(CancellationError(), attempt: 0) == nil)
    }

    @Test func cursorRejectsInvalidAndBoundaryMoves() {
        #expect(LiveWallPolicy.cursor(index: -1, count: 3, after: false, forward: true) == nil)
        #expect(LiveWallPolicy.cursor(index: 2, count: 3, after: true, forward: true) == nil)
        #expect(LiveWallPolicy.cursor(index: 0, count: 3, after: false, forward: false) == nil)
        #expect(LiveWallPolicy.cursor(index: 1, count: 3, after: false, forward: true) == 1)
        #expect(LiveWallPolicy.cursor(index: 1, count: 3, after: true, forward: true) == 2)
    }

    @Test func remoteTargetDoesNotRequireLocalVM() {
        #expect(LiveWallPolicy.missing(platform: .macos, implemented: true, available: false, host: "local"))
        #expect(!LiveWallPolicy.missing(platform: .macos, implemented: true, available: false, host: "remote.invalid"))
        #expect(LiveWallPolicy.toggle(selected: true, count: 1) == .none)
        #expect(LiveWallPolicy.toggle(selected: true, count: 2) == .remove)
    }
}

extension LiveWallPolicyTests {
    @Test func pinEditsAndTypedNotes() {
        #expect(LiveWallPolicy.pin(.update, matches: true, handled: true) == .keep)
        #expect(LiveWallPolicy.pin(.remove, matches: true, handled: true) == .remove)
        #expect(LiveWallPolicy.pinNote(nil, draft: " 注释 ", title: "Mac") == "注释")
        #expect(LiveWallPolicy.pinNote(" ", draft: "draft", title: "Mac") == "Visual issue pinned on Mac")
        #expect(LiveWallPolicy.pinNote("a\0b", draft: "", title: "") == "a\0b")
    }

    @Test func replacementAndNavigation() {
        #expect(!LiveWallPolicy.replace(current: .max, next: 0))
        #expect(LiveWallPolicy.replace(current: 8, next: 8))
        #expect(LiveWallPolicy.navigation(nil, current: "HTTP 500", previous: nil, loading: true) == .keep)
        #expect(LiveWallPolicy.navigation(nil, current: "Connection reset", previous: nil, loading: false) == .clear)
        #expect(LiveWallPolicy.navigation("A", current: "B", previous: nil, loading: false) == .report)
        #expect(LiveWallPolicy.bundle(.windows, custom: true) == .manifest)
        #expect(LiveWallPolicy.fileManifest("JsOn"))
    }
}

extension LiveWallPolicyTests {
    @Test func recoveryRequiresOwnershipAndTransportFailure() {
        let error = POSIXError(.ECONNRESET)
        guard case .retire = LiveWallPolicy.recovery(active: false, error: error, retries: 0),
              case .disconnect = LiveWallPolicy.recovery(active: true, error: CancellationError(), retries: 0),
              case .disconnect = LiveWallPolicy.recovery(active: true, error: error, retries: .max),
              case .retry(delay: 2250, count: 3) = LiveWallPolicy.recovery(active: true, error: error, retries: 2)
        else { Issue.record("Incorrect retry effect"); return }
        #expect(LiveWallPolicy.advance(.max, incoming: 0) == .max)
    }
}

extension LiveWallPolicyTests {
    @Test func sessionPlanAndPinEdits() {
        #expect(LiveWallPolicy.session(.macos) == [.available, .captureURL, .attach])
        #expect(LiveWallPolicy.session(.web) == [.available, .web, .captureURL])
        #expect(LiveWallPolicy.session(.windows, missing: true).isEmpty)
        #expect(LiveWallPolicy.completion(.input, current: true, valid: false) == .report)
        #expect(LiveWallPolicy.edits(.update, matches: [false, true, true]) == [.keep, .update, .keep])
        #expect(LiveWallPolicy.edits(.remove, matches: [true, false, true]) == [.remove, .keep, .remove])
        #expect(LiveWallPolicy.edits(.clear, matches: nil) == [])
        #expect(LiveWallPolicy.edits(.update, matches: nil) == nil)
        #expect(!LiveWallPolicy.exportJSON(request: false, preferred: true))
    }
}

extension LiveWallPolicyTests {
    @Test func draftAndFlowProjection() {
        let draft = LiveWallPolicy.draft(route: nil, note: nil, draft: " from draft ", title: "Mac")
        #expect(draft.route == "unknown")
        #expect(draft.consume)
        #expect(draft.note == "from draft")
        #expect(LiveWallPolicy.selection("", fallback: "home") == nil)
        #expect(LiveWallPolicy.selection(nil, fallback: "home") == "home")
        #expect(LiveWallPolicy.flow(ok: false, shot: true, error: false) == [.frame, .fallback])
        #expect(LiveWallPolicy.flow(ok: false, shot: false, error: true).isEmpty)
    }
}

extension LiveWallPolicyTests {
    @Test func webBaseAndRestoration() {
        #expect(LiveWallPolicy.launch(explicit: true, synced: false) == .explicit)
        #expect(LiveWallPolicy.launch(synced: true) == .ready)
        #expect(LiveWallPolicy.base(.macos, custom: "custom", session: "session", fallback: "fallback") == nil)
        #expect(LiveWallPolicy.base(.web, custom: nil, session: "session", fallback: "fallback") == "session")
        #expect(LiveWallPolicy.clamp(-2, count: 4) == 0)
        #expect(LiveWallPolicy.clamp(99, count: 4) == 3)
    }
}
