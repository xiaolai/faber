import FaberProtocol
import Foundation
import os

public enum ControlPlaneError: Error, LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case usage(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let message), .usage(let message):
            return message
        }
    }
}

public struct WebTargetSlot: Sendable, Equatable {
    public var targetId: String
    public var session: String
    public var url: String
    public var width: Int
    public var height: Int
    public var platform: FaberPlatform
    public var theme: String
    public var latestSnapshot: String?
    public var latestEpoch: UInt64?
}

public struct MatrixCellReceipt: Codable, Sendable, Equatable {
    public var id: String
    public var target: String
    public var route: String
    public var theme: String
    public var session: String
    public var snapshot: String
    public var epoch: UInt64
    public var settle: String
    public var routeObserved: String?
    public var ok: Bool
}

/// In-process stand-in for `faberd` web methods. One browser transport, many contexts.
public actor WebControlPlane {
    public let driver: WebDriver
    private let faults: (any WebFaultInjection)?
    // Hold a lane across actor suspension so an old inspection cannot
    // republish a closed slot or replace a newer session's evidence.
    private var busy = Set<String>()
    private var slots: [String: WebTargetSlot] = [:]
    private var latestSessionForTarget: [String: String] = [:]

    public init(transport: any WebContextTransport, artifacts: URL) {
        driver = WebDriver(transport: transport, artifacts: artifacts)
        faults = transport as? any WebFaultInjection
    }

    @TaskLocal public static var transportOverride: String?

    public static func explicitWebTransportMode(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if let override = transportOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return override.lowercased()
        }
        if let raw = environment["FABER_WEB_TRANSPORT"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw.lowercased()
        }
        return nil
    }

    public static func webTransportMode(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        explicitWebTransportMode(environment: environment) ?? "memory"
    }

    public static func makeFromEnvironment() throws -> WebControlPlane {
        let mode = webTransportMode()
        let artifacts = artifactRoot()
        switch mode {
        case "playwright":
            return WebControlPlane(transport: try PlaywrightBridge(), artifacts: artifacts)
        case "memory", "":
            return WebControlPlane(transport: InMemoryWebTransport(), artifacts: artifacts)
        default:
            throw ControlPlaneError.usage("Unknown FABER_WEB_TRANSPORT '\(mode)'. Use memory or playwright.")
        }
    }

    public static func artifactRoot() -> URL {
        if let raw = ProcessInfo.processInfo.environment["FABER_ARTIFACTS_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-artifacts", isDirectory: true)
    }

    public func list() -> [WebTargetSlot] {
        slots.values.sorted { $0.session < $1.session }
    }

    public func launches() async -> Int { await driver.launches() }
    public func dispatches() async -> Int { await driver.dispatches() }

    @discardableResult
    public func up(targetId: String, url: String, width: Int, height: Int, platform: FaberPlatform) async throws -> WebTargetSlot {
        switch BrowserRuntime.admission(web: platform == .web, id: !targetId.isEmpty, url: !url.isEmpty,
                                        viewport: width > 0 && height > 0) {
        case .open: break
        case .unsupported:
            throw ControlPlaneError.unavailable("Wave 1 admits the web driver only. \(platform.rawValue) stays offline until its guest driver lands.")
        case .invalid:
            throw ControlPlaneError.usage("target up needs an id, url, and a positive viewport")
        }
        let slot = WebTargetSlot(targetId: targetId, session: targetId, url: url, width: width,
                                 height: height, platform: platform, theme: "light")
        return try await open(slot, op: .up).0
    }

    private func open(_ initial: WebTargetSlot, op: BrowserWorkflow.Operation) async throws -> (WebTargetSlot, InspectObservation?) {
        let session = initial.session
        guard BrowserWorkflow.step(op, busy: busy.contains(session)) == .open else {
            throw ControlPlaneError.unavailable("Web target is busy")
        }
        busy.insert(session)
        defer { busy.remove(session) }
        var slot = initial
        // navigate opens a missing context with the requested color scheme before capture.
        try await driver.navigate(session: session, url: slot.url, width: slot.width,
                                  height: slot.height, theme: slot.theme)
        slot.latestEpoch = await driver.epoch(of: session)
        var observation: InspectObservation?
        var effect = BrowserWorkflow.step(op, after: .opened)
        if effect == .inspect {
            do {
                guard let epoch = slot.latestEpoch else { throw ControlPlaneError.unavailable("Missing web session epoch") }
                let sample = try await driver.inspect(try InspectRequest(session: session, epoch: epoch, som: false, timeoutMs: 5_000))
                slot.latestSnapshot = sample.snapshot
                slot.latestEpoch = sample.epoch
                observation = sample
                effect = BrowserWorkflow.step(op, after: .inspected)
            } catch {
                if BrowserWorkflow.step(op, after: .inspected, failed: true) == .cleanup {
                    await remove(slot)
                }
                throw error
            }
        }
        guard effect == .publish else {
            await remove(slot)
            throw ControlPlaneError.unavailable("Cannot publish web target")
        }
        slots[session] = slot
        latestSessionForTarget[slot.targetId] = session
        return (slot, observation)
    }

    private func remove(_ slot: WebTargetSlot) async {
        let session = slot.session
        let targetId = slot.targetId
        slots[session] = nil
        if latestSessionForTarget[targetId] == session {
            latestSessionForTarget[targetId] = nil
        }
        await driver.close(session: session)
    }

    private func lookup(_ targetId: String, op: BrowserWorkflow.Operation,
                        expected: BrowserWorkflow.Effect) throws -> WebTargetSlot {
        let session = resolve(targetId, down: op == .down) ?? targetId
        let effect = BrowserWorkflow.step(op, known: slots[session] != nil, busy: busy.contains(session))
        if effect == .busy { throw ControlPlaneError.unavailable("Web target is busy") }
        guard effect == expected, let slot = slots[session] else {
            throw ControlPlaneError.usage("unknown target \(targetId)")
        }
        return slot
    }

    public func down(targetId: String) async throws -> WebTargetSlot {
        var slot = try lookup(targetId, op: .down, expected: .close)
        busy.insert(slot.session)
        defer { busy.remove(slot.session) }
        await remove(slot)
        slot.latestSnapshot = nil
        return slot
    }

    public func set(targetId: String, theme: String?) async throws -> WebTargetSlot {
        var slot = try lookup(targetId, op: .set, expected: .edit)
        guard let theme, let scheme = FaberManifest.Theme(rawValue: theme) else {
            throw ControlPlaneError.usage("A local web theme must be light or dark")
        }
        let session = slot.session
        busy.insert(session)
        defer { busy.remove(session) }
        try await driver.navigate(session: session, url: slot.url, width: slot.width,
                                  height: slot.height, theme: scheme.rawValue)
        slot.theme = scheme.rawValue
        slot.latestEpoch = await driver.epoch(of: session)
        slot.latestSnapshot = nil
        slots[session] = slot
        return slot
    }

    public func inspect(targetId: String, som: Bool, depth: UInt?, logs: InspectRequest.LogCursor?, timeoutMs: UInt, interactive: Bool = false) async throws -> InspectObservation {
        let slot: WebTargetSlot
        do { slot = try lookup(targetId, op: .inspect, expected: .inspect) }
        catch ControlPlaneError.usage(let message) { throw AgentFailure(code: .staleRef, message: message) }
        let session = slot.session
        busy.insert(session)
        defer { busy.remove(session) }
        let epoch: UInt64?
        if let known = slot.latestEpoch {
            epoch = known
        } else {
            epoch = await driver.epoch(of: session)
        }
        guard let epoch else {
            throw AgentFailure(code: .staleRef, message: "unknown target \(targetId)")
        }
        let observation = try await driver.inspect(try InspectRequest(
            session: session,
            epoch: epoch,
            interactive: interactive,
            depth: depth,
            som: som,
            logs: logs,
            timeoutMs: timeoutMs
        ))
        guard BrowserWorkflow.step(.inspect, after: .inspected) == .publish else {
            throw ControlPlaneError.unavailable("Cannot publish web inspection")
        }
        var updated = slot
        updated.latestSnapshot = observation.snapshot
        updated.latestEpoch = observation.epoch
        slots[session] = updated
        return observation
    }

    public func act(_ request: ActRequest) async throws -> ActReceipt {
        let session = request.session
        let decision = BrowserWorkflow.step(.act, known: slots[session] != nil, busy: busy.contains(session), bound: true)
        if decision == .busy { throw ControlPlaneError.unavailable("Web target is busy") }
        guard decision == .dispatch else {
            throw AgentFailure(code: .staleRef, message: "Unknown web session", actionId: request.actionId)
        }
        busy.insert(session)
        defer { busy.remove(session) }
        if let armed = ProcessInfo.processInfo.environment["FABER_WEB_ARM_DROP_TARGET"], armed == request.session {
            await faults?.armDroppedReply(session: request.session)
            unsetenv("FABER_WEB_ARM_DROP_TARGET")
        }
        return try await driver.act(request)
    }

    public func prepareAct(
        targetId: String,
        snapshot: String?,
        epoch: UInt64?,
        actionId: String,
        action: ActRequest.Action,
        expectRoute: String?,
        timeoutMs: UInt,
        thenInspect: Bool
    ) async throws -> ActRequest {
        guard let session = resolve(targetId), let slot = slots[session] else {
            throw AgentFailure(code: .staleRef, message: "unknown target \(targetId)", actionId: actionId)
        }
        let boundSnapshot = snapshot ?? slot.latestSnapshot
        let boundEpoch = epoch ?? slot.latestEpoch
        let decision = BrowserWorkflow.step(.act, known: true, busy: busy.contains(session),
                                            bound: boundSnapshot != nil && boundEpoch != nil)
        if decision == .busy { throw ControlPlaneError.unavailable("Web target is busy") }
        guard decision == .dispatch, let boundSnapshot, let boundEpoch else {
            throw AgentFailure(code: .staleRef, message: "inspect \(targetId) before acting", actionId: actionId)
        }
        let expect = expectRoute.map { ActRequest.Expectation(route: $0) }
        return try ActRequest(
            session: session,
            epoch: boundEpoch,
            snapshot: boundSnapshot,
            actionId: actionId,
            action: action,
            expect: expect,
            timeoutMs: timeoutMs,
            thenInspect: thenInspect
        )
    }

    public func runMatrix(manifest: FaberManifest, onlyScenarios: [String], onlyTargets: [String]) async throws -> [MatrixCellReceipt] {
        var plans: [(id: String, route: String, slot: WebTargetSlot)] = []
        let desktop = DevicePosture.desktop.defaultViewport
        for id in manifest.matrix.keys.sorted() {
            guard let cell = manifest.matrix[id] else { continue }
            let selected = BrowserRuntime.grid(scenarios: onlyScenarios, id: id, targets: onlyTargets, target: cell.target)
            let target = manifest.targets[cell.target]
            let route = manifest.routes[cell.route]?.targets[cell.target]?.open
            let plan = BrowserWorkflow.cell(selected: selected,
                admitted: target?.platform == .web && target?.app != nil && route != nil,
                viewport: target?.viewport?.count == 2)
            if plan == .skip { continue }
            guard plan != .reject, let app = target?.app, let route else {
                throw ControlPlaneError.unavailable("matrix cell \(id) is not an admitted web target")
            }
            let viewport = plan == .explicit ? target?.viewport : nil
            let slot = WebTargetSlot(targetId: cell.target, session: "matrix-\(id)", url: Self.join(app: app, open: route),
                                     width: viewport?.first ?? desktop.width, height: viewport?.last ?? desktop.height,
                                     platform: .web, theme: cell.theme?.rawValue ?? "light")
            plans.append((id, cell.route, slot))
        }
        guard !plans.isEmpty else { throw ControlPlaneError.usage("matrix has no matching cells") }
        var receipts: [MatrixCellReceipt] = []
        for (id, route, slot) in plans {
            guard let observation = try await open(slot, op: .matrix).1 else {
                throw ControlPlaneError.unavailable("Missing matrix inspection")
            }
            receipts.append(MatrixCellReceipt(
                id: id,
                target: slot.targetId,
                route: route,
                theme: slot.theme,
                session: slot.session,
                snapshot: observation.snapshot,
                epoch: observation.epoch,
                settle: observation.settle.rawValue,
                routeObserved: observation.routeObserved,
                ok: AdapterWorkflow.matrixReady(
                    stable: observation.settle == .stable, gradable: observation.isGradable,
                    identity: observation.platform == .web && observation.session == slot.session,
                    route: observation.routeObserved != nil && observation.routeObserved == WebDriver.route(from: slot.url)
                )
            ))
        }
        return receipts
    }

    public func cookies(session: String) async throws -> [String: String] {
        try await driver.cookies(session: session)
    }

    private func resolve(_ targetId: String, down: Bool = false) -> String? {
        let latest = latestSessionForTarget[targetId]
        switch BrowserRuntime.selector(operation: down, latest: latest != nil, direct: slots[targetId] != nil) {
        case .missing: return nil
        case .direct: return targetId
        case .latest: return latest
        }
    }

    public static func join(app: String, open: String) -> String {
        let base = URLComponents(string: app)
        let relative = URLComponents(string: open)
        switch BrowserRuntime.join(absolute: LiveWallPolicy.http(open), path: relative?.path.hasPrefix("/") == true
                                    && open.hasPrefix("/") && !open.hasPrefix("//"), base: base != nil) {
        case .absolute: return open
        case .fallback: return app
        case .relative: break
        }
        guard var components = base, let route = relative else { return app }
        components.percentEncodedPath = route.percentEncodedPath
        components.percentEncodedQuery = route.percentEncodedQuery ?? components.percentEncodedQuery
        components.percentEncodedFragment = route.percentEncodedFragment
        return components.string ?? app
    }
}

public enum SharedWebControl {
    @TaskLocal public static var planeOverride: WebControlPlane?
    private static let store = OSAllocatedUnfairLock<WebControlPlane?>(initialState: nil)

    public static func plane() throws -> WebControlPlane {
        if let override = planeOverride {
            return override
        }
        return try store.withLock { current in
            if let current { return current }
            let made = try WebControlPlane.makeFromEnvironment()
            current = made
            return made
        }
    }
}
