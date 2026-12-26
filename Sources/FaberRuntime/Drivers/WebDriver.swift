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
    private var changes: [String: UUID] = [:]
    private var snapshotSerial: UInt64 = 0
    private var persistBuffers: [String: (clean: Data, cleanSHA256: String, som: Data?, somSHA256: String?, px: [Int])] = [:]
    private var persistBufferOrder: [String] = []
    private static let maxPersistBuffers = 8
    public private(set) var lastPills: [SetOfMarkRenderer.Pill] = []

    /// Consumes pre-hashed PNG bytes retained in memory during `inspect` so callers avoid disk re-reads and re-hashing.
    package func takePersistBuffer(session: String, snapshot: String) -> (clean: Data, cleanSHA256: String, som: Data?, somSHA256: String?, px: [Int])? {
        let key = "\(session)|\(snapshot)"
        persistBufferOrder.removeAll { $0 == key }
        return persistBuffers.removeValue(forKey: key)
    }

    public init(transport: any WebContextTransport, artifacts: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.artifacts = artifacts
        self.now = now
    }

    public func open(session: String, url: String, width: Int, height: Int, epoch: UInt64? = nil) async throws {
        try await change(session, epoch: epoch) {
            try await transport.open(session: session, url: url, width: width, height: height)
        }
    }

    public func navigate(session: String, url: String, width: Int, height: Int, theme: String? = nil, epoch: UInt64? = nil) async throws {
        try await change(session, epoch: epoch) {
            try await transport.navigate(session: session, url: url, width: width, height: height, theme: theme)
        }
    }

    private func change(_ session: String, epoch: UInt64?, send: () async throws -> Void) async throws {
        let prior = sessions[session]?.epoch
        guard let next = BrowserRuntime.epoch(current: prior ?? 0, supplied: epoch) else {
            throw AgentContractError.invalid("Web session epoch exhausted")
        }
        let token = UUID()
        changes[session] = token
        // Invalidate existing snapshot bindings before dispatch so a failed navigation
        // that already replaced the document (e.g. HTTP 404) cannot leave stale refs actionable.
        sessions[session]?.invalidateInput()
        defer { if changes[session] == token { changes[session] = nil } }
        try await send()
        guard BrowserRuntime.current(known: changes[session] != nil, epoch: prior == sessions[session]?.epoch,
                                     generation: changes[session] == token, latest: true) else {
            throw AgentFailure(code: .staleRef, message: "Web session changed during navigation.")
        }
        var state = sessions[session] ?? Session(epoch: 0, logs: LogRingBuffer())
        state.epoch = next
        state.invalidateInput()
        sessions[session] = state
    }

    public func close(session: String) async {
        changes[session] = nil
        sessions.removeValue(forKey: session)
        let prefix = "\(session)|"
        persistBuffers = persistBuffers.filter { !$0.key.hasPrefix(prefix) }
        persistBufferOrder.removeAll { $0.hasPrefix(prefix) }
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
        return InteractionPolicy.unverified(names, fields: fields, observation: observation, identity: identity, settings: binding.settings)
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
        let options = WebSnapshotOptions(
            mode: request.mode ?? "evidence",
            includeImage: true,
            imageFormat: request.imageFormat ?? "png",
            scale: request.scale,
            roi: request.roi
        )
        let page = try await transport.snapshot(session: request.session, options: options)
        guard var session = sessions[request.session],
              BrowserRuntime.current(known: changes[request.session] == nil, epoch: session.epoch == request.epoch,
                                     generation: session.inputGeneration == current.inputGeneration,
                                     latest: session.latest?.snapshot == current.latest?.snapshot) else {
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
        let toPx: [Double] = if let roi = request.roi, roi.count == 4 {
            [scale, 0, 0, scale, -roi[0] * scale, -roi[1] * scale]
        } else {
            [scale, 0, 0, scale, 0, 0]
        }
        let directory = artifacts.appendingPathComponent(request.session, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let serial = BrowserRuntime.epoch(current: snapshotSerial, supplied: nil),
              let revision = BrowserRuntime.epoch(current: session.latest?.revision ?? 0, supplied: nil) else {
            throw AgentContractError.invalid("Web snapshot sequence exhausted")
        }
        let lifetime = AdapterWorkflow.Limit.lifetime.value
        let cleanURL = directory.appendingPathComponent("clean-\(serial).png")
        try page.png.write(to: cleanURL)
        let cleanSHA256 = SHA256.hash(data: page.png).map { String(format: "%02x", $0) }.joined()
        var somImage: InspectImage?
        var somBytes: Data?
        var somSHA256: String?
        if request.som == true { lastPills = [] }
        if request.som == true && !nodes.isEmpty {
            let rendered = try renderer.render(cleanPNG: page.png, nodes: nodes, toPx: toPx)
            lastPills = rendered.pills
            let somURL = directory.appendingPathComponent("som-\(serial).png")
            try rendered.png.write(to: somURL)
            somBytes = rendered.png
            somSHA256 = SHA256.hash(data: rendered.png).map { String(format: "%02x", $0) }.joined()
            somImage = try InspectImage(image: somURL.path, px: px)
        }
        snapshotSerial = serial
        let snapshot = "p\(snapshotSerial)"
        // FIFO-bounded in-memory buffer for immediate daemon persist (zero disk re-read / re-hash).
        let bufKey = "\(request.session)|\(snapshot)"
        persistBufferOrder.removeAll { $0 == bufKey }
        persistBufferOrder.append(bufKey)
        persistBuffers[bufKey] = (page.png, cleanSHA256, somBytes, somSHA256, px)
        while persistBufferOrder.count > Self.maxPersistBuffers {
            let evicted = persistBufferOrder.removeFirst()
            persistBuffers.removeValue(forKey: evicted)
        }
        let binding = Binding(
            epoch: session.epoch,
            snapshot: snapshot,
            expiresAt: now().addingTimeInterval(Double(lifetime)),
            nodes: nodes,
            unfilteredNodes: tree,
            identities: AXIdentityIndex(tree),
            px: px,
            scale: scale,
            revision: revision,
            settings: page.observedSettings
        )
        session.latest = binding
        let logs = try logPage(request.logs, session: session)
        sessions[request.session] = session
        let settle: ActReceipt.Settle = BrowserRuntime.settled(page.quietFrames) ? .stable : .timeout
        return try InspectObservation(
            session: request.session,
            epoch: session.epoch,
            snapshot: snapshot,
            revision: revision,
            expiresInMs: UInt(lifetime) * 1_000,
            platform: .web,
            routeObserved: Self.route(from: page.href),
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

    /// Fast DOM/a11y-only inspection (`includeImage: false`) skipping screenshot capture and disk persistence.
    package func inspectTreeOnly(_ request: InspectRequest) async throws -> (
        snapshot: String,
        epoch: UInt64,
        revision: UInt64,
        routeObserved: String?,
        settle: ActReceipt.Settle,
        nodes: [InspectNode],
        logs: InspectLogs?
    ) {
        guard let current = sessions[request.session] else {
            throw AgentFailure(code: .staleRef, message: "unknown session \(request.session)")
        }
        guard request.epoch == current.epoch else {
            throw AgentFailure(code: .staleRef, message: "epoch \(request.epoch) does not match \(current.epoch)")
        }
        let page = try await transport.snapshot(
            session: request.session,
            options: WebSnapshotOptions(mode: request.mode ?? "fast", includeImage: false)
        )
        guard var session = sessions[request.session],
              BrowserRuntime.current(known: changes[request.session] == nil, epoch: session.epoch == request.epoch,
                                     generation: session.inputGeneration == current.inputGeneration,
                                     latest: session.latest?.snapshot == current.latest?.snapshot) else {
            throw AgentFailure(code: .staleRef, message: "Web session changed during inspection.")
        }
        append(page, to: &session)
        let tree = try AXNormalizer.normalize(page.nodes)
        let nodes = AXNormalizer.filtered(tree, for: request)
        guard let serial = BrowserRuntime.epoch(current: snapshotSerial, supplied: nil),
              let revision = BrowserRuntime.epoch(current: session.latest?.revision ?? 0, supplied: nil) else {
            throw AgentContractError.invalid("Web snapshot sequence exhausted")
        }
        let lifetime = AdapterWorkflow.Limit.lifetime.value
        snapshotSerial = serial
        let snapshot = "p\(snapshotSerial)"
        let scale = (page.devicePixelRatio.isFinite && page.devicePixelRatio > 0) ? page.devicePixelRatio : 1
        let existingPX = current.latest?.px ?? [0, 0]
        session.latest = Binding(
            epoch: session.epoch,
            snapshot: snapshot,
            expiresAt: now().addingTimeInterval(Double(lifetime)),
            nodes: nodes,
            unfilteredNodes: tree,
            identities: AXIdentityIndex(tree),
            px: existingPX,
            scale: scale,
            revision: revision,
            settings: page.observedSettings
        )
        let logs = try logPage(request.logs, session: session)
        sessions[request.session] = session
        let settle: ActReceipt.Settle = BrowserRuntime.settled(page.quietFrames) ? .stable : .timeout
        return (snapshot, session.epoch, revision, Self.route(from: page.href), settle, nodes, logs)
    }

    static func consoleAction(_ request: PreviewInputRequest, scale: Double) throws -> ActRequest.Action {
        let action = request.action
        let pixels = action.norm.map {
            [min($0[0] * Double(request.width), Double(request.width - 1)),
             min($0[1] * Double(request.height), Double(request.height - 1))]
        } ?? action.xy
        return try ActRequest.Action(op: action.op, xy: pixels?.map { $0 / scale },
            endXY: action.endXY?.map { $0 / scale }, delta: action.delta?.map { $0 / scale },
            text: action.text, key: action.key, durationMs: action.durationMs)
    }

    /// Keep the document's log cursor intact without producing a graded observation.
    package func consoleFrame(session id: String, epoch: UInt64) async throws -> Data {
        guard let current = sessions[id], current.epoch == epoch else {
            throw AgentContractError.invalid("Stale web session")
        }
        let page = try await transport.snapshot(session: id)
        guard var live = sessions[id], live.epoch == epoch,
              live.inputGeneration == current.inputGeneration, canDispatch(id) else {
            throw AgentContractError.invalid("Web session changed during capture")
        }
        append(page, to: &live)
        sessions[id] = live
        return page.png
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
        let resolved = try Self.consoleAction(request, scale: scale)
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
        let stored = ledger[request.actionId]
        let plan = BrowserRuntime.record(present: stored != nil, matching: stored?.fingerprint == fingerprint,
                                         receipt: stored?.result.isReceipt == true)
        switch (plan, stored?.result) {
        case (.dispatch, nil): break
        case (.reuse, .receipt(let receipt)): return receipt
        case (.failed, .failure(let failure)): throw failure
        default:
            throw AgentFailure(code: .outcomeUnknown, message: "Action ID already used for another request.",
                               actionId: request.actionId)
        }
        func stale() -> AgentFailure {
            let failure = AgentFailure(code: .staleRef, message: "Web session, viewport or element changed. Inspect again.",
                                       actionId: request.actionId)
            ledger[request.actionId] = (fingerprint, .failure(failure))
            return failure
        }
        guard let current = sessions[request.session], let binding = current.latest,
              BrowserRuntime.binding(present: changes[request.session] == nil, snapshot: binding.snapshot == request.snapshot,
                  epoch: current.epoch == request.epoch && binding.epoch == request.epoch,
                  fresh: now() < binding.expiresAt, ready: canDispatch(request.session)) else { throw stale() }

        // Reserve the ID before suspending. A lost reply or failed follow-up
        // inspection must never cause a second dispatch.
        let unknown = AgentFailure(code: .outcomeUnknown, message: "Web input or follow-up capture was not acknowledged.",
                                   actionId: request.actionId)
        ledger[request.actionId] = (fingerprint, .failure(unknown))
        let fastMode = request.mode == "fast"
        let probeOptions = WebSnapshotOptions(mode: fastMode ? "fast" : "evidence", includeImage: !fastMode)
        guard let probe = try? await transport.snapshot(session: request.session, options: probeOptions),
              var session = sessions[request.session], session.epoch == request.epoch else { throw stale() }
        append(probe, to: &session)
        sessions[request.session] = session
        let frameOK = fastMode
            ? (probe.devicePixelRatio == binding.scale)
            : (pixelSize(of: probe.png) == binding.px && probe.devicePixelRatio == binding.scale)
        guard InteractionPolicy.allowsInput(
            sessionMatches: session.epoch == request.epoch,
            frameMatches: session.latest?.snapshot == binding.snapshot && now() < binding.expiresAt && frameOK,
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
        switch BrowserRuntime.action(point: point.map(inside) != false, end: action.endXY.map(inside) != false,
                                     budget: (action.durationMs ?? 0) <= min(request.timeoutMs, 30_000),
                                     scroll: action.op == .scroll, located: point != nil) {
        case .dispatch: break
        case .center: point = [w / 2, h / 2]
        case .reject:
            let rejected = try ActReceipt(session: request.session, epoch: request.epoch, snapshot: request.snapshot,
                actionId: request.actionId, dispatch: .rejected, effect: .unverified, settle: .timeout)
            ledger[request.actionId] = (fingerprint, .receipt(rejected))
            return rejected
        }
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
        let observed = Self.route(from: page.href)
        let expected = request.expect?.route
        let probeTree = try? AXNormalizer.normalize(probe.nodes)
        let probeRoute = Self.route(from: probe.href)
        var effect: ActReceipt.Effect = switch BrowserRuntime.result(expected: expected != nil,
            observed: observed != nil, same: observed == expected) {
        case .verified: .verified
        case .failed: .failed
        case .unverified: .unverified
        }
        let settle: ActReceipt.Settle = BrowserRuntime.settled(page.quietFrames) ? .stable : .timeout
        var observation: InspectObservation?
        if request.thenInspect == true {
            do {
                observation = try await inspect(try InspectRequest(
                    session: request.session, epoch: session.epoch, som: false, timeoutMs: request.timeoutMs
                ))
            } catch { throw unknown }
            if expected == nil, let observation {
                let routeChanged = probeRoute != nil
                    && observation.routeObserved.map { !$0.isEmpty && $0 != probeRoute } ?? false
                func structuralDiff(_ lhs: [InspectNode], _ rhs: [InspectNode]) -> Bool {
                    if lhs.count != rhs.count { return true }
                    let rhsByRef = Dictionary(uniqueKeysWithValues: rhs.map { ($0.ref, $0) })
                    let timePattern = #/^\s*\d{1,2}:\d{2}(?::\d{2})?(?:\s*[APap][Mm])?\s*$/#
                    return lhs.contains { old in
                        guard let now = rhsByRef[old.ref] else { return true }
                        let isClockTick = !old.interactive && !now.interactive
                            && old.role == now.role && old.nativeId == now.nativeId
                            && old.name != now.name
                            && old.name.wholeMatch(of: timePattern) != nil
                            && now.name.wholeMatch(of: timePattern) != nil
                        if isClockTick { return false }
                        if old.role != now.role || old.name != now.name || old.nativeId != now.nativeId
                            || old.enabled != now.enabled || old.visible != now.visible
                            || old.toggleState != now.toggleState {
                            return true
                        }
                        return abs(old.bounds.x - now.bounds.x) > 2.0
                            || abs(old.bounds.y - now.bounds.y) > 2.0
                            || abs(old.bounds.width - now.bounds.width) > 2.0
                            || abs(old.bounds.height - now.bounds.height) > 2.0
                    }
                }
                let nodesChanged = probeTree.map { structuralDiff($0, observation.nodes) } ?? false
                if routeChanged || (observation.settle == .stable && nodesChanged) {
                    effect = .verified
                } else {
                    effect = .unverified
                }
            }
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

    /// Compare the whole destination, including query and fragment. Never log the URL.
    package static func confirmsURL(_ expected: String, observed: String?, digest: String? = nil) -> Bool {
        func normalized(_ value: String) -> String? {
            guard var parts = URLComponents(string: value), parts.host?.isEmpty == false else { return nil }
            if parts.path.isEmpty { parts.path = "/" }
            return parts.string
        }
        guard let url = normalized(expected) else { return false }
        let actual = observed.flatMap(normalized)
        if let digest {
            // Browser href can supply the implicit root slash. A redacted route
            // is not a full URL, but a conflicting absolute destination is fatal.
            let matches = (digest == urlDigest(expected) || digest == urlDigest(url))
                && (actual == nil || actual == url)
            return faber_url_proof_v1(true, matches, false, false)
        }
        return faber_url_proof_v1(false, false, actual != nil, actual == url)
    }

    package static func urlDigest(_ href: String) -> String {
        SHA256.hash(data: Data(href.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func route(from href: String) -> String? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        switch BrowserRuntime.route(fragment: url.fragment?.isEmpty == false, path: !url.path.isEmpty) {
        case .none: return nil
        case .fragment: return url.fragment
        case .path: return url.path
        }
    }

    private func pixelSize(of png: Data) -> [Int]? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        guard BrowserRuntime.validFrame(width: width, height: height) else { return nil }
        return [width, height]
    }

    // A second snapshot may have started before this dispatch. Invalidate it
    // even when the reply is lost and even if a reopened session reuses an epoch.
    private func canDispatch(_ id: String) -> Bool {
        faber_transport_dispatch_v1(pendingInputs[id] == nil && changes[id] == nil ? 0 : 1) == 1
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
        var unfilteredNodes: [InspectNode]
        var identities: AXIdentityIndex
        var px: [Int]
        var scale: Double
        var revision: UInt64
        var settings: [String: String]
    }

    private enum Stored {
        var isReceipt: Bool {
            if case .receipt = self { return true }
            return false
        }

        case receipt(ActReceipt)
        case failure(AgentFailure)
    }
}
