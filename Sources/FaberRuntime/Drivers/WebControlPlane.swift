import FaberProtocol
import Foundation
import os

public enum ControlPlaneError: Error, Equatable, Sendable {
    case unavailable(String)
    case usage(String)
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
    private var slots: [String: WebTargetSlot] = [:]
    private var latestSessionForTarget: [String: String] = [:]

    public init(transport: any WebContextTransport, artifacts: URL) {
        driver = WebDriver(transport: transport, artifacts: artifacts)
        faults = transport as? any WebFaultInjection
    }

    public static func makeFromEnvironment() throws -> WebControlPlane {
        let mode = ProcessInfo.processInfo.environment["FABER_WEB_TRANSPORT"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "memory"
        let artifacts = artifactRoot()
        switch mode {
        case "playwright":
            #if !FABER_APP_STORE
            return WebControlPlane(transport: try PlaywrightBridge(), artifacts: artifacts)
            #else
            throw ControlPlaneError.unavailable("Playwright is excluded from the App Store build")
            #endif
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
        guard platform == .web else {
            throw ControlPlaneError.unavailable("Wave 1 admits the web driver only. \(platform.rawValue) stays offline until its guest driver lands.")
        }
        guard !targetId.isEmpty, !url.isEmpty, width > 0, height > 0 else {
            throw ControlPlaneError.usage("target up needs an id, url, and a positive viewport")
        }
        let session = targetId
        try await driver.open(session: session, url: url, width: width, height: height)
        let slot = WebTargetSlot(
            targetId: targetId,
            session: session,
            url: url,
            width: width,
            height: height,
            platform: platform,
            theme: "light",
            latestSnapshot: nil,
            latestEpoch: await driver.epoch(of: session)
        )
        slots[session] = slot
        latestSessionForTarget[targetId] = session
        return slot
    }

    public func down(targetId: String) throws -> WebTargetSlot {
        guard let session = latestSessionForTarget[targetId] ?? (slots[targetId]?.session),
              var slot = slots[session] else {
            throw ControlPlaneError.usage("unknown target \(targetId)")
        }
        slots[session] = nil
        if latestSessionForTarget[targetId] == session {
            latestSessionForTarget[targetId] = nil
        }
        slot.latestSnapshot = nil
        return slot
    }

    public func set(targetId: String, theme: String?) throws -> WebTargetSlot {
        guard let session = resolve(targetId), var slot = slots[session] else {
            throw ControlPlaneError.usage("unknown target \(targetId)")
        }
        if let theme, !theme.isEmpty { slot.theme = theme }
        slots[session] = slot
        return slot
    }

    public func inspect(targetId: String, som: Bool, depth: UInt?, logs: InspectRequest.LogCursor?, timeoutMs: UInt, interactive: Bool = false) async throws -> InspectObservation {
        guard let session = resolve(targetId), let slot = slots[session] else {
            throw AgentFailure(code: .staleRef, message: "unknown target \(targetId)")
        }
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
        var updated = slot
        updated.latestSnapshot = observation.snapshot
        updated.latestEpoch = observation.epoch
        slots[session] = updated
        return observation
    }

    public func act(_ request: ActRequest) async throws -> ActReceipt {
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
        guard let boundSnapshot, let boundEpoch else {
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
        let chosen = manifest.matrix.filter { id, cell in
            (onlyScenarios.isEmpty || onlyScenarios.contains(id)) && (onlyTargets.isEmpty || onlyTargets.contains(cell.target))
        }
        guard !chosen.isEmpty else {
            throw ControlPlaneError.usage("matrix has no matching cells")
        }
        var receipts: [MatrixCellReceipt] = []
        for id in chosen.keys.sorted() {
            guard let cell = chosen[id] else { continue }
            guard let target = manifest.targets[cell.target], target.platform == .web, let app = target.app,
                  let open = manifest.routes[cell.route]?.targets[cell.target]?.open else {
                throw ControlPlaneError.unavailable("matrix cell \(id) is not an admitted web target")
            }
            let url = Self.join(app: app, open: open)
            let desktop = DevicePosture.desktop.defaultViewport
            let viewport = target.viewport ?? [desktop.width, desktop.height]
            let width = viewport.count == 2 ? viewport[0] : desktop.width
            let height = viewport.count == 2 ? viewport[1] : desktop.height
            let session = "matrix-\(id)"
            try await driver.open(session: session, url: url, width: width, height: height)
            let epoch = await driver.epoch(of: session) ?? 1
            var slot = WebTargetSlot(
                targetId: cell.target, session: session, url: url, width: width, height: height,
                platform: .web, theme: cell.theme?.rawValue ?? "light", latestSnapshot: nil, latestEpoch: epoch
            )
            slots[session] = slot
            latestSessionForTarget[cell.target] = session
            let observation = try await driver.inspect(try InspectRequest(session: session, epoch: epoch, som: false, timeoutMs: 5_000))
            slot.latestSnapshot = observation.snapshot
            slot.latestEpoch = observation.epoch
            slots[session] = slot
            receipts.append(MatrixCellReceipt(
                id: id,
                target: cell.target,
                route: cell.route,
                theme: cell.theme?.rawValue ?? "light",
                session: session,
                snapshot: observation.snapshot,
                epoch: observation.epoch,
                settle: observation.settle.rawValue,
                routeObserved: observation.routeObserved,
                ok: observation.settle == .stable
            ))
        }
        return receipts
    }

    public func cookies(session: String) async throws -> [String: String] {
        try await driver.cookies(session: session)
    }

    private func resolve(_ targetId: String) -> String? {
        if slots[targetId] != nil { return targetId }
        return latestSessionForTarget[targetId]
    }

    public static func join(app: String, open: String) -> String {
        if open.hasPrefix("http://") || open.hasPrefix("https://") { return open }
        guard open.hasPrefix("/"), !open.hasPrefix("//"), var components = URLComponents(string: app),
              let route = URLComponents(string: open) else { return app }
        components.percentEncodedPath = route.percentEncodedPath
        components.percentEncodedQuery = route.percentEncodedQuery ?? components.percentEncodedQuery
        components.percentEncodedFragment = route.percentEncodedFragment
        return components.string ?? app
    }
}

public enum SharedWebControl {
    private static let store = OSAllocatedUnfairLock<WebControlPlane?>(initialState: nil)

    public static func plane() throws -> WebControlPlane {
        try store.withLock { current in
            if let current { return current }
            let made = try WebControlPlane.makeFromEnvironment()
            current = made
            return made
        }
    }
}
