#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Control, media and storage share one session")
struct SessionRPCTests {
    let root = URL(fileURLWithPath: "/tmp/faber-\(UUID().uuidString)")

    @Test("Subscribing produces a real preview, then receives settled frames across generation changes")
    func preview() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let runtime = Surface(root: root)
        let service = try FaberDaemonService(paths: paths, runtime: runtime)
        try service.start()
        defer { service.stop() }
        let client = FaberDaemonClient(paths: paths, timeout: 2)
        let session = try open(client)
        let stream = try client.subscribe(session: session.session, codecPref: "png", maxFps: 30)
        defer { stream.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { stream.close() }
        let initial = try stream.readFrame()
        #expect(initial.header.generation == 1)
        #expect(initial.payload == runtime.png)
        let change: JSONValue = .object(["session": .string(session.session), "routeId": .string("home")])
        _ = try client.call("target.set", params: change)
        let frame = try stream.readFrame()
        #expect(frame.header.generation == 2)
        #expect(frame.header.flags.contains(.settled))
        let ledger = try SQLiteLedger(url: paths.databaseURL)
        let snapshot = try #require(try ledger.latestSnapshot(session: session.session))
        let digest = try #require(try ledger.snapshotCleanSHA256(session: session.session, snapshot: snapshot))
        #expect(try ArtifactStore(root: paths.artifactsURL).read(digest) == frame.payload)
        #expect(throws: AgentFailure.self) { try inspect(client, session) }
        #expect(throws: JSONRPCError.self) { try client.call("session.stop", params: change) }
        #expect(try ledger.sessions().count == 1)
    }

    @Test("The Workbench can listen before subscribing and receive multiple sessions without a client preface")
    func workbenchStream() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let service = try FaberDaemonService(paths: paths, runtime: Surface(root: root))
        try service.start()
        defer { service.stop() }
        let reader = try UnixSocket.connect(to: paths.mediaURL, timeout: 2)
        let client = FaberDaemonClient(paths: paths, timeout: 2)
        let phone = try open(client)
        let desktop = try client.call("session.start", params: .object([
            "targetId": .string("webDesktop"), "platform": .string("web")
        ])).decode(Session.self)
        for id in [phone.session, desktop.session] {
            _ = try client.call("media.subscribe", params: .object(["session": .string(id)]))
            #expect(try reader.readFrame().header.sessionHash == MediaFrameHeader.sessionHash(id))
        }
        _ = try inspect(client, phone)
        #expect(try reader.readFrame().header.sessionHash == MediaFrameHeader.sessionHash(phone.session))
        let dedicated = try client.subscribe(session: desktop.session)
        defer { dedicated.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { dedicated.close() }
        #expect(try dedicated.readFrame().header.sessionHash == MediaFrameHeader.sessionHash(desktop.session))
    }

    @Test("Replayed IDs, stale observations and lost dispatches survive the complete RPC path")
    func actions() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let runtime = Surface(root: root)
        let service = try FaberDaemonService(paths: paths, runtime: runtime)
        try service.start()
        defer { service.stop() }
        let client = FaberDaemonClient(paths: paths, timeout: 2)
        let session = try open(client)
        let observation = try inspect(client, session)
        func act(_ id: String) throws -> ActReceipt {
            let request = try ActRequest(session: session.session, epoch: session.epoch,
                                         snapshot: observation.snapshot, actionId: id,
                                         action: .init(op: .tap, xy: [0, 0]), timeoutMs: 100)
            return try client.call("act", params: JSONValue(encoding: request)).decode(ActReceipt.self)
        }
        #expect(try act("once") == act("once"))
        for _ in 1...2 {
            do {
                _ = try act("lost")
                Issue.record("Unknown action outcome was accepted")
            } catch let error as AgentFailure {
                #expect(error.code == .outcomeUnknown && error.retry == .never)
            }
        }
        _ = try inspect(client, session)
        do {
            _ = try act("old")
            Issue.record("A superseded snapshot was accepted")
        } catch let error as AgentFailure {
            #expect(error.code == .staleRef)
        }
        #expect(runtime.actions.withLock { $0 } == ["once", "lost"])
    }

    @Test("Evidence lost after dispatch stays unknown across daemon restarts, with no second dispatch")
    func evidenceLoss() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let runtime = Surface(root: root)
        let service = try FaberDaemonService(paths: paths, runtime: runtime)
        try service.start()
        defer { service.stop() }
        let client = FaberDaemonClient(paths: paths, timeout: 2)
        let session = try open(client)
        let observation = try inspect(client, session)
        let request = try ActRequest(session: session.session, epoch: session.epoch,
                                     snapshot: observation.snapshot, actionId: "lostCapture",
                                     action: .init(op: .tap, xy: [0, 0]), timeoutMs: 500, thenInspect: true)
        func checkUnknown() throws {
            do {
                _ = try client.call("act", params: JSONValue(encoding: request))
                Issue.record("A missing post-action capture was accepted")
            } catch let error as AgentFailure {
                #expect(error.code == .outcomeUnknown && error.retry == .never)
            }
        }
        try checkUnknown()
        service.stop()
        let reopened = try FaberDaemonService(paths: paths, runtime: runtime)
        try reopened.start()
        defer { reopened.stop() }
        try checkUnknown()
        let next = try ActRequest(session: session.session, epoch: session.epoch, snapshot: observation.snapshot,
                                  actionId: "preboot", action: .init(op: .tap, xy: [0, 0]), timeoutMs: 500)
        do {
            _ = try client.call("act", params: JSONValue(encoding: next))
            Issue.record("A new action reused a pre-boot snapshot")
        } catch let failure as AgentFailure {
            #expect(failure.code == .staleRef && failure.retry == .inspect)
        }
        #expect(runtime.actions.withLock { $0 } == ["lostCapture"])
    }

    @Test("RuntimeSessions drives isolated .web contexts via WebDriver with target.set, STALE_REF, and OUTCOME_UNKNOWN")
    func runtimeSessionsWebDriverBridge() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let transport = InMemoryWebTransport()
        let runtime = RuntimeSessions(paths: paths, webTransportFactory: { transport })
        let service = try FaberDaemonService(paths: paths, runtime: runtime)
        try service.start()
        defer { service.stop() }
        let client = FaberDaemonClient(paths: paths, timeout: 5)

        let desktop = try client.call("session.start", params: .object([
            "targetId": .string("webDesktop"), "platform": .string("web"),
            "baseURL": .string("http://fixture.test/desktop"), "viewport": .array([.integer(320), .integer(240)])
        ])).decode(Session.self)
        let phone = try client.call("session.start", params: .object([
            "targetId": .string("webPhone"), "platform": .string("web"),
            "baseURL": .string("http://fixture.test/phone"), "viewport": .array([.integer(180), .integer(320)])
        ])).decode(Session.self)
        #expect(desktop.captureKind == .sampledPreview)
        #expect(phone.captureKind == .sampledPreview)

        let dObs = try inspect(client, desktop)
        let pObs = try inspect(client, phone)
        #expect(dObs.frame.captureKind == .continuousVideo)
        #expect(pObs.frame.captureKind == .continuousVideo)
        #expect(dObs.consistency == .instrumented && dObs.settle == .stable)
        #expect(dObs.nodes.first?.role == "button")
        #expect(pObs.nodes.first?.name == "PhoneGo")
        #expect(await transport.launches() == 1)

        // target.set advances epoch and captures fresh observation
        let setReply = try client.call("target.set", params: .object([
            "session": .string(desktop.session), "theme": .string("dark")
        ]))
        guard case .object(let fields) = setReply,
              case .object(let results)? = fields["resultsBySession"],
              case .object(let desktopRes)? = results[desktop.session],
              let epochValue = desktopRes["epoch"] else {
            Issue.record("Missing resultsBySession epoch in target.set")
            return
        }
        let newEpoch: UInt64
        switch epochValue {
        case .unsigned(let value): newEpoch = value
        case .integer(let value): newEpoch = UInt64(value)
        default:
            Issue.record("Unexpected epoch type in target.set: \(epochValue)")
            return
        }
        #expect(newEpoch == desktop.epoch + 1)

        // Refresh observation at new epoch, then mutate DOM before act -> STALE_REF (no dispatch)
        let freshReq = try InspectRequest(session: desktop.session, epoch: newEpoch, timeoutMs: 2_000)
        let fresh = try client.call("inspect", params: JSONValue(encoding: freshReq)).decode(InspectObservation.self)
        try await transport.mutatePrimaryButton(session: desktop.session)
        let staleAct = try ActRequest(
            session: desktop.session, epoch: newEpoch, snapshot: fresh.snapshot,
            actionId: "web-stale-1", action: .init(op: .tap, ref: "@e1"), timeoutMs: 2_000
        )
        do {
            _ = try client.call("act", params: JSONValue(encoding: staleAct))
            Issue.record("Mutated DOM ref should fail with STALE_REF")
        } catch let failure as AgentFailure {
            #expect(failure.code == .staleRef && failure.retry == .inspect)
        }
        #expect(await transport.dispatches() == 0)

        // Dropped reply after dispatch -> OUTCOME_UNKNOWN with zero replay across retry
        let reinspected = try client.call("inspect", params: JSONValue(encoding: freshReq)).decode(InspectObservation.self)
        await transport.armDroppedReply(session: desktop.session)
        let dropAct = try ActRequest(
            session: desktop.session, epoch: newEpoch, snapshot: reinspected.snapshot,
            actionId: "web-drop-1", action: .init(op: .tap, ref: "@e1"), timeoutMs: 2_000
        )
        for _ in 0..<2 {
            do {
                _ = try client.call("act", params: JSONValue(encoding: dropAct))
                Issue.record("Dropped reply should fail with OUTCOME_UNKNOWN")
            } catch let failure as AgentFailure {
                #expect(failure.code == .outcomeUnknown && failure.retry == .never)
            }
        }
        #expect(await transport.dispatches() == 1)
    }

    private func open(_ client: FaberDaemonClient) throws -> Session {
        try client.call("session.start", params: .object(["targetId": .string("webPhone"), "platform": .string("web")]))
            .decode(Session.self)
    }

    private func inspect(_ client: FaberDaemonClient, _ session: Session) throws -> InspectObservation {
        let request = try InspectRequest(session: session.session, epoch: session.epoch, timeoutMs: 500)
        return try client.call("inspect", params: JSONValue(encoding: request)).decode(InspectObservation.self)
    }

    private final class Surface: SessionRuntime {
        let root: URL
        let actions = Mutex<[String]>([])
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        init(root: URL) { self.root = root }

        func start(_ request: SessionStart) throws -> LiveSession {
            LiveSession(sessionId: "s-" + request.targetId, platform: .web, device: nil, posture: .phone, host: "local",
                        status: "running", startedAt: "now")
        }
        func stop(_ session: Session) throws -> StopOutcome { throw JSONRPCError.offline("Guest refused shutdown") }
        func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate { TargetUpdate {} }
        func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation {
            let image = root.appendingPathComponent("frame.png")
            try png.write(to: image)
            let frame = try InspectFrame(clean: .init(image: image.path, px: [1, 1]), unit: .csspx,
                                         toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill)
            return try InspectObservation(session: session.session, epoch: session.epoch,
                snapshot: "p" + UUID().uuidString, revision: 1, platform: .web, frame: frame, nodes: [],
                consistency: .instrumented, settle: .stable)
        }
        func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt {
            actions.withLock { $0.append(request.actionId) }
            if request.actionId == "lost" { throw POSIXError(.ECONNRESET) }
            if request.actionId == "lostCapture" {
                let next = try inspect(InspectRequest(session: session.session, epoch: session.epoch, timeoutMs: 200),
                                       session: session)
                try FileManager.default.removeItem(atPath: next.frame.clean.image)
                return try ActReceipt(session: request.session, epoch: request.epoch, snapshot: request.snapshot,
                    actionId: request.actionId, dispatch: .sent, effect: .unverified, settle: .timeout, observation: next)
            }
            return try ActReceipt(session: request.session, epoch: request.epoch, snapshot: request.snapshot,
                                  actionId: request.actionId, dispatch: .sent, effect: .verified, settle: .stable)
        }
    }
}
#endif
