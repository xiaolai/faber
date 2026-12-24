import AppKit
import Darwin
import FaberConformance
@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

/// Minimal real AF_UNIX server speaking the locked `faberd` JSON-RPC 2.0 (4B-BE) + token-bound `FBM1` (48B-LE) wire protocol.
private final class TestDaemonUnixServer: @unchecked Sendable {
    enum ActBehavior: Sendable {
        case success
        case dropSocketAfterDispatch
        case staleRef
        case outcomeUnknown
    }

    enum TargetSetBehavior: Sendable {
        case normal(unverifiedSettings: [String])
        case dropSocketAfterDispatch
    }

    let directoryURL: URL
    let controlSocketURL: URL
    let mediaSocketURL: URL

    private let controlFD: Int32
    private let mediaFD: Int32
    private let lock = NSLock()
    private var isStopped = false
    private var receivedMethods: [String] = []
    private var receivedInspectEpochs: [UInt64] = []
    private var receivedActCount = 0
    private var receivedTargetSetCount = 0
    private var pendingMediaTokens: [String: String] = [:]
    private var sessionMediaFDs: [String: Int32] = [:]
    private var webEpoch: UInt64 = 1
    private let samplePNG: Data
    private let inspectPayload: InspectObservation
    private let auditPayload: FaberProtocol.AuditReceipt

    var actBehavior: ActBehavior = .success
    var targetSetBehavior: TargetSetBehavior = .normal(unverifiedSettings: [])
    var dropStopReply = false
    var enforceInspectEpochMatch: Bool = false

    init(samplePNG: Data, inspectPayload: InspectObservation, auditPayload: FaberProtocol.AuditReceipt) throws {
        self.samplePNG = samplePNG
        self.inspectPayload = inspectPayload
        self.auditPayload = auditPayload

        // Unix socket paths have a 104-byte sun_path limit on macOS; keep path short in /tmp.
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let dir = URL(fileURLWithPath: "/tmp/fb-\(shortID)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.directoryURL = dir
        self.controlSocketURL = dir.appendingPathComponent("c.sock")
        self.mediaSocketURL = dir.appendingPathComponent("m.sock")

        self.controlFD = try Self.bindUnixListener(at: controlSocketURL.path)
        self.mediaFD = try Self.bindUnixListener(at: mediaSocketURL.path)

        startAcceptLoop()
    }

    deinit {
        stop()
    }

    func stop() {
        lock.lock()
        if isStopped {
            lock.unlock()
            return
        }
        isStopped = true
        let mediaClients = Array(sessionMediaFDs.values)
        sessionMediaFDs.removeAll()
        pendingMediaTokens.removeAll()
        lock.unlock()

        Darwin.close(controlFD)
        Darwin.close(mediaFD)
        for fd in mediaClients {
            Darwin.close(fd)
        }
        try? FileManager.default.removeItem(at: directoryURL)
    }

    var methodsCalled: [String] {
        lock.withLock { receivedMethods }
    }

    var inspectEpochsCalled: [UInt64] {
        lock.withLock { receivedInspectEpochs }
    }

    var actCount: Int {
        lock.withLock { receivedActCount }
    }

    var targetSetCount: Int {
        lock.withLock { receivedTargetSetCount }
    }

    var currentWebEpoch: UInt64 {
        lock.withLock { webEpoch }
    }

    func dropMedia(session: String) {
        if let fd = lock.withLock({ sessionMediaFDs.removeValue(forKey: session) }) {
            Darwin.close(fd)
        }
    }

    func pushMediaFrame(
        sessionId: String,
        captureKind: CaptureKind = .continuousVideo,
        generation: UInt64 = 1,
        seq: UInt64 = 1,
        width: UInt16 = 2,
        height: UInt16 = 2
    ) throws {
        let fd = lock.withLock { sessionMediaFDs[sessionId] ?? -1 }
        guard fd >= 0 else {
            throw NSError(domain: "TestDaemonUnixServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "No media client connected for \(sessionId)"])
        }
        let header = try MediaFrameHeader(
            codec: .png,
            captureKind: captureKind,
            flags: [.keyframe, .settled],
            sessionHash: MediaFrameHeader.sessionHash(sessionId),
            generation: generation,
            seq: seq,
            ptsNs: seq * 16_666_666,
            width: width,
            height: height,
            payloadLen: UInt32(samplePNG.count)
        )
        let bytes = try MediaFrameCodec.encode(MediaFrame(header: header, payload: samplePNG))
        try Self.writeAll(fd: fd, data: bytes)
    }

    private func startAcceptLoop() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while let self, !self.lock.withLock({ self.isStopped }) {
                var addr = sockaddr_un()
                var len = socklen_t(MemoryLayout<sockaddr_un>.size)
                let client = withUnsafeMutablePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.accept(self.controlFD, sa, &len)
                    }
                }
                if client < 0 { break }
                DispatchQueue.global(qos: .userInitiated).async {
                    self.handleControlClient(client)
                }
            }
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while let self, !self.lock.withLock({ self.isStopped }) {
                var addr = sockaddr_un()
                var len = socklen_t(MemoryLayout<sockaddr_un>.size)
                let client = withUnsafeMutablePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.accept(self.mediaFD, sa, &len)
                    }
                }
                if client < 0 { break }
                DispatchQueue.global(qos: .userInitiated).async {
                    self.handleMediaClient(client)
                }
            }
        }
    }

    private func handleMediaClient(_ fd: Int32) {
        var tokenBytes = [UInt8](repeating: 0, count: 36)
        var readTotal = 0
        while readTotal < 36 {
            let n = tokenBytes.withUnsafeMutableBytes { buf in
                Darwin.read(fd, buf.baseAddress!.advanced(by: readTotal), 36 - readTotal)
            }
            if n <= 0 {
                Darwin.close(fd)
                return
            }
            readTotal += n
        }
        let token = String(decoding: tokenBytes, as: UTF8.self)
        let session = lock.withLock { pendingMediaTokens.removeValue(forKey: token) }
        guard let session else {
            Darwin.close(fd)
            return
        }
        let previousFD = lock.withLock { () -> Int32? in
            let prev = sessionMediaFDs[session]
            sessionMediaFDs[session] = fd
            return prev
        }
        if let previousFD, previousFD >= 0 {
            Darwin.close(previousFD)
        }
    }

    private func handleControlClient(_ fd: Int32) {
        defer { Darwin.close(fd) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while !lock.withLock({ isStopped }) {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            while let msg = try? JSONRPCCodec.decodeNext(from: &buffer) {
                guard case .request(let id, let method, let params) = msg, let reqID = id else { continue }
                lock.withLock { receivedMethods.append(method) }
                if let response = buildResponse(id: reqID, method: method, params: params) {
                    if let encoded = try? JSONRPCCodec.encode(response) {
                        try? Self.writeAll(fd: fd, data: encoded)
                    }
                } else {
                    // Simulate ambiguous post-dispatch transport drop by closing socket before replying.
                    return
                }
            }
        }
    }

    private func buildResponse(id: JSONValue, method: String, params: JSONValue?) -> JSONRPCMessage? {
        switch method {
        case "daemon.health":
            return .result(id: id, value: .object([
                "pid": .integer(4242),
                "version": .string("1.0.0"),
                "uptimeMs": .integer(1200),
                "memoryCeilingBytes": .integer(19_200_000_000),
                "activeHeavyVMs": .integer(0),
                "sessionsCount": .integer(2),
            ]))
        case "session.stop":
            if dropStopReply { return nil }
            return .result(id: id, value: .object(["ok": .bool(false)]))
        case "session.list":
            let epoch = lock.withLock { webEpoch }
            return .result(id: id, value: .object([
                "sessions": .array([
                    .object([
                        "session": .string("s-web-1"),
                        "targetId": .string("webDesktop"),
                        "platform": .string("web"),
                        "posture": .string("desktop"),
                        "status": .string("live"),
                        "captureKind": .string("continuousVideo"),
                        "epoch": .unsigned(epoch),
                    ]),
                    .object([
                        "session": .string("s-harm-1"),
                        "targetId": .string("harmonyPhone"),
                        "platform": .string("harmony"),
                        "posture": .string("phone"),
                        "status": .string("live"),
                        "captureKind": .string("sampledPreview"),
                        "epoch": .integer(1),
                    ]),
                ]),
            ]))
        case "media.subscribe":
            let session: String
            if case .object(let fields) = params, case .string(let s) = fields["session"] {
                session = s
            } else {
                session = "s-web-1"
            }
            let token = UUID().uuidString
            lock.withLock { pendingMediaTokens[token] = session }
            return .result(id: id, value: .object([
                "streamToken": .string(token),
                "generation": .integer(1),
            ]))
        case "preview.input":
            guard let request = try? params?.decode(PreviewInputRequest.self),
                  request.session == "s-web-1", request.epoch == 1, request.width == 800, request.height == 600,
                  request.action.norm == [0.2, 0.4] else {
                return .error(id: id, error: .init(code: -32602, message: "Wrong preview input"))
            }
            if case .dropSocketAfterDispatch = actBehavior { return nil }
            return .result(id: id, value: .object(["dispatched": .bool(true), "effect": .string("unverified")]))
        case "target.set":
            let (behavior, nextEpoch) = lock.withLock { () -> (TargetSetBehavior, UInt64) in
                receivedTargetSetCount += 1
                webEpoch += 1
                return (targetSetBehavior, webEpoch)
            }
            switch behavior {
            case .dropSocketAfterDispatch:
                return nil
            case .normal(let unverified):
                var sessionResult: [String: JSONValue] = [
                    "status": .string(unverified.isEmpty ? "settled" : "sampled"),
                    "frameSha256": .string("deadbeef"),
                    "epoch": .unsigned(nextEpoch),
                ]
                if !unverified.isEmpty {
                    sessionResult["unverifiedSettings"] = .array(unverified.map(JSONValue.string))
                }
                return .result(id: id, value: .object([
                    "resultsBySession": .object([
                        "s-web-1": .object(sessionResult),
                    ]),
                ]))
            }
        case "inspect":
            var reqEpoch: UInt64 = 1
            if case .object(let fields) = params, let e = fields["epoch"] {
                if case .integer(let v) = e { reqEpoch = UInt64(max(0, v)) }
                else if case .unsigned(let v) = e { reqEpoch = v }
            }
            let (expectedEpoch, enforce) = lock.withLock { () -> (UInt64, Bool) in
                receivedInspectEpochs.append(reqEpoch)
                return (webEpoch, enforceInspectEpochMatch)
            }
            if enforce && reqEpoch != expectedEpoch {
                let failure = AgentFailure(code: .staleRef, message: "Epoch changed (\(reqEpoch) != \(expectedEpoch)).")
                return .error(id: id, error: .init(code: -32000, message: failure.message, data: try? JSONValue(encoding: failure)))
            }
            let adjustedObs = (try? InspectObservation(
                session: inspectPayload.session,
                epoch: expectedEpoch,
                snapshot: inspectPayload.snapshot,
                revision: inspectPayload.revision,
                platform: inspectPayload.platform,
                routeObserved: inspectPayload.routeObserved,
                frame: inspectPayload.frame,
                nodes: inspectPayload.nodes,
                consistency: inspectPayload.consistency,
                settle: inspectPayload.settle,
                viewport: inspectPayload.viewport
            )) ?? inspectPayload
            let encoded = (try? JSONValue(encoding: adjustedObs)) ?? .object([:])
            return .result(id: id, value: encoded)
        case "act":
            let behavior = lock.withLock { () -> ActBehavior in
                receivedActCount += 1
                return actBehavior
            }
            switch behavior {
            case .dropSocketAfterDispatch:
                return nil
            case .staleRef:
                let failure = AgentFailure(code: .staleRef, message: "Element moved after inspect.", actionId: "act-stale")
                return .error(id: id, error: .init(code: -32000, message: failure.message, data: try? JSONValue(encoding: failure)))
            case .outcomeUnknown:
                let failure = AgentFailure(code: .outcomeUnknown, message: "CDP reply dropped after dispatch.", actionId: "act-unknown")
                return .error(id: id, error: .init(code: -32000, message: failure.message, data: try? JSONValue(encoding: failure)))
            case .success:
                let epoch = lock.withLock { webEpoch }
                let receipt = try? ActReceipt(
                    session: "s-web-1",
                    epoch: epoch,
                    snapshot: inspectPayload.snapshot,
                    actionId: "act-ok",
                    dispatch: .sent,
                    effect: .verified,
                    settle: .stable,
                    observation: inspectPayload
                )
                let encoded = (try? receipt.map { try JSONValue(encoding: $0) }) ?? .object([:])
                return .result(id: id, value: encoded)
            }
        case "audit.run":
            let encoded = (try? JSONValue(encoding: auditPayload)) ?? .object([:])
            return .result(id: id, value: encoded)
        case "pins.op":
            return .result(id: id, value: .object(["pins": .array([])]))
        default:
            return .result(id: id, value: .object(["ok": .bool(true)]))
        }
    }

    private static func bindUnixListener(at path: String) throws -> Int32 {
        Darwin.unlink(path)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd)
            throw POSIXError(.ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (idx, byte) in pathBytes.enumerated() {
                buf[idx] = UInt8(bitPattern: byte)
            }
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EADDRINUSE)
        }
        return fd
    }

    private static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n <= 0 { throw POSIXError(.EIO) }
                sent += n
            }
        }
    }
}

@Suite("Faber Workbench Daemon Sync, Binary FBM1 Stream, Contrast & Smart Pin Tests (#2072 & #2075)")
struct WorkbenchDaemonSyncTests {
    private static func make1x1RedPNGData() throws -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 4,
            pixelsHigh: 4,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 4).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    private static func makeInspectObservation(session: String = "s-web-1", epoch: UInt64 = 1, imagePath: String = "/tmp/clean.png") throws -> InspectObservation {
        let containerBounds = try AgentRect(x: 0, y: 0, width: 1440, height: 900)
        let cardBounds = try AgentRect(x: 100, y: 120, width: 400, height: 220)
        let rowBounds = try AgentRect(x: 120, y: 160, width: 320, height: 44)
        let btnBounds = try AgentRect(x: 140, y: 170, width: 18, height: 18)

        let cardNode = InspectNode(
            ref: "@e1", role: "group", name: "Composer Card", nativeId: "composer-card",
            bounds: containerBounds, hit: cardBounds, interactive: false, enabled: true
        )
        let rowNode = InspectNode(
            ref: "@e2", role: "toolbar", name: "Actions Row", nativeId: "actions-row",
            bounds: rowBounds, hit: rowBounds, interactive: false, enabled: true
        )
        var btnNode = InspectNode(
            ref: "@e3", role: "button", name: "", nativeId: "send-icon-btn",
            bounds: btnBounds, hit: btnBounds, interactive: true, enabled: true
        )
        btnNode.parentRef = "@e2"

        let image = try InspectImage(image: imagePath, px: [1440, 900])
        let frame = try InspectFrame(clean: image, som: nil, unit: .csspx, toPx: [1, 0, 0, 1, 0, 0], captureKind: .continuousVideo)

        return try InspectObservation(
            session: session,
            epoch: epoch,
            snapshot: "p1",
            revision: 1,
            platform: .web,
            routeObserved: "inbox",
            frame: frame,
            nodes: [cardNode, rowNode, btnNode],
            consistency: .instrumented,
            settle: .stable,
            viewport: containerBounds
        )
    }

    @Test("Default socket resolves DaemonPaths.standard for on-demand faberd startup while custom socket overrides stay isolated")
    func defaultSocketUsesStandardPathsAndCustomOverridesStayIsolated() {
        let defaultResolved = AppDaemonBridge.resolvePaths()
        #expect(defaultResolved == DaemonPaths.standard)

        let customControl = URL(fileURLWithPath: "/tmp/custom-faber/c.sock")
        let customMedia = URL(fileURLWithPath: "/tmp/custom-faber/m.sock")
        let customResolved = AppDaemonBridge.resolvePaths(controlSocketURL: customControl, mediaSocketURL: customMedia)
        #expect(customResolved != DaemonPaths.standard)
        #expect(customResolved.controlURL == customControl.standardizedFileURL)
        #expect(customResolved.mediaURL == customMedia.standardizedFileURL)
    }

    @Test("WorkbenchViewModel syncs live daemon state & binary FBM1 frames over Unix sockets, shows Sampled badge, and holds frame during Applying")
    @MainActor
    func daemonUnixSocketSyncAndBinaryFrames() async throws {
        let png = try Self.make1x1RedPNGData()
        let inspectObs = try Self.makeInspectObservation()
        let finding = try AuditFinding(
            ruleId: "web.target.hit-area",
            tier: .runtime,
            severity: .error,
            confidence: .measured,
            message: "Button hit target 18x18 < 24x24 CSS px",
            ref: "@e3",
            bounds: try AgentRect(x: 140, y: 170, width: 18, height: 18),
            officialCitation: "wcag22-sc-2-5-8",
            nativeFix: "Increase button min-width and min-height to >= 24px."
        )
        let audit = try FaberProtocol.AuditReceipt(platform: .web, findings: [finding])
        let server = try TestDaemonUnixServer(samplePNG: png, inspectPayload: inspectObs, auditPayload: audit)
        defer { server.stop() }

        let yaml = """
        version: 1
        project:
          id: mochie
          name: Mochie
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
          harmonyPhone:
            platform: harmony
            app: "im.mochie.harmony"
            posture: phone
            viewport: [390, 844]
        routes:
          inbox:
            title: "Inbox"
            webDesktop: { open: "/inbox" }
            harmonyPhone: { open: "mochie://inbox" }
        """
        let manifest = try FaberManifest.parse(yaml: yaml)
        let client = AppDaemonBridge(
            controlSocketURL: server.controlSocketURL,
            mediaSocketURL: server.mediaSocketURL
        )
        let vm = WorkbenchViewModel(manifest: manifest, daemonClient: client, userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)

        await vm.connectAndSyncWithDaemon()
        #expect(server.methodsCalled.contains("session.list"))
        #expect(server.methodsCalled.contains("media.subscribe"))

        // Wait briefly for token-bound media sockets to attach before pushing binary FBM1 frames
        for _ in 0..<20 {
            if (try? server.pushMediaFrame(sessionId: "s-web-1", captureKind: .continuousVideo, generation: 1, seq: 1, width: 1440, height: 900)) != nil {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        try server.pushMediaFrame(sessionId: "s-harm-1", captureKind: .sampledPreview, generation: 1, seq: 1, width: 390, height: 844)

        // Wait for async media stream processing on MainActor
        for _ in 0..<40 {
            if vm.targetState(id: "webDesktop")?.lastGoodFrame != nil &&
                vm.targetState(id: "harmonyPhone")?.lastGoodFrame != nil {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let webState = try #require(vm.targetState(id: "webDesktop"))
        #expect(webState.lastGoodFrame != nil)
        #expect(webState.frameSeq == 1)
        // The stream is live, but its frames cannot clear the measured hit-area failure.
        #expect(webState.captureKind == .continuousVideo)
        #expect(webState.auditReceipt?.status == .fail)
        #expect(webState.statusWord == .issues)

        let harmState = try #require(vm.targetState(id: "harmonyPhone"))
        #expect(harmState.lastGoodFrame != nil)
        #expect(harmState.captureKind == .sampledPreview)
        #expect(harmState.statusWord == .sampled)

        // Holding live frame (`Space`) keeps frame seq frozen while new frames arrive
        vm.focusTarget("webDesktop")
        vm.toggleHoldLiveFrame()
        try server.pushMediaFrame(sessionId: "s-web-1", captureKind: .continuousVideo, generation: 1, seq: 2, width: 1440, height: 900)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(vm.targetState(id: "webDesktop")?.frameSeq == 1)
        vm.toggleHoldLiveFrame()

        // A daemon restart breaks all media sockets. Reconnect each independently
        // using a fresh ticket without replaying session.start or target.set.
        server.dropMedia(session: "s-web-1")
        server.dropMedia(session: "s-harm-1")
        for (sid, id) in [("s-web-1", "webDesktop"), ("s-harm-1", "harmonyPhone")] {
            for _ in 0..<80 {
                if (try? server.pushMediaFrame(sessionId: sid, captureKind: .continuousVideo,
                                               generation: 1, seq: 3, width: 1440, height: 900)) != nil { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            for _ in 0..<40 {
                if vm.targetState(id: id)?.frameSeq == 3 { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(vm.targetState(id: id)?.frameSeq == 3)
        }
        #expect(server.methodsCalled.filter { $0 == "media.subscribe" }.count == 4)
        #expect(!server.methodsCalled.contains("session.start"))
        #expect(!server.methodsCalled.contains("target.set"))

        // While Applying, lastGoodFrame remains intact (never nil/blank spinner)
        vm.beginApplyingState(targetIds: ["webDesktop"])
        let applyingWeb = try #require(vm.targetState(id: "webDesktop"))
        #expect(applyingWeb.statusWord == .applying)
        #expect(applyingWeb.lastGoodFrame != nil)

        await vm.applyScenarioToScope()
        #expect(server.methodsCalled.contains("target.set"))
        #expect(vm.targetState(id: "webDesktop")?.isApplying == false)
        #expect(vm.targetState(id: "webDesktop")?.lastGoodFrame != nil)
        #expect(vm.targetState(id: "webDesktop")?.epoch == 2)
    }

    @Test("target.set consumes resultsBySession epoch and unverifiedSettings before inspecting matching session (#2075)")
    @MainActor
    func targetSetConsumesEpochAndUnverifiedSettingsBeforeInspect() async throws {
        let png = try Self.make1x1RedPNGData()
        let inspectObs = try Self.makeInspectObservation()
        let audit = try FaberProtocol.AuditReceipt(platform: .web, findings: [])
        let server = try TestDaemonUnixServer(samplePNG: png, inspectPayload: inspectObs, auditPayload: audit)
        defer { server.stop() }
        server.enforceInspectEpochMatch = true
        server.targetSetBehavior = .normal(unverifiedSettings: ["contrast", "textScale", "locale"])

        let yaml = """
        version: 1
        project:
          id: demo
          name: Demo
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
        routes:
          inbox:
            title: "Inbox"
            webDesktop: { open: "/inbox" }
        """
        let client = AppDaemonBridge(controlSocketURL: server.controlSocketURL, mediaSocketURL: server.mediaSocketURL)
        let vm = WorkbenchViewModel(manifest: try FaberManifest.parse(yaml: yaml), daemonClient: client, userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)

        await vm.connectAndSyncWithDaemon()
        #expect(server.inspectEpochsCalled == [1])
        #expect(vm.targetState(id: "webDesktop")?.epoch == 1)

        await vm.applyScenarioToScope()

        let web = try #require(vm.targetState(id: "webDesktop"))
        #expect(web.epoch == 2)
        #expect(web.unverifiedSettings == ["contrast", "textScale", "locale"])
        #expect(web.statusWord == .sampled)
        #expect(web.lastError == nil)
        #expect(server.inspectEpochsCalled == [1, 2])
    }

    @Test func previewInputRPCUsesFrameWithoutInspectOrReplay() async throws {
        let server = try TestDaemonUnixServer(samplePNG: Self.make1x1RedPNGData(),
            inspectPayload: Self.makeInspectObservation(), auditPayload: FaberProtocol.AuditReceipt(platform: .web, findings: []))
        defer { server.stop() }
        let app = AppDaemonBridge(controlSocketURL: server.controlSocketURL, mediaSocketURL: server.mediaSocketURL)
        let request = try PreviewInputRequest(session: "s-web-1", epoch: 1, width: 800, height: 600,
                                              action: .init(op: .tap, norm: [0.2, 0.4]))
        try await app.previewInput(request)
        server.actBehavior = .dropSocketAfterDispatch
        await #expect(throws: DaemonClientError.self) { try await app.previewInput(request) }
        #expect(server.methodsCalled == ["preview.input", "preview.input"])
    }

    @Test("A negative or lost session.stop response reconciles once and never starts again", arguments: [false, true])
    @MainActor
    func restartWithoutStopConfirmation(drop: Bool) async throws {
        let server = try TestDaemonUnixServer(samplePNG: Self.make1x1RedPNGData(),
            inspectPayload: Self.makeInspectObservation(), auditPayload: FaberProtocol.AuditReceipt(platform: .web, findings: []))
        defer { server.stop() }
        server.dropStopReply = drop
        let client = AppDaemonBridge(controlSocketURL: server.controlSocketURL, mediaSocketURL: server.mediaSocketURL)
        let vm = WorkbenchViewModel(manifest: .starter, daemonClient: client, userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)
        let loaded = await vm.refreshSessionsFromDaemon()
        #expect(loaded)
        let original = try #require(vm.targetState(id: "webDesktop")?.sessionId)
        await vm.restartTarget("webDesktop")
        #expect(server.methodsCalled.filter { $0.hasPrefix("session.") } == ["session.list", "session.stop", "session.list"])
        #expect(vm.targetState(id: "webDesktop")?.sessionId == original)
        #expect(vm.targetState(id: "webDesktop")?.lastError != nil)
        #expect(vm.targetState(id: "webDesktop")?.isBusy == false)
    }

    @Test("Ambiguous post-dispatch failure refreshes session.list without replay and preserves STALE_REF and OUTCOME_UNKNOWN (#2075)")
    @MainActor
    func ambiguousPostDispatchFailureRefreshesSessionsWithoutReplay() async throws {
        let png = try Self.make1x1RedPNGData()
        let inspectObs = try Self.makeInspectObservation()
        let audit = try FaberProtocol.AuditReceipt(platform: .web, findings: [])
        let server = try TestDaemonUnixServer(samplePNG: png, inspectPayload: inspectObs, auditPayload: audit)
        defer { server.stop() }

        let yaml = """
        version: 1
        project:
          id: demo
          name: Demo
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
        routes:
          inbox:
            title: "Inbox"
            webDesktop: { open: "/inbox" }
        """
        let client = AppDaemonBridge(controlSocketURL: server.controlSocketURL, mediaSocketURL: server.mediaSocketURL)
        let vm = WorkbenchViewModel(manifest: try FaberManifest.parse(yaml: yaml), daemonClient: client, userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)

        await vm.connectAndSyncWithDaemon()
        let baselineListCount = server.methodsCalled.filter { $0 == "session.list" }.count

        // 1. Ambiguous socket drop after act dispatch -> strict OUTCOME_UNKNOWN, session.list refreshed, ZERO act replay
        server.actBehavior = .dropSocketAfterDispatch
        await vm.forwardInspectedTap(targetId: "webDesktop", normalizedX: 0.25, normalizedY: 0.25)
        #expect(server.actCount == 1)
        #expect(server.methodsCalled.filter { $0 == "session.list" }.count == baselineListCount + 1)
        #expect(vm.targetState(id: "webDesktop")?.lastError?.contains("OUTCOME_UNKNOWN") == true)
        #expect(vm.targetState(id: "webDesktop")?.statusWord == .issues)

        // 2. Stale ref returned by daemon -> strict STALE_REF, session.list refreshed, ZERO act replay
        server.actBehavior = .staleRef
        await vm.forwardInspectedTap(targetId: "webDesktop", normalizedX: 0.25, normalizedY: 0.25)
        #expect(server.actCount == 2)
        #expect(server.methodsCalled.filter { $0 == "session.list" }.count == baselineListCount + 2)
        #expect(vm.targetState(id: "webDesktop")?.lastError?.contains("STALE_REF") == true)

        // 3. Ambiguous socket drop after target.set dispatch -> session.list picks up bumped epoch without replaying target.set
        server.targetSetBehavior = .dropSocketAfterDispatch
        await vm.applyScenarioToScope()
        #expect(server.targetSetCount == 1)
        #expect(server.methodsCalled.filter { $0 == "session.list" }.count == baselineListCount + 3)
        #expect(vm.targetState(id: "webDesktop")?.epoch == 2)
        #expect(vm.targetState(id: "webDesktop")?.statusWord == .issues)
        #expect(vm.targetState(id: "webDesktop")?.lastError != nil)
    }

    @Test("Real FaberDaemonService end-to-end integration over Unix sockets with resultsBySession, FBM1 stream, and audit (#2075)")
    @MainActor
    func realFaberDaemonServiceIntegration() async throws {
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let root = URL(fileURLWithPath: "/tmp/faber-int-\(shortID)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let png = try Self.make1x1RedPNGData()
        let imgPath = root.appendingPathComponent("live-frame.png")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try png.write(to: imgPath)

        final class IntegrationRuntime: SessionRuntime, @unchecked Sendable {
            let png: Data
            let imgPath: URL
            let inspectCount = Mutex(0)
            init(png: Data, imgPath: URL) { self.png = png; self.imgPath = imgPath }
            func start(_ request: SessionStart) throws -> LiveSession {
                LiveSession(sessionId: "s-real-web", platform: .web, device: "chromium", posture: .desktop,
                            host: "local", status: "running", startedAt: "now")
            }
            func stop(_ session: SQLiteLedger.Session) throws -> StopOutcome { .detached }
            func prepareTarget(_ values: [String: JSONValue], session: SQLiteLedger.Session) throws -> TargetUpdate {
                TargetUpdate(unverifiedSettings: ["contrast", "textScale", "locale"]) {}
            }
            func inspect(_ request: InspectRequest, session: SQLiteLedger.Session) throws -> InspectObservation {
                let n = inspectCount.withLock { $0 += 1; return $0 }
                try png.write(to: imgPath)
                let frame = try InspectFrame(clean: .init(image: imgPath.path, px: [4, 4]), unit: .csspx,
                                             toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill)
                let btn = InspectNode(ref: "@e1", role: "button", name: "", nativeId: "bad-btn",
                                      bounds: try AgentRect(x: 0, y: 0, width: 18, height: 18),
                                      hit: try AgentRect(x: 0, y: 0, width: 18, height: 18),
                                      interactive: true, enabled: true)
                return try InspectObservation(
                    session: session.session, epoch: request.epoch, snapshot: "p\(n)", revision: UInt64(n),
                    platform: .web, routeObserved: "inbox", frame: frame, nodes: [btn],
                    consistency: .instrumented, settle: .stable,
                    viewport: try AgentRect(x: 0, y: 0, width: 1440, height: 900)
                )
            }
            func act(_ request: ActRequest, session: SQLiteLedger.Session, previous: InspectObservation) throws -> ActReceipt {
                throw AgentFailure(code: .outcomeUnknown, message: "simulated disconnect", actionId: request.actionId)
            }
        }

        let paths = DaemonPaths(rootURL: root)
        let service = try FaberDaemonService(paths: paths, runtime: IntegrationRuntime(png: png, imgPath: imgPath))
        try service.start()
        defer { service.stop() }

        let coreClient = FaberDaemonCore.FaberDaemonClient(paths: paths, timeout: 5)
        _ = try coreClient.call("session.start", params: .object([
            "targetId": .string("webDesktop"), "platform": .string("web"), "posture": .string("desktop")
        ]))

        let yaml = """
        version: 1
        project:
          id: realdemo
          name: Real Demo
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
        routes:
          inbox:
            title: "Inbox"
            webDesktop: { open: "/inbox" }
        """
        let appClient = AppDaemonBridge(controlSocketURL: paths.controlURL, mediaSocketURL: paths.mediaURL)
        let vm = WorkbenchViewModel(manifest: try FaberManifest.parse(yaml: yaml), daemonClient: appClient, userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)

        await vm.connectAndSyncWithDaemon()
        for _ in 0..<40 {
            if vm.targetState(id: "webDesktop")?.lastGoodFrame != nil { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let initial = try #require(vm.targetState(id: "webDesktop"))
        #expect(initial.epoch == 1)
        #expect(initial.lastGoodFrame != nil)
        #expect(initial.auditReceipt?.findings.contains(where: { $0.ruleId == "web.target.hit-area" }) == true)

        await vm.applyScenarioToScope()
        let afterSet = try #require(vm.targetState(id: "webDesktop"))
        #expect(afterSet.epoch == 2)
        #expect(afterSet.unverifiedSettings == ["contrast", "textScale", "locale"])
        #expect(afterSet.latestObservation?.epoch == 2)
        #expect(afterSet.auditReceipt?.findings.contains(where: { $0.ruleId == "web.target.hit-area" }) == true)

        await vm.forwardInspectedTap(targetId: "webDesktop", normalizedX: 0.1, normalizedY: 0.1)
        #expect(vm.targetState(id: "webDesktop")?.lastError?.contains("OUTCOME_UNKNOWN") == true)
    }

    @Test("Inspector renders nil contrast as Unmeasured (never 21:1) and high-variance skip cleanly")
    @MainActor
    func inspectorContrastUnmeasuredAndSkip() {
        let vm = WorkbenchViewModel(userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)
        let unmeasured = GraderContrastReport(
            minTextRatio: nil,
            minUIRatio: nil,
            contrastStatus: "UNMEASURED",
            checkedColorPairs: 0
        )
        let textLabel = vm.formattedContrastRatio(unmeasured.minTextRatio, status: unmeasured.contrastStatus)
        #expect(textLabel == "Unmeasured")
        #expect(!textLabel.contains("21"))

        let unverifiable = GraderContrastReport(
            minTextRatio: nil,
            minUIRatio: nil,
            contrastStatus: "UNVERIFIABLE",
            checkedColorPairs: 0
        )
        #expect(vm.formattedContrastRatio(unverifiable.minTextRatio, status: unverifiable.contrastStatus) == "Skipped (High Variance)")

        let measured = GraderContrastReport(
            minTextRatio: 4.82,
            minUIRatio: 3.4,
            contrastStatus: "MEASURED",
            checkedColorPairs: 6
        )
        #expect(vm.formattedContrastRatio(measured.minTextRatio, status: measured.contrastStatus) == "4.8 : 1")
    }

    @Test("Confirm-first Smart Pin proposes up to 3 stacked candidate nodes, exports complete Agent Brief, and enforces human-only Resolve")
    @MainActor
    func confirmFirstSmartPinLoop() throws {
        let obs = try Self.makeInspectObservation()
        let finding = try AuditFinding(
            ruleId: "web.target.hit-area",
            tier: .runtime,
            severity: .error,
            confidence: .measured,
            message: "Hit target < 24x24",
            ref: "@e3",
            bounds: try AgentRect(x: 140, y: 170, width: 18, height: 18)
        )
        let receipt = try FaberProtocol.AuditReceipt(platform: .web, findings: [finding])

        let yaml = """
        version: 1
        project:
          id: mochie
          name: Mochie
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
        routes:
          inbox:
            title: "Inbox"
            webDesktop: { open: "/inbox" }
        """
        let vm = WorkbenchViewModel(manifest: try FaberManifest.parse(yaml: yaml), userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)
        vm.focusTarget("webDesktop")
        vm.updateObservation(obs, for: "webDesktop")
        vm.updateAuditReceipt(receipt, for: "webDesktop")

        // Click at normalized point inside @e3 (149 / 1440, 179 / 900), which sits inside @e3, @e2, @e1
        vm.isPinModeEnabled = true
        let nx = 149.0 / 1440.0
        let ny = 179.0 / 900.0
        let draft = try #require(vm.beginSmartPin(targetId: "webDesktop", normalizedX: nx, normalizedY: ny))

        // Up to 3 stacked candidate nodes ordered frontmost/innermost first
        #expect(draft.candidateNodes.count == 3)
        #expect(draft.candidateNodes[0].ref == "@e3")
        #expect(draft.candidateNodes[1].ref == "@e2")
        #expect(draft.candidateNodes[2].ref == "@e1")

        // User confirms @e3 with optional 1-line note (newlines stripped cleanly)
        vm.pendingPinDraft?.selectedNodeIndex = 0
        vm.pendingPinDraft?.note = "Icon button too small and unlabeled\nsecond line ignored"
        let confirmedPin = try #require(vm.confirmPendingPin())

        #expect(confirmedPin.node?.ref == "@e3")
        #expect(confirmedPin.measuredRuleIds == ["web.target.hit-area"])
        #expect(confirmedPin.scope == "do not restyle unpinned elements")
        #expect(confirmedPin.status == .open)
        #expect(confirmedPin.note?.contains("\n") == false)

        let brief = vm.formatAgentBrief(for: confirmedPin)
        #expect(brief.contains("webDesktop"))
        #expect(brief.contains("@e3"))
        #expect(brief.contains("web.target.hit-area"))
        #expect(brief.contains("do not restyle unpinned elements"))
        #expect(brief.contains(confirmedPin.reproduce))

        // Re-verify updates verification badge without auto-resolving status; only human resolve closes it
        vm.setPinVerification(id: confirmedPin.pinId, verifyState: .cleared, afterSha: "abc123")
        #expect(vm.pins.first(where: { $0.pinId == confirmedPin.pinId })?.verifyState == .cleared)
        #expect(vm.pins.first(where: { $0.pinId == confirmedPin.pinId })?.status == .open)

        vm.resolvePin(id: confirmedPin.pinId)
        #expect(vm.pins.first(where: { $0.pinId == confirmedPin.pinId })?.status == .resolved)
    }
}
