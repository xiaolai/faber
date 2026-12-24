import FaberProtocol
import Foundation
import Testing
@testable import FaberRuntime

@Suite("Track A P0 Trust Defect Regression Witnesses (FaberRuntime)")
struct TrustP0RegressionTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("P0-1: effectiveSession clears sticky allowHostWindow when request passes false")
    func clearsStickyAllowHostWindowWhenFalse() throws {
        let dir = try makeTempDir("faber-p0-1")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sessionsURL = dir.appendingPathComponent("state/live-sessions.json")
        let runnersURL = dir.appendingPathComponent("config/runners.json")
        let store = LiveSessionStore(sessionsFileURL: sessionsURL, runnerRegistry: RunnerProfileRegistry.loadOrDefault(from: runnersURL))
        let sticky = LiveSession(
            sessionId: "macos-sticky-1",
            platform: .macos,
            device: "im.mochie.app",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-23T00:00:00Z",
            metadata: [
                "mode": "local-window",
                "allowHostWindow": "1",
                "bundleId": "im.mochie.app",
            ]
        )
        try store.mutateSessions { _ in [sticky] }

        let withoutConsent = try store.effectiveSession(
            for: .macos,
            sessionId: sticky.sessionId,
            host: nil,
            device: nil,
            allowHostWindow: false
        )
        #expect(withoutConsent.session.metadata["allowHostWindow"] == nil)

        // MacOSLiveAdapter must refuse host desktop access using that non-consented session.
        let mock = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) }
        let adapter = MacOSLiveAdapter(executor: mock)
        #expect(throws: LiveRuntimeError.self) {
            _ = try adapter.axTree(bundleId: "im.mochie.app", maxDepth: 4, session: withoutConsent.session)
        }

        // Explicit per-request consent still grants host window access.
        let withConsent = try store.effectiveSession(
            for: .macos,
            sessionId: sticky.sessionId,
            host: nil,
            device: nil,
            allowHostWindow: true
        )
        #expect(withConsent.session.metadata["allowHostWindow"] == "1")
    }

    @Test("P0-3: layout == two-pane requires real UI observation, never requested posture")
    func foldableLayoutAssertionNeverDerivesFromPosture() throws {
        let dir = try makeTempDir("faber-p0-3")
        defer { try? FileManager.default.removeItem(at: dir) }

        let unfolded = LiveSession(
            sessionId: "android-fold-1",
            platform: .android,
            device: "emulator-5554",
            posture: .unfolded,
            host: "local",
            status: "running",
            startedAt: "2026-12-23T00:00:00Z",
            metadata: [:]
        )

        let unverifiedContext = FlowAssertionContext(
            platform: .android,
            fromRoute: "home",
            toRoute: "home",
            actionKind: .posture,
            session: unfolded,
            theme: nil,
            screenshotPath: dir.appendingPathComponent("missing.png").path,
            captureBytes: 0,
            facts: [:]
        )
        let unobserved = LiveFlowRunner.evaluateFlowAssertion("layout == two-pane", context: unverifiedContext)
        #expect(unobserved.passed == false)
        #expect(unobserved.effect == "unverified")

        let singlePaneContext = FlowAssertionContext(
            platform: .android,
            fromRoute: "home",
            toRoute: "home",
            actionKind: .posture,
            session: unfolded,
            theme: nil,
            screenshotPath: dir.appendingPathComponent("missing.png").path,
            captureBytes: 0,
            facts: ["observedLayout": "single-pane"]
        )
        let contradicted = LiveFlowRunner.evaluateFlowAssertion("layout == two-pane", context: singlePaneContext)
        #expect(contradicted.passed == false)

        let twoPaneContext = FlowAssertionContext(
            platform: .android,
            fromRoute: "home",
            toRoute: "home",
            actionKind: .posture,
            session: unfolded,
            theme: nil,
            screenshotPath: dir.appendingPathComponent("missing.png").path,
            captureBytes: 0,
            facts: ["observedLayout": "two-pane"]
        )
        let observed = LiveFlowRunner.evaluateFlowAssertion("layout == two-pane", context: twoPaneContext)
        #expect(observed.passed == true)
    }
}
