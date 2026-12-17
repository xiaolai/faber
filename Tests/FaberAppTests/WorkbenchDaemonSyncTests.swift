#if !FABER_APP_STORE
import AppKit
import Darwin
import FaberConformance
import FaberProtocol
import Foundation
import Testing
@testable import FaberApp

/// Minimal real AF_UNIX server speaking the locked `faberd` JSON-RPC 2.0 (4B-BE) + `FBM1` (48B-LE) wire protocol.
private final class TestDaemonUnixServer: @unchecked Sendable {
    let directoryURL: URL
    let controlSocketURL: URL
    let mediaSocketURL: URL

    private let controlFD: Int32
    private let mediaFD: Int32
    private var acceptedMediaFD: Int32 = -1
    private let lock = NSLock()
    private var isStopped = false
    private var receivedMethods: [String] = []
    private let samplePNG: Data
    private let inspectPayload: InspectObservation
    private let auditPayload: FaberProtocol.AuditReceipt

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
        let mediaClient = acceptedMediaFD
        acceptedMediaFD = -1
        lock.unlock()

        Darwin.close(controlFD)
        Darwin.close(mediaFD)
        if mediaClient >= 0 { Darwin.close(mediaClient) }
        try? FileManager.default.removeItem(at: directoryURL)
    }

    var methodsCalled: [String] {
        lock.withLock { receivedMethods }
    }

    func pushMediaFrame(
        sessionId: String,
        captureKind: CaptureKind = .continuousVideo,
        generation: UInt64 = 1,
        seq: UInt64 = 1,
        width: UInt16 = 2,
        height: UInt16 = 2
    ) throws {
        let fd = lock.withLock { acceptedMediaFD }
        guard fd >= 0 else {
            throw NSError(domain: "TestDaemonUnixServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "No media client connected"])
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
                self.lock.withLock { self.acceptedMediaFD = client }
            }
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
                guard case .request(let id, let method, _) = msg, let reqID = id else { continue }
                lock.withLock { receivedMethods.append(method) }
                let response = buildResponse(id: reqID, method: method)
                if let encoded = try? JSONRPCCodec.encode(response) {
                    try? Self.writeAll(fd: fd, data: encoded)
                }
            }
        }
    }

    private func buildResponse(id: JSONValue, method: String) -> JSONRPCMessage {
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
        case "session.list":
            return .result(id: id, value: .object([
                "sessions": .array([
                    .object([
                        "session": .string("s-web-1"),
                        "targetId": .string("webDesktop"),
                        "platform": .string("web"),
                        "posture": .string("desktop"),
                        "status": .string("live"),
                        "captureKind": .string("continuousVideo"),
                        "epoch": .integer(1),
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
            return .result(id: id, value: .object([
                "streamToken": .string("tok-1"),
                "generation": .integer(1),
            ]))
        case "target.set":
            return .result(id: id, value: .object([
                "resultsBySession": .object([
                    "s-web-1": .object([
                        "status": .string("settled"),
                        "frameSha256": .string("deadbeef"),
                    ]),
                ]),
            ]))
        case "inspect":
            let encoded = (try? JSONValue(encoding: inspectPayload)) ?? .object([:])
            return .result(id: id, value: encoded)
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

@Suite("Faber Workbench Daemon Sync, Binary FBM1 Stream, Contrast & Smart Pin Tests (#2072)")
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

    private static func makeInspectObservation() throws -> InspectObservation {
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

        let image = try InspectImage(image: "/tmp/clean.png", px: [1440, 900])
        let frame = try InspectFrame(clean: image, som: nil, unit: .csspx, toPx: [1, 0, 0, 1, 0, 0], captureKind: .continuousVideo)

        return try InspectObservation(
            session: "s-web-1",
            epoch: 1,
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
        let client = FaberDaemonClient(
            controlSocketURL: server.controlSocketURL,
            mediaSocketURL: server.mediaSocketURL
        )
        let vm = WorkbenchViewModel(manifest: manifest, daemonClient: client)

        await vm.connectAndSyncWithDaemon()
        #expect(server.methodsCalled.contains("session.list"))
        #expect(server.methodsCalled.contains("media.subscribe"))

        // Wait briefly for media socket accept before pushing binary FBM1 frames
        try await Task.sleep(nanoseconds: 100_000_000)

        try server.pushMediaFrame(sessionId: "s-web-1", captureKind: .continuousVideo, generation: 1, seq: 1, width: 1440, height: 900)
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
        #expect(webState.statusWord == .live)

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

        // While Applying, lastGoodFrame remains intact (never nil/blank spinner)
        vm.beginApplyingState(targetIds: ["webDesktop"])
        let applyingWeb = try #require(vm.targetState(id: "webDesktop"))
        #expect(applyingWeb.statusWord == .applying)
        #expect(applyingWeb.lastGoodFrame != nil)

        await vm.applyScenarioToScope()
        #expect(server.methodsCalled.contains("target.set"))
        #expect(vm.targetState(id: "webDesktop")?.isApplying == false)
        #expect(vm.targetState(id: "webDesktop")?.lastGoodFrame != nil)
    }

    @Test("Inspector renders nil contrast as Unmeasured (never 21:1) and high-variance skip cleanly")
    @MainActor
    func inspectorContrastUnmeasuredAndSkip() {
        let vm = WorkbenchViewModel()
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
        let vm = WorkbenchViewModel(manifest: try FaberManifest.parse(yaml: yaml))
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
#endif
