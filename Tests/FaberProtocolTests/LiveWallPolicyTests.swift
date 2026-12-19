import FaberProtocol
import Foundation
import Testing

@Suite("Live wall policy through the Rust bridge")
struct LiveWallPolicyTests {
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
        #expect(!LiveWallPolicy.refresh(.input, success: false))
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
