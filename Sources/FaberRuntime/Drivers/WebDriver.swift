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
    private var ledger: [String: Stored] = [:]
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
        state.latest = nil
        sessions[session] = state
    }

    public func navigate(session: String, url: String, width: Int, height: Int, theme: String? = nil, epoch: UInt64? = nil) async throws {
        try await transport.navigate(session: session, url: url, width: width, height: height, theme: theme)
        var state = sessions[session] ?? Session(epoch: 0, logs: LogRingBuffer())
        state.epoch = epoch ?? (state.epoch + 1)
        state.latest = nil
        sessions[session] = state
    }

    public func close(session: String) async {
        sessions.removeValue(forKey: session)
        await transport.close(session: session)
    }

    public func syncEpoch(_ epoch: UInt64, for session: String) {
        if var state = sessions[session] {
            state.epoch = epoch
            sessions[session] = state
        }
    }

    public func epoch(of session: String) -> UInt64? {
        sessions[session]?.epoch
    }

    public func cookies(session: String) async throws -> [String: String] {
        try await transport.cookies(session: session)
    }

    public func launches() async -> Int { await transport.launches() }
    public func dispatches() async -> Int { await transport.dispatches() }

    public func inspect(_ request: InspectRequest) async throws -> InspectObservation {
        guard var session = sessions[request.session] else {
            throw AgentFailure(code: .staleRef, message: "unknown session \(request.session)")
        }
        guard request.epoch == session.epoch else {
            throw AgentFailure(code: .staleRef, message: "epoch \(request.epoch) does not match \(session.epoch)")
        }
        let page = try await transport.snapshot(session: request.session)
        append(page.console, to: &session)
        let nodes = try AXNormalizer.normalize(page.nodes, depth: request.depth)
        let px = pixelSize(of: page.png) ?? [1, 1]
        let scale = page.devicePixelRatio == 0 ? 1 : page.devicePixelRatio
        let toPx = [scale, 0, 0, scale, 0, 0]
        let directory = artifacts.appendingPathComponent(request.session, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cleanURL = directory.appendingPathComponent("clean-\(snapshotSerial + 1).png")
        try page.png.write(to: cleanURL)
        var somImage: InspectImage?
        if request.som == true {
            let rendered = try renderer.render(cleanPNG: page.png, nodes: nodes, toPx: toPx)
            lastPills = rendered.pills
            let somURL = directory.appendingPathComponent("som-\(snapshotSerial + 1).png")
            try rendered.png.write(to: somURL)
            somImage = try InspectImage(image: somURL.path, px: px)
        }
        snapshotSerial += 1
        let snapshot = "p\(snapshotSerial)"
        let revision = (session.latest?.revision ?? 0) + 1
        var bounds: [String: AgentRect] = [:]
        for node in nodes {
            if let ref = node.ref { bounds[ref] = node.bounds }
        }
        let binding = Binding(
            epoch: session.epoch,
            snapshot: snapshot,
            expiresAt: now().addingTimeInterval(30),
            bounds: bounds,
            revision: revision,
            depth: request.depth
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
            viewport: try? AgentRect(x: 0, y: 0, width: Double(px[0]) / scale, height: Double(px[1]) / scale),
            logs: logs
        )
    }

    public func act(_ request: ActRequest) async throws -> ActReceipt {
        if let stored = ledger[request.actionId] {
            switch stored {
            case .receipt(let receipt): return receipt
            case .failure(let failure): throw failure
            }
        }
        guard var session = sessions[request.session] else {
            let failure = AgentFailure(code: .staleRef, message: "unknown session \(request.session)", actionId: request.actionId)
            ledger[request.actionId] = .failure(failure)
            throw failure
        }
        guard let binding = session.latest, binding.snapshot == request.snapshot, binding.epoch == request.epoch else {
            let failure = AgentFailure(code: .staleRef, message: "snapshot \(request.snapshot) is not current", actionId: request.actionId)
            ledger[request.actionId] = .failure(failure)
            throw failure
        }
        if now() >= binding.expiresAt {
            let failure = AgentFailure(code: .staleRef, message: "snapshot \(request.snapshot) expired", actionId: request.actionId)
            ledger[request.actionId] = .failure(failure)
            throw failure
        }
        let probe = try await transport.snapshot(session: request.session)
        append(probe.console, to: &session)
        var resolvedAction = request.action
        if let ref = request.action.ref {
            guard let stored = binding.bounds[ref], let live = bounds(of: ref, in: probe.nodes, depth: binding.depth) else {
                let failure = AgentFailure(code: .staleRef, message: "ref \(ref) is gone", actionId: request.actionId)
                ledger[request.actionId] = .failure(failure)
                sessions[request.session] = session
                throw failure
            }
            if drifted(stored, live) {
                let failure = AgentFailure(code: .staleRef, message: "ref \(ref) moved more than 2 logical units", actionId: request.actionId)
                ledger[request.actionId] = .failure(failure)
                sessions[request.session] = session
                throw failure
            }
            if request.action.op == .tap {
                resolvedAction = try ActRequest.Action(op: .tap, xy: [live.x + live.width / 2.0, live.y + live.height / 2.0])
            }
        } else if request.action.op == .tap, let norm = request.action.norm, let px = pixelSize(of: probe.png) {
            let scale = probe.devicePixelRatio == 0 ? 1 : probe.devicePixelRatio
            let vw = Double(px[0]) / scale
            let vh = Double(px[1]) / scale
            resolvedAction = try ActRequest.Action(op: .tap, xy: [norm[0] * vw, norm[1] * vh])
        }
        let page: WebPageSnapshot
        do {
            page = try await transport.perform(session: request.session, action: resolvedAction)
        } catch let fault as WebTransportFault {
            let message: String
            switch fault {
            case .outcomeUnknown(let detail): message = detail
            case .unavailable(let detail): message = detail
            }
            let failure = AgentFailure(code: .outcomeUnknown, message: message, actionId: request.actionId)
            ledger[request.actionId] = .failure(failure)
            sessions[request.session] = session
            throw failure
        }
        append(page.console, to: &session)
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
            sessions[request.session] = session
            observation = try await inspect(try InspectRequest(
                session: request.session,
                epoch: session.epoch,
                som: false,
                timeoutMs: request.timeoutMs
            ))
            session = sessions[request.session] ?? session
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
        ledger[request.actionId] = .receipt(receipt)
        sessions[request.session] = session
        return receipt
    }

    private func append(_ lines: [WebConsoleLine], to session: inout Session) {
        for line in lines {
            session.logs.append(level: line.level, message: line.message)
        }
    }

    private func logPage(_ cursor: InspectRequest.LogCursor?, session: Session) throws -> InspectLogs? {
        guard let cursor else { return nil }
        return try session.logs.page(after: cursor.after ?? 0, limit: cursor.limit)
    }

    /// Re-walk the live tree in the same order inspect used, so `@eN` stays stable until the tree shape changes.
    private func bounds(of ref: String, in nodes: [RawAccessibilityNode], depth: UInt?) -> AgentRect? {
        (try? AXNormalizer.normalize(nodes, depth: depth))?.first { $0.ref == ref }?.bounds
    }

    private func drifted(_ stored: AgentRect, _ live: AgentRect) -> Bool {
        abs(stored.x - live.x) > 2 || abs(stored.y - live.y) > 2
            || abs(stored.width - live.width) > 2 || abs(stored.height - live.height) > 2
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
        return [width, height]
    }

    private struct Session {
        var epoch: UInt64
        var logs: LogRingBuffer
        var latest: Binding?
    }

    private struct Binding {
        var epoch: UInt64
        var snapshot: String
        var expiresAt: Date
        var bounds: [String: AgentRect]
        var revision: UInt64
        var depth: UInt?
    }

    private enum Stored {
        case receipt(ActReceipt)
        case failure(AgentFailure)
    }
}
