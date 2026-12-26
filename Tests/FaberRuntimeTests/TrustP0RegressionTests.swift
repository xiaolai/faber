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

    @Test("Wave A: IOSLiveAdapter refuses sticky metadata allowHostWindow fallback when request consent is false")
    func iosAdapterRejectsStickyAllowHostWindow() throws {
        let sticky = LiveSession(
            sessionId: "ios-sticky-1",
            platform: .ios,
            device: "iPhone-16",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "2026-12-26T00:00:00Z",
            metadata: ["allowHostWindow": "1"]
        )
        let mock = MockCommandExecutor { spec in
            if spec.arguments.contains("list") {
                let json = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-0":[{"udid":"SIM-UDID-1","name":"iPhone-16","state":"Booted","isAvailable":true}]}}"#
                return RuntimeCommandOutput(exitCode: 0, stdoutString: json, stderrString: "")
            }
            if spec.arguments.contains("boot") || spec.arguments.contains("bootstatus") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "", stderrString: "")
            }
            return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "missing idb")
        }
        let adapter = IOSLiveAdapter(executor: mock)
        do {
            _ = try adapter.axTree(maxDepth: 4, allowHostWindow: false, session: sticky)
            Issue.record("Expected IOSLiveAdapter.axTree to refuse sticky metadata allowHostWindow fallback")
        } catch LiveRuntimeError.missingTool(let platform, let tool, let detail) {
            #expect(platform == .ios)
            #expect(tool == "idb")
            #expect(detail.contains("--allow-host-window"))
            let forbiddenHostTools: Set<String> = ["osascript", "screencapture", "open", "cliclick"]
            #expect(mock.executedSpecs.allSatisfy { spec in
                let base = URL(fileURLWithPath: spec.executable).lastPathComponent
                return !forbiddenHostTools.contains(base)
            }, "Unexpected host command: \(mock.executedSpecs.map(\.displayString))")
        }

        // Direct T2-3 kernel invariants (op: 0..=5).
        #expect(SessionAuthorityKernel.hostAuthorityDecision(
            opMutates: true,
            targetKind: .hostBound,
            sessionMetaAllowHost: true,
            reqExplicitHostConsent: false
        ) == .deny)
        #expect(SessionAuthorityKernel.hostAuthorityDecision(
            opMutates: false,
            targetKind: .hostBound,
            sessionMetaAllowHost: false,
            reqExplicitHostConsent: true
        ) == .host)
        #expect(SessionAuthorityKernel.nextSessionAllowHost(prevMetaAllowHost: true, reqExplicitHostConsent: false) == false)
        #expect(SessionAuthorityKernel.isLeaseExpired(nowTs: 100, expiresAt: 100) == true)
        #expect(SessionAuthorityKernel.isLeaseExpired(nowTs: 99, expiresAt: 100) == false)
        #expect(SessionAuthorityKernel.resourceReserve(capacity: UInt64.max, reserved: UInt64.max - 1, allocated: 2, request: 1) == 0)
        #expect(SessionAuthorityKernel.resourceReserve(capacity: 4, reserved: 1, allocated: 1, request: 2) == 2)
        #expect(SessionAuthorityKernel.wallProjCommitState(dbCommitted: true, dbNextState: 3, wallProjOk: false) == 2)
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
