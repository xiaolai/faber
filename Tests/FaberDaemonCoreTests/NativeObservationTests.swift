import CoreGraphics
import FaberProtocol
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import FaberRuntime
@testable import FaberDaemonCore

/// Exercise the actual RPC router, live registry, artifact store, and SQLite
/// action ledger. Only the device boundary is replaced. No guest is launched.
@Suite("Native inspection and single-dispatch actions")
struct NativeObservationTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private final class Guest: NativeObservationDriver {
        struct State {
            var nativeID = "send"
            var containerID = "dialog"
            var dx = 0.0
            var scale = 2.0
            var offscreen = false
            var kind: CaptureKind = .sampledPreview
            var rotateNextFrame = false
            var transientRotation = false
            var frames = 0
            var treeReads = 0
            var dropReply = false
            var failInspectAfterSend = false
            var shiftOnSend: Double = 0.0
            var tickValues: [String]? = nil
            var tickNativeIDMatchesName = false
            var tickInteractive = false
            var tickFrameToggle = false
            var tickOutsideBadgeToggle = false
            var tail: [WebConsoleLine] = []
            var actions: [LiveInputAction] = []
        }
        private let states = Mutex<[String: State]>([:])
        let png = InMemoryWebTransport.solidPNG(width: 320, height: 240)
        private let rotated = InMemoryWebTransport.solidPNG(width: 240, height: 320)
        // Ticking StaticText node is at (10, 80, 80, 20) @ scale=2 -> pixel rect (20, 160, 160, 40) top-left.
        private let tickPNG1 = Guest.patchPNG(width: 320, height: 240, patch: CGRect(x: 30, y: 170, width: 12, height: 12))
        private let tickPNG2 = Guest.patchPNG(width: 320, height: 240, patch: CGRect(x: 36, y: 170, width: 12, height: 12))
        private let tickBadgePNG2 = Guest.patchPNG(
            width: 320, height: 240,
            patch: CGRect(x: 36, y: 170, width: 12, height: 12),
            extraBadge: CGRect(x: 240, y: 20, width: 4, height: 4)
        )

        private static func patchPNG(width: Int, height: Int, patch: CGRect, extraBadge: CGRect? = nil) -> Data {
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            // Flip to top-left origin so rects match RawAccessibilityNode / VisualDiffEngine pixel space.
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            ctx.fill(patch)
            if let extraBadge {
                ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
                ctx.fill(extraBadge)
            }
            let image = ctx.makeImage()!
            let data = NSMutableData()
            let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
            return data as Data
        }

        func update(_ id: String, _ change: (inout State) -> Void) {
            states.withLock { change(&$0[id, default: State()]) }
        }

        func state(_ id: String) -> State {
            states.withLock { $0[id, default: State()] }
        }

        func frame(_ session: LiveSession) throws -> NativeFrame {
            let index = updateReturningFrames(session.sessionId)
            let s = state(session.sessionId)
            if s.failInspectAfterSend && !s.actions.isEmpty {
                throw POSIXError(.ETIMEDOUT)
            }
            if s.tickFrameToggle {
                let evenFrame = s.tickOutsideBadgeToggle ? tickBadgePNG2 : tickPNG2
                return NativeFrame(png: index.isMultiple(of: 2) ? evenFrame : tickPNG1, scale: s.scale, captureKind: s.kind)
            }
            let rotated = (s.rotateNextFrame && index.isMultiple(of: 2)) || (s.transientRotation && index == 1)
            return NativeFrame(png: rotated ? self.rotated : png, scale: s.scale, captureKind: s.kind)
        }

        private func updateReturningFrames(_ id: String) -> Int {
            states.withLock {
                $0[id, default: State()].frames += 1
                return $0[id, default: State()].frames
            }
        }

        private func nextTreeReadIndex(_ id: String) -> Int {
            states.withLock {
                let idx = $0[id, default: State()].treeReads
                $0[id, default: State()].treeReads += 1
                return idx
            }
        }

        func tree(_ session: LiveSession) throws -> [RawAccessibilityNode] {
            let readIndex = nextTreeReadIndex(session.sessionId)
            let s = state(session.sessionId)
            if s.failInspectAfterSend && !s.actions.isEmpty {
                throw POSIXError(.ETIMEDOUT)
            }
            let button = RawAccessibilityNode(role: "button", name: "Send", nativeId: s.nativeID,
                x: 30 + s.dx, y: 30, width: 40, height: 32, hitX: 26 + s.dx, hitY: 28, hitWidth: 52, hitHeight: 40,
                interactive: true, enabled: true, visible: !s.offscreen)
            var children = [button]
            if let ticks = s.tickValues, !ticks.isEmpty {
                let value = ticks[readIndex % ticks.count]
                children.append(RawAccessibilityNode(
                    role: "StaticText", name: value, nativeId: s.tickNativeIDMatchesName ? value : "totp_countdown",
                    x: 10, y: 80, width: 80, height: 20,
                    interactive: s.tickInteractive, enabled: true, visible: true
                ))
            }
            return [.init(role: "group", name: session.sessionId, nativeId: s.containerID, x: 0, y: 0, width: 160, height: 120,
                          interactive: false, enabled: true, children: children)]
        }

        func logs(_ session: LiveSession) throws -> [WebConsoleLine] { state(session.sessionId).tail }

        func send(_ action: LiveInputAction, session: LiveSession) throws {
            update(session.sessionId) {
                $0.actions.append(action)
                if $0.shiftOnSend != 0 { $0.dx += $0.shiftOnSend }
            }
            if state(session.sessionId).dropReply { throw POSIXError(.ECONNRESET) }
        }
    }

    private struct Harness {
        let paths: DaemonPaths
        let runtime: RuntimeSessions
        let router: DaemonRouter
        let driver: Guest

        init(root: URL) throws {
            paths = .init(rootURL: root)
            driver = Guest()
            runtime = RuntimeSessions(paths: paths, nativeDriver: driver)
            router = try DaemonRouter(paths: paths, runtime: runtime)
        }

        func register(_ platform: FaberPlatform, id: String = "primary") throws -> Session {
            let device = "device-" + id
            let live = LiveSession(sessionId: id, platform: try #require(LivePlatform(rawValue: platform.rawValue)),
                                   device: device, posture: nil, host: "local", status: "running", startedAt: "")
            let records = try runtime.registrations() + [live]
            try JSONEncoder().encode(records).write(to: paths.rootURL.appending(path: "state/live-sessions.json"))
            return try router.ledger.startSession(targetId: id, platform: platform, device: device,
                                                  captureKind: .continuousVideo, sessionId: id)
        }

        func inspect(_ session: Session, som: Bool = false, interactive: Bool = false,
                     after: UInt64? = nil, limit: Int = 200) throws -> InspectObservation {
            let request = try InspectRequest(session: session.session, epoch: session.epoch, interactive: interactive,
                som: som, logs: after.map { .init(after: $0, limit: limit) }, timeoutMs: 5_000)
            return try router.handle("inspect", JSONValue(encoding: request)).decode(InspectObservation.self)
        }

        func tap(_ observation: InspectObservation, id: String = "a", thenInspect: Bool = false,
                 session: String? = nil, on replacement: DaemonRouter? = nil) throws -> ActReceipt {
            let request = try ActRequest(session: session ?? observation.session, epoch: observation.epoch,
                snapshot: observation.snapshot, actionId: id, action: .init(op: .tap, ref: "@e2"),
                timeoutMs: 5_000, thenInspect: thenInspect)
            return try (replacement ?? router).handle("act", JSONValue(encoding: request)).decode(ActReceipt.self)
        }
    }

    @Test("Every native platform preserves logical hit geometry and separate clean and marked artifacts",
          arguments: FaberPlatform.allCases.filter { $0 != .web })
    func nativeParity(_ platform: FaberPlatform) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(platform)
        h.driver.update(session.session) {
            $0.tail = [.init(level: "info", message: "first event")]
            $0.kind = platform == .harmony ? .sampledPreview : .continuousVideo
        }
        let observation = try h.inspect(session, som: true, interactive: true, after: 0)
        #expect(observation.platform == platform && observation.epoch == session.epoch)
        #expect(observation.consistency == .bracketed && observation.skewBoundMs != nil)
        #expect(observation.settle == .stable && observation.expiresInMs == 30_000)
        #expect(observation.frame.clean.px == [320, 240])
        #expect(observation.frame.toPx == [2, 0, 0, 2, 0, 0])
        #expect(observation.viewport?.width == 160 && observation.viewport?.height == 120)
        let units: [FaberPlatform: InspectFrame.Unit] = [.ios: .pt, .macos: .pt, .android: .dp,
                                                         .linux: .dip, .windows: .dip, .harmony: .vp]
        #expect(units[platform] == observation.frame.unit)
        #expect(observation.nodes.map(\.ref) == ["@e2"])
        #expect(observation.nodes.first?.parentRef == "@e1")
        #expect(observation.nodes.first?.nativeId == "send")
        #expect(observation.logs?.next == 1)
        let marked = try #require(observation.frame.som)
        #expect(marked.px == observation.frame.clean.px && marked.image != observation.frame.clean.image)
        let clean = try Data(contentsOf: URL(fileURLWithPath: observation.frame.clean.image))
        let annotated = try Data(contentsOf: URL(fileURLWithPath: marked.image))
        #expect(clean == h.driver.png && annotated != clean)
        let hash = try #require(try h.router.ledger.snapshotTreeSHA256(session: session.session, snapshot: observation.snapshot))
        let stored = try JSONDecoder().decode(InspectObservation.self, from: h.router.artifacts.read(hash))
        #expect(stored == observation)
        let receipt = try h.tap(observation, thenInspect: true)
        #expect(receipt.dispatch == .sent && receipt.settle == .stable)
        let next = try #require(receipt.observation)
        #expect(next.snapshot != observation.snapshot && next.nodes.map(\.ref) == ["@e1", "@e2"])
        #expect(try h.router.ledger.latestSnapshot(session: session.session) == next.snapshot)
        let replay = try h.tap(observation, thenInspect: true)
        #expect(replay.dispatch == .sent)
        #expect(h.driver.state(session.session).actions == [.tap(x: 52, y: 48, target: nil)])
    }

    @Test("Reused ordinal, bounds drift, visibility, changed scale and replacement guest reject dispatch",
          arguments: ["identity", "ancestor", "drift", "hidden", "scale", "registration", "superseded"])
    func stale(_ mutation: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.android)
        let observation = try h.inspect(session, interactive: mutation == "ancestor")
        switch mutation {
        case "ancestor": h.driver.update(session.session) { $0.containerID = "another-dialog" }
        case "identity": h.driver.update(session.session) { $0.nativeID = "replacement" }
        case "drift": h.driver.update(session.session) { $0.dx = 2.01 }
        case "hidden": h.driver.update(session.session) { $0.offscreen = true }
        case "scale": h.driver.update(session.session) { $0.scale = 3 }
        case "registration":
            let replacement = LiveSession(sessionId: session.session, platform: .android, device: "replacement",
                                          posture: nil, host: "local", status: "running", startedAt: "")
            try JSONEncoder().encode([replacement]).write(to: root.appending(path: "state/live-sessions.json"))
        default: _ = try h.inspect(session)
        }
        do {
            _ = try h.tap(observation)
            Issue.record("Issued a stale guest action")
        } catch let error as AgentFailure {
            #expect(error.code == .staleRef && error.retry == .inspect)
        }
        #expect(h.driver.state(session.session).actions.isEmpty)
    }

    @Test("A dropped native reply remains OUTCOME_UNKNOWN after reopening SQLite")
    func lostReply() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.ios)
        let observation = try h.inspect(session)
        h.driver.update(session.session) { $0.dropReply = true }
        for attempt in 0...2 {
            let router = attempt == 2 ? try DaemonRouter(paths: h.paths, runtime: h.runtime) : h.router
            do {
                _ = try h.tap(observation, on: router)
                Issue.record("Lost acknowledgement was accepted")
            } catch let failure as AgentFailure {
                #expect(failure.code == .outcomeUnknown && failure.retry == .never)
            }
        }
        #expect(h.driver.state(session.session).actions.count == 1)
    }

    @Test("Repeated lines survive overlap, cursor pages and snapshots stay isolated between same-platform sessions")
    func logCursors() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let phone = try h.register(.android)
        let folded = try h.register(.android, id: "folded")
        let line = WebConsoleLine(level: "info", message: "duplicate")
        h.driver.update(phone.session) {
            $0.tail = [.init(level: "Bearer " + "fixture", message: "Bearer " + "fixture"), line, line]
        }
        h.driver.update(folded.session) { $0.tail = [.init(level: "debug", message: "other device")] }
        let a = try h.inspect(phone, after: 0, limit: 2)
        let b = try h.inspect(folded, after: 0)
        let first = try #require(a.logs)
        #expect(first.next == 2 && first.lines.map(\.seq) == [1, 2])
        #expect(first.lines.first?.message == "Bearer [REDACTED]")
        #expect(first.lines.first?.level == "Bearer [REDACTED]")
        #expect(b.logs?.lines.map(\.message) == ["other device"] && b.logs?.next == 1)
        #expect(a.nodes.first?.name == phone.session && b.nodes.first?.name == folded.session)
        do {
            _ = try h.tap(a, session: folded.session)
            Issue.record("Snapshot crossed guest sessions")
        } catch let failure as AgentFailure { #expect(failure.code == .staleRef) }
        h.driver.update(phone.session) { $0.tail = [line, line, .init(level: "info", message: "new")] }
        let page = try #require(try h.inspect(phone, after: first.next).logs)
        #expect(page.lines.map(\.message) == ["duplicate", "new"])
        #expect(page.next == 4 && page.lost == 0)
        #expect(try h.inspect(phone, after: page.next).logs?.lines.isEmpty == true)
        #expect(try h.inspect(phone, after: .max).logs?.next == UInt64.max)
        #expect(h.driver.state(phone.session).actions.isEmpty && h.driver.state(folded.session).actions.isEmpty)
        h.driver.update(phone.session) { $0.tail = (1...2_000).map { .init(level: "info", message: "event \($0)") } }
        let overrun = try #require(try h.inspect(phone, after: 0).logs)
        #expect(overrun.lines.count == 200 && overrun.lost == 4 && overrun.next == 204)
        #expect(try h.inspect(folded, after: 1).logs?.lines.isEmpty == true)
    }

    @Test("Linux stills need matching captures and a rotated frame cannot be graded")
    func linuxStills() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.linux)
        let live = try h.runtime.nativeGuest(session)
        #expect(try h.runtime.native.preview(live).captureKind == .settledStill)
        #expect(h.driver.state(session.session).frames == 2)
        #expect(try h.inspect(session).frame.captureKind == .settledStill)
        h.driver.update(session.session) { $0.rotateNextFrame = true }
        #expect(try h.runtime.native.preview(live).captureKind == .sampledPreview)
        let changed = try h.inspect(session)
        #expect(changed.frame.captureKind == .sampledPreview && !changed.isGradable)
    }

    @Test("A settled Harmony sample stays Sampled, then follows the actual source when consent changes")
    func captureKind() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.harmony)
        for kind in [CaptureKind.sampledPreview, .continuousVideo, .sampledPreview] {
            h.driver.update(session.session) { $0.kind = kind }
            let reply = try h.router.handle("target.set", .object(["session": .string(session.session)]))
            guard case .object(let fields) = reply, case .object(let results)? = fields["resultsBySession"],
                  case .object(let values)? = results[session.session] else {
                Issue.record("Missing target status")
                return
            }
            #expect(values["status"] == .string(kind == .sampledPreview ? "sampled" : "settled"))
            let current = try #require(try h.router.ledger.sessions().first)
            #expect(current.captureKind == kind)
            let observed = try h.inspect(current)
            #expect(observed.settle == .stable && observed.frame.captureKind == kind)
            #expect(h.router.media.hasFrame(session: current.session, generation: current.epoch))
        }
    }

    @Test("An inspection crossing a transient rotation acquires a complete new bracket without input")
    func transientRotation() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.ios)
        h.driver.update(session.session) { $0.transientRotation = true }
        let observed = try h.inspect(session)
        #expect(observed.isGradable && observed.frame.clean.px == [320, 240])
        let state = h.driver.state(session.session)
        #expect(state.frames == 4 && state.actions.isEmpty)
    }

    @Test("Rotation within an AX bracket cannot qualify as stable evidence")
    func rotation() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.ios)
        h.driver.update(session.session) { $0.rotateNextFrame = true }
        let observed = try h.inspect(session)
        #expect(observed.frame.clean.px == [240, 320])
        #expect(h.driver.state(session.session).frames == 4)
        #expect(observed.consistency == .unstable && observed.settle == .timeout && !observed.isGradable)
    }

    @Test("NativeObservations separates dispatched route from observed route and returns INCOMPARABLE when missing")
    func dispatchedVsObservedRoute() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.macos)
        let live = LiveSession(
            sessionId: session.session,
            platform: .macos,
            device: session.device,
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "",
            metadata: ["routeId": "studio.export-sheet", "fixture": "requested-only"]
        )
        let req = try InspectRequest(session: session.session, epoch: session.epoch, timeoutMs: 5_000)
        let obs = try h.runtime.native.inspect(req, live: live)
        // Dispatched LiveSession metadata["routeId"] MUST NEVER be copied into routeObserved.
        #expect(obs.routeObserved == nil)

        let report = h.runtime.native.evaluateScene(
            req,
            live: live,
            expectation: NativeSceneExpectation(
                expectedRoute: "studio.export-sheet",
                expectedFixture: "Exports SyntheticIcon (Light appearance)",
                expectedBundleID: "review.faber.app",
                expectedItemIDs: ["apple"],
                expectedSelectedIDs: ["apple"]
            )
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons.contains(.unknownRoute))
        #expect(report.incomparableReasons.contains(.unverifiedCleanLaunch))
        #expect(!report.isPass)
    }

    @Test("Wave 1: NativeObservations extracts foreground app/title across platforms and ignores desktop chrome")
    func extractForegroundMetadataAcrossPlatforms() throws {
        let chromeNode = InspectNode(
            ref: "@e1",
            role: "window",
            name: "Program Manager",
            bounds: try AgentRect(x: 0, y: 0, width: 1920, height: 1080),
            interactive: false,
            enabled: true
        )
        let appNode = InspectNode(
            ref: "@e2",
            role: "application",
            name: "Mochie",
            bounds: try AgentRect(x: 0, y: 0, width: 1280, height: 720),
            interactive: false,
            enabled: true
        )
        let winNode = InspectNode(
            ref: "@e3",
            role: "window",
            name: "Mochie — Studio",
            bounds: try AgentRect(x: 0, y: 0, width: 1280, height: 720),
            interactive: false,
            enabled: true
        )
        let winFG = NativeObservations.extractForeground(
            from: [chromeNode, appNode, winNode],
            evidence: nil,
            platform: .windows
        )
        #expect(winFG.app == "Mochie")
        #expect(winFG.windowTitle == "Mochie — Studio")

        // When macOS identity says another app is frontmost, never attribute target bundleId as foregroundApp.
        let occludedEvidence = NativeObservationMetadata(
            processIdentity: GuestProcessIdentity(
                bundleIdentifier: "com.lixiaolai.claviger",
                pid: 42,
                launchGeneration: "g1",
                executablePath: "/Applications/Claviger.app/Contents/MacOS/Claviger",
                binarySHA256: String(repeating: "b", count: 64),
                isFrontmost: false,
                foregroundWindowTitle: "Mochie",
                foregroundWindowOwnerPID: 99,
                foregroundWindowID: 7
            )
        )
        let macFG = NativeObservations.extractForeground(
            from: [chromeNode],
            evidence: occludedEvidence,
            platform: .macos
        )
        #expect(macFG.app == nil)
        #expect(macFG.windowTitle == "Mochie")
    }

    @Test("act --then-inspect marks effect verified when AX tree changes without failing --expect-route")
    func thenInspectVerifiesChangedTree() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.android)
        let before = try h.inspect(session, interactive: true)
        // Simulate UI state changing after dispatch (button shifts in response to tap).
        h.driver.update(session.session) { $0.shiftOnSend = 12 }
        let changed = try h.tap(before, id: "changed-tap", thenInspect: true)
        #expect(changed.dispatch == .sent)
        #expect(changed.effect == .verified)

        // With unchanged filtered prior inspect, effect must stay unverified (no false positive).
        h.driver.update(session.session) { $0.shiftOnSend = 0 }
        let after = try h.inspect(session, interactive: true)
        let unchanged = try h.tap(after, id: "unchanged-tap", thenInspect: true)
        #expect(unchanged.dispatch == .sent)
        #expect(unchanged.effect == .unverified)

        // With sub-2pt jitter (1.0pt), effect must stay unverified.
        h.driver.update(session.session) { $0.shiftOnSend = 1.0 }
        let jitterBefore = try h.inspect(session, interactive: true)
        let jitter = try h.tap(jitterBefore, id: "jitter-tap", thenInspect: true)
        #expect(jitter.dispatch == .sent)
        #expect(jitter.effect == .unverified)

        // Mismatched --expect-route must fail even when the AX tree genuinely changes.
        h.driver.update(session.session) { $0.shiftOnSend = 12 }
        let mismatchBefore = try h.inspect(session, interactive: true)
        let mismatchReq = try ActRequest(
            session: mismatchBefore.session, epoch: mismatchBefore.epoch,
            snapshot: mismatchBefore.snapshot, actionId: "mismatch-tap",
            action: .init(op: .tap, ref: "@e2"),
            expect: .init(route: "expected-other"), timeoutMs: 5_000, thenInspect: true
        )
        // With no observed route marker, expected route stays unverified (never falsely verified by tree shift).
        let mismatchReceipt = try h.router.handle("act", JSONValue(encoding: mismatchReq)).decode(ActReceipt.self)
        #expect(mismatchReceipt.dispatch == .sent)
        #expect(mismatchReceipt.effect == .unverified)
    }

    @Test("act --then-inspect settles immediately on ticking TOTP digits while staying unstable on real text or interactive mutations")
    func tickingDigitsSettleVsRealMutation() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.ios)
        // 1. Ticking non-interactive countdown/TOTP values with tiny pixel diff -> stable, .instrumented (not .unstable, not falsely .bracketed or .verified).
        h.driver.update(session.session) {
            $0.tickValues = ["29s", "28s"]
            $0.tickInteractive = false
            $0.tickFrameToggle = true
        }
        let clock = ContinuousClock()
        let start = clock.now
        let before = try h.inspect(session, interactive: true)
        let tickingReceipt = try h.tap(before, id: "tick-tap", thenInspect: true)
        let elapsed = start.duration(to: clock.now)
        #expect(elapsed < .seconds(2))
        #expect(tickingReceipt.dispatch == .sent)
        #expect(tickingReceipt.settle == .stable)
        #expect(tickingReceipt.effect == .unverified)
        let tickObs = try #require(tickingReceipt.observation)
        #expect(tickObs.consistency == .instrumented)
        #expect(tickObs.settle == .stable)
        #expect(tickObs.isGradable)

        #expect(NativeObservations.isDynamicTickText("123 456", "654 321"))
        #expect(NativeObservations.isDynamicTickText("0:29", "0:28"))
        #expect(NativeObservations.isDynamicTickText("Expires in 14s", "Expires in 13s"))
        #expect(!NativeObservations.isDynamicTickText("1", "2"))
        #expect(!NativeObservations.isDynamicTickText("Save", "Cancel"))

        // 2. Real mutation (non-tick text, bare integer count, or interactive control text changing) stays honestly unstable.
        for (values, interactive) in [(["Save", "Cancel"], false), (["1", "2"], false), (["29s", "28s"], true)] {
            h.driver.update(session.session) {
                $0.tickValues = values
                $0.tickInteractive = interactive
                $0.tickFrameToggle = true
            }
            let snapReq = try InspectRequest(session: session.session, epoch: session.epoch, timeoutMs: 120)
            let snap = try h.router.handle("inspect", JSONValue(encoding: snapReq)).decode(InspectObservation.self)
            let req = try ActRequest(
                session: snap.session, epoch: snap.epoch,
                snapshot: snap.snapshot, actionId: "mut-\(values[0])-\(interactive)",
                action: .init(op: .tap, ref: "@e2"), timeoutMs: 120, thenInspect: true
            )
            let res = try h.router.handle("act", JSONValue(encoding: req)).decode(ActReceipt.self)
            #expect(res.settle == .timeout)
            #expect(res.observation?.consistency == .unstable)
            #expect(res.observation?.isGradable == false)
        }

        // 3. WDA fallback countdown where nativeId equals name ("29s" -> "28s") still settles cleanly.
        h.driver.update(session.session) {
            $0.tickValues = ["29s", "28s"]
            $0.tickNativeIDMatchesName = true
            $0.tickInteractive = false
            $0.tickFrameToggle = true
        }
        let wdaBefore = try h.inspect(session)
        let wdaReceipt = try h.tap(wdaBefore, id: "wda-tick-tap", thenInspect: true)
        #expect(wdaReceipt.settle == .stable)
        #expect(wdaReceipt.effect == .unverified)
        #expect(wdaReceipt.observation?.consistency == .instrumented)

        // 4. Non-ticking unbracketed frame drift (identical AX, SSIM-similar moving pixels) MUST stay .unstable / ungradable.
        h.driver.update(session.session) {
            $0.tickValues = nil
            $0.tickNativeIDMatchesName = false
            $0.tickFrameToggle = true
            $0.tickOutsideBadgeToggle = false
        }
        let driftReq = try InspectRequest(session: session.session, epoch: session.epoch, timeoutMs: 120)
        let driftObs = try h.router.handle("inspect", JSONValue(encoding: driftReq)).decode(InspectObservation.self)
        #expect(driftObs.consistency == .unstable)
        #expect(!driftObs.isGradable)

        // 5. Ticking bounds locality: a tiny (<0.03%) badge flip outside the ticking clock/TOTP bounds
        // MUST NOT pass as tickingOnly = true even though global SSIM > 0.995.
        h.driver.update(session.session) {
            $0.tickValues = ["29s", "28s"]
            $0.tickNativeIDMatchesName = false
            $0.tickInteractive = false
            $0.tickFrameToggle = true
            $0.tickOutsideBadgeToggle = true
        }
        let outsideReq = try InspectRequest(session: session.session, epoch: session.epoch, timeoutMs: 120)
        let outsideObs = try h.router.handle("inspect", JSONValue(encoding: outsideReq)).decode(InspectObservation.self)
        #expect(outsideObs.settle == .timeout)
        #expect(outsideObs.consistency == .unstable)
        #expect(!outsideObs.isGradable)
    }

    @Test("Cleanly dispatched tap whose post-action capture throws returns dispatch=.sent unverified instead of OUTCOME_UNKNOWN")
    func cleanDispatchWithPostActionCaptureFailure() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.linux)
        let before = try h.inspect(session)
        h.driver.update(session.session) { $0.failInspectAfterSend = true }
        let receipt = try h.tap(before, id: "clean-send-failed-sample", thenInspect: true)
        #expect(receipt.dispatch == .sent)
        #expect(receipt.effect == .unverified)
        #expect(receipt.settle == .timeout)
        #expect(receipt.observation == nil)
        #expect(receipt.effectOutcome == "OUTCOME_UNKNOWN")
        #expect(h.driver.state(session.session).actions.count == 1)
    }

    @Test("Desktop act reconciles effectOutcome and explicit settleAllowLocalizedTick rejects large diffs without SSIM fallthrough")
    func desktopActReconcileAndSettleNoFallthrough() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try Harness(root: root)
        let session = try h.register(.macos)
        h.driver.update(session.session) { $0.shiftOnSend = 8 }
        let before = try h.inspect(session, interactive: true)
        let receipt = try h.tap(before, id: "desktop-tap-changed", thenInspect: true)
        #expect(receipt.dispatch == .sent)
        #expect(receipt.effectOutcome == "VERIFIED_EFFECT")

        // Confirm SessionStart decodes settle metadata cleanly (R1 #20 / R2 #7).
        let decodedStart = try JSONDecoder().decode(
            SessionStart.self,
            from: Data(#"{"targetId":"t","platform":"macos","settleIgnoreRegions":[{"x":0,"y":0,"width":20,"height":10}],"settleAllowLocalizedTick":true}"#.utf8)
        )
        #expect(decodedStart.settleAllowLocalizedTick == true)
        #expect(decodedStart.settleIgnoreRegions?.count == 1)

        // Confirm ActReceipt round-trips effectOutcome through SQLiteLedger replay (R2 #12).
        let replayReceipt = try h.router.handle("act", JSONValue(encoding: ActRequest(
            session: before.session,
            epoch: before.epoch,
            snapshot: before.snapshot,
            actionId: "desktop-tap-changed",
            action: .init(op: .tap, ref: "@e2"),
            timeoutMs: 5_000,
            thenInspect: true
        ))).decode(ActReceipt.self)
        #expect(replayReceipt.effectOutcome == "VERIFIED_EFFECT")

        // Confirm NativeObservations.similar directly rejects explicit ignore-region mismatch without SSIM fallthrough (R2 #19).
        let obsEngine = NativeObservations(
            store: try ArtifactStore(root: root.appendingPathComponent("sim-artifacts")),
            mobile: h.driver,
            desktop: h.driver
        )
        func makeSolidPNG(badgeColor: (UInt8, UInt8, UInt8)) throws -> Data {
            let w = 160, hh = 120
            var rgba = [UInt8](repeating: 240, count: w * hh * 4)
            for y in 40..<70 {
                for x in 40..<70 {
                    let i = (y * w + x) * 4
                    rgba[i] = badgeColor.0
                    rgba[i + 1] = badgeColor.1
                    rgba[i + 2] = badgeColor.2
                    rgba[i + 3] = 255
                }
            }
            let ctx = CGContext(
                data: &rgba, width: w, height: hh, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            let cg = ctx.makeImage()!
            let data = NSMutableData()
            let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, cg, nil)
            CGImageDestinationFinalize(dest)
            return data as Data
        }
        let pngA = try makeSolidPNG(badgeColor: (240, 240, 240))
        let pngB = try makeSolidPNG(badgeColor: (20, 20, 20))
        let simResult = try obsEngine.similar(
            pngA, pngB, px: [160, 120], scale: 1.0, tickingNodes: nil,
            extraIgnoreRegions: [SettleIgnoreRegion(x: 0, y: 0, width: 10, height: 10)],
            structuralStable: true
        )
        #expect(!simResult.stable)
    }
}
