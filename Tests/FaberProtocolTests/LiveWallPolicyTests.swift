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
