import CryptoKit
import FaberRust
import FaberProtocol
import Foundation
import ImageIO

/// Single-path Web session. One transport owns the browser. A lost reply is
/// `OUTCOME_UNKNOWN` and is never sent again. A drifted `@e` ref is `STALE_REF`
/// and is not sent at all.
public actor WebDriver: SurfaceDriver {
    private let transport: any WebContextTransport
    private let artifacts: URL
    private let now: @Sendable () -> Date
    private let renderer = SetOfMarkRenderer()
    private var sessions: [String: Session] = [:]
    // A replaced viewport can invalidate a snapshot while its write is still
    // outstanding. Only the original completion may retire that write.
    private var pendingInputs: [String: UUID] = [:]
    private var ledger: [String: (fingerprint: SHA256.Digest, result: Stored)] = [:]
    private var snapshotSerial = 0
    public private(set) var lastPills: [SetOfMarkRenderer.Pill] = []

    public init(transport: any WebContextTransport, artifacts: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.artifacts = artifacts
        self.now = now
    }

    public func open(session: String, url: String, width: Int, height: Int, epoch: UInt64? = nil) async throws {
        try await transport.open(session: session, url: url, width: width, height: height)
        var state = sessions[session] ?? Session(epoch: 0, logs: LogRingBuffer())
        state.epoch = epoch ?? (state.epoch + 1)
        state.invalidateInput()
        sessions[session] = state
    }

    public func navigate(session: String, url: String, width: Int, height: Int, theme: String? = nil, epoch: UInt64? = nil) async throws {
        try await transport.navigate(session: session, url: url, width: width, height: height, theme: theme)
        var state = sessions[session] ?? Session(epoch: 0, logs: LogRingBuffer())
        state.epoch = epoch ?? (state.epoch + 1)
        state.invalidateInput()
        sessions[session] = state
    }

    public func close(session: String) async {
        sessions.removeValue(forKey: session)
        await transport.close(session: session)
    }

    public func syncEpoch(_ epoch: UInt64, for session: String) {
        if var state = sessions[session], state.epoch != epoch {
            state.invalidateInput()
            state.epoch = epoch
            sessions[session] = state
        }
    }

    public func epoch(of session: String) -> UInt64? {
        sessions[session]?.epoch
    }

    package func unverified(_ names: [String], fields: [String: JSONValue], observation: InspectObservation) -> [String] {
        guard let binding = sessions[observation.session]?.latest else { return names }
        let identity = observation.platform == .web && binding.epoch == observation.epoch &&
            binding.snapshot == observation.snapshot && binding.revision == observation.revision
        return names.filter { name in
            let observed = binding.settings[name]
            let matches: Bool
            if name == "textScale", let observed, let scale = Double(observed), scale.isFinite, scale > 0 {
                matches = scale == (try? fields[name]?.decode(Double.self))
            } else if ["locale", "contrast", "fixture"].contains(name), let observed, !observed.isEmpty {
                matches = fields[name] == .string(observed)
            } else {
                matches = false
            }
            return !faber_live_confirmed_v1(identity, observation.isGradable, observed != nil, matches)
        }
    }

    public func cookies(session: String) async throws -> [String: String] {
        try await transport.cookies(session: session)
    }

    public func launches() async -> Int { await transport.launches() }
    public func dispatches() async -> Int { await transport.dispatches() }

    public func inspect(_ request: InspectRequest) async throws -> InspectObservation {
        guard let current = sessions[request.session] else {
            throw AgentFailure(code: .staleRef, message: "unknown session \(request.session)")
        }
        guard request.epoch == current.epoch else {
            throw AgentFailure(code: .staleRef, message: "epoch \(request.epoch) does not match \(current.epoch)")
        }
        let page = try await transport.snapshot(session: request.session)
        guard var session = sessions[request.session], session.epoch == request.epoch else {
            throw AgentFailure(code: .staleRef, message: "Web session changed during inspection.")
        }
        append(page, to: &session)
        // The transport drains console lines on every read, even if a later
        // screenshot or artifact write fails.
        sessions[request.session] = session
        let scale = page.devicePixelRatio
        guard scale.isFinite, scale > 0, let px = pixelSize(of: page.png) else {
            throw AgentContractError.invalid("Invalid web frame or display scale")
        }
        // Assign refs before filtering. The live probe always walks the full tree.
        let tree = try AXNormalizer.normalize(page.nodes)
        let nodes = AXNormalizer.filtered(tree, for: request)
        let toPx = [scale, 0, 0, scale, 0, 0]
        let directory = artifacts.appendingPathComponent(request.session, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cleanURL = directory.appendingPathComponent("clean-\(snapshotSerial + 1).png")
        try page.png.write(to: cleanURL)
        var somImage: InspectImage?
        if request.som == true { lastPills = [] }
        if request.som == true && !nodes.isEmpty {
            let rendered = try renderer.render(cleanPNG: page.png, nodes: nodes, toPx: toPx)
            lastPills = rendered.pills
            let somURL = directory.appendingPathComponent("som-\(snapshotSerial + 1).png")
            try rendered.png.write(to: somURL)
            somImage = try InspectImage(image: somURL.path, px: px)
        }
        snapshotSerial += 1
        let snapshot = "p\(snapshotSerial)"
        let revision = (session.latest?.revision ?? 0) + 1
        let binding = Binding(
            epoch: session.epoch,
            snapshot: snapshot,
            expiresAt: now().addingTimeInterval(30),
            nodes: nodes,
            identities: AXIdentityIndex(tree),
            px: px,
            scale: scale,
            revision: revision,
            settings: page.observedSettings
        )
        session.latest = binding
        let logs = try logPage(request.logs, session: session)
        sessions[request.session] = session
        let settle: ActReceipt.Settle = page.quietFrames >= 2 ? .stable : .timeout
        return try InspectObservation(
            session: request.session,
            epoch: session.epoch,
            snapshot: snapshot,
            revision: revision,
            expiresInMs: 30_000,
            platform: .web,
            routeObserved: route(from: page.href),
            observedURLSHA256: request.includeURLDigest == true ? Self.urlDigest(page.href) : nil,
            frame: try InspectFrame(
                clean: try InspectImage(image: cleanURL.path, px: px),
                som: somImage,
                unit: .csspx,
                toPx: toPx,
                captureKind: .continuousVideo
            ),
            nodes: nodes,
            consistency: .instrumented,
            settle: settle,
            viewport: try AgentRect(x: 0, y: 0, width: Double(px[0]) / scale, height: Double(px[1]) / scale),
            logs: logs
        )
    }

    /// The interactive viewer targets the currently displayed viewport, without
    /// requiring a usable AX tree or a previously issued element reference.
    public func previewInput(_ request: PreviewInputRequest) async throws -> Data {
        let id = request.session
        guard let current = sessions[id], current.epoch == request.epoch, canDispatch(id) else {
            throw AgentContractError.invalid("Stale web session")
        }
        let page = try await transport.snapshot(session: id)
        let scale = page.devicePixelRatio
        guard let live = sessions[id], InteractionPolicy.allowsInput(
            sessionMatches: live.epoch == request.epoch,
            frameMatches: pixelSize(of: page.png) == [request.width, request.height] && scale.isFinite && scale > 0,
            inputMatches: live.inputGeneration == current.inputGeneration && canDispatch(id)
        ) else { throw AgentContractError.invalid("Preview resized or input superseded") }
        let action = request.action
        let pixels = action.norm.map {
            [min($0[0] * Double(request.width), Double(request.width - 1)),
             min($0[1] * Double(request.height), Double(request.height - 1))]
        } ?? action.xy
        let resolved = try ActRequest.Action(op: action.op, xy: pixels?.map { $0 / scale },
            endXY: action.endXY?.map { $0 / scale }, delta: action.delta?.map { $0 / scale },
            text: action.text, key: action.key, durationMs: action.durationMs)
        let token = reserveInput(id)
        defer { releaseInput(id, token) }
        sessions[id]?.latest = nil
        let result = try await transport.perform(session: id, action: resolved)
        guard sessions[id]?.epoch == request.epoch, sessions[id]?.inputGeneration == token else {
            throw AgentContractError.invalid("Session changed")
        }
        return result.png
    }

    public func act(_ request: ActRequest) async throws -> ActReceipt {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let fingerprint = SHA256.hash(data: try encoder.encode(request))
        if let stored = ledger[request.actionId] {
            // Match the daemon ledger without retaining request text. Never
            // return another session's observation for a reused action ID.
            guard fingerprint == stored.fingerprint else {
                throw AgentFailure(code: .outcomeUnknown, message: "Action ID already used for another request.",
                                   actionId: request.actionId)
            }
            switch stored.result {
            case .receipt(let receipt): return receipt
            case .failure(let failure): throw failure
            }
        }
        func stale() -> AgentFailure {
            let failure = AgentFailure(code: .staleRef, message: "Web session, viewport or element changed. Inspect again.",
                                       actionId: request.actionId)
            ledger[request.actionId] = (fingerprint, .failure(failure))
            return failure
        }
        guard let current = sessions[request.session], current.epoch == request.epoch, canDispatch(request.session),
              let binding = current.latest, binding.snapshot == request.snapshot,
              binding.epoch == request.epoch, now() < binding.expiresAt else { throw stale() }

        // Reserve the ID before suspending. A lost reply or failed follow-up
        // inspection must never cause a second dispatch.
        let unknown = AgentFailure(code: .outcomeUnknown, message: "Web input or follow-up capture was not acknowledged.",
                                   actionId: request.actionId)
        ledger[request.actionId] = (fingerprint, .failure(unknown))
        guard let probe = try? await transport.snapshot(session: request.session),
              var session = sessions[request.session], session.epoch == request.epoch else { throw stale() }
        append(probe, to: &session)
        sessions[request.session] = session
        guard InteractionPolicy.allowsInput(
            sessionMatches: session.epoch == request.epoch,
            frameMatches: session.latest?.snapshot == binding.snapshot && now() < binding.expiresAt
                && pixelSize(of: probe.png) == binding.px && probe.devicePixelRatio == binding.scale,
            inputMatches: session.inputGeneration == current.inputGeneration && canDispatch(request.session)
        ) else { throw stale() }
        let action = request.action
        let w = Double(binding.px[0]) / binding.scale, h = Double(binding.px[1]) / binding.scale
        func inside(_ p: [Double]) -> Bool { (0..<w).contains(p[0]) && (0..<h).contains(p[1]) }
        var point = action.xy ?? action.norm.map {
            [min($0[0] * w, w - 1 / binding.scale), min($0[1] * h, h - 1 / binding.scale)]
        }
        if let selector = action.ref ?? action.target {
            let candidates = binding.nodes.filter {
                action.ref != nil ? $0.ref == selector : $0.nativeId == selector || $0.name == selector
            }
            guard candidates.count == 1, let old = candidates.first, old.interactive, old.enabled, old.visible != false,
                  let tree = try? AXNormalizer.normalize(probe.nodes),
                  let live = tree.first(where: { $0.ref == old.ref }),
                  binding.identities.matchesPath(to: live, in: AXIdentityIndex(tree)),
                  live.interactive, live.enabled, live.visible != false,
                  !drifted(old.bounds, live.bounds) else { throw stale() }
            let hit = live.hit ?? live.bounds
            guard hit.width > 0, hit.height > 0, !drifted(old.hit ?? old.bounds, hit) else { throw stale() }
            let center = [hit.x + hit.width / 2, hit.y + hit.height / 2]
            guard inside(center) else { throw stale() }
            point = center
        }
        if point.map(inside) == false || action.endXY.map(inside) == false ||
            (action.durationMs ?? 0) > min(request.timeoutMs, 30_000) {
            let rejected = try ActReceipt(session: request.session, epoch: request.epoch, snapshot: request.snapshot,
                actionId: request.actionId, dispatch: .rejected, effect: .unverified, settle: .timeout)
            ledger[request.actionId] = (fingerprint, .receipt(rejected))
            return rejected
        }
        if action.op == .scroll && point == nil { point = [w / 2, h / 2] }
        let resolvedAction = try ActRequest.Action(op: action.op, xy: point, endXY: action.endXY, delta: action.delta,
                                                  text: action.text, key: action.key, durationMs: action.durationMs)
        let token = reserveInput(request.session)
        defer { releaseInput(request.session, token) }
        let page: WebPageSnapshot
        do {
            page = try await transport.perform(session: request.session, action: resolvedAction)
        } catch let failure as AgentFailure where failure.code == .staleRef {
            throw stale()
        } catch { throw unknown }
        guard let latest = sessions[request.session], latest.epoch == request.epoch,
              latest.inputGeneration == token else { throw unknown }
        session = latest
        append(page, to: &session)
        sessions[request.session] = session
        let observed = route(from: page.href)
        let effect: ActReceipt.Effect
        if let expected = request.expect?.route {
            if observed == nil {
                effect = .unverified
            } else if observed == expected {
                effect = .verified
            } else {
                effect = .failed
            }
        } else {
            effect = .verified
        }
        let settle: ActReceipt.Settle = page.quietFrames >= 2 ? .stable : .timeout
        var observation: InspectObservation?
        if request.thenInspect == true {
            do {
                observation = try await inspect(try InspectRequest(
                    session: request.session, epoch: session.epoch, som: false, timeoutMs: request.timeoutMs
                ))
            } catch { throw unknown }
        }
        let receipt = try ActReceipt(
            session: request.session,
            epoch: session.epoch,
            snapshot: binding.snapshot,
            actionId: request.actionId,
            dispatch: .sent,
            effect: effect,
            settle: settle,
            routeObserved: observed,
            observation: observation
        )
        ledger[request.actionId] = (fingerprint, .receipt(receipt))
        return receipt
    }

    private func append(_ page: WebPageSnapshot, to session: inout Session) {
        session.logs.recordDropped(page.droppedConsoleLines)
        for line in page.console {
            session.logs.append(level: line.level, message: line.message)
        }
    }

    private func logPage(_ cursor: InspectRequest.LogCursor?, session: Session) throws -> InspectLogs? {
        guard let cursor else { return nil }
        return try session.logs.page(after: cursor.after ?? 0, limit: cursor.limit)
    }

    private func drifted(_ stored: AgentRect, _ live: AgentRect) -> Bool {
        abs(stored.x - live.x) > 2 || abs(stored.y - live.y) > 2
            || abs(stored.width - live.width) > 2 || abs(stored.height - live.height) > 2
    }

    package static func urlDigest(_ href: String) -> String {
        SHA256.hash(data: Data(href.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func route(from href: String) -> String? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        if let fragment = url.fragment, !fragment.isEmpty { return fragment }
        let path = url.path
        return path.isEmpty ? nil : path
    }

    private func pixelSize(of png: Data) -> [Int]? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        guard (1...65535).contains(width), (1...65535).contains(height), width * height <= 33_554_432 else { return nil }
        return [width, height]
    }

    // A second snapshot may have started before this dispatch. Invalidate it
    // even when the reply is lost and even if a reopened session reuses an epoch.
    private func canDispatch(_ id: String) -> Bool {
        faber_transport_dispatch_v1(pendingInputs[id] == nil ? 0 : 1) == 1
    }

    private func reserveInput(_ id: String) -> UUID {
        let token = UUID()
        sessions[id]?.inputGeneration = token
        pendingInputs[id] = token
        return token
    }

    private func releaseInput(_ id: String, _ token: UUID) {
        if pendingInputs[id] == token { pendingInputs[id] = nil }
    }

    private struct Session {
        var epoch: UInt64
        var logs: LogRingBuffer
        var latest: Binding?
        var inputGeneration = UUID()

        mutating func invalidateInput() {
            latest = nil
            inputGeneration = UUID()
        }
    }

    private struct Binding {
        var epoch: UInt64
        var snapshot: String
        var expiresAt: Date
        var nodes: [InspectNode]
        var identities: AXIdentityIndex
        var px: [Int]
        var scale: Double
        var revision: UInt64
        var settings: [String: String]
    }

    private enum Stored {
        case receipt(ActReceipt)
        case failure(AgentFailure)
    }
}
