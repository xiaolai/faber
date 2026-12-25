import FaberRust
import FaberCore
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation

// MARK: - Subcommand AST

enum LivePinsSubcommand: Equatable, Sendable {
    case list(platform: LivePlatform?, json: Bool)
    case add(
        platform: LivePlatform,
        normalizedX: Double,
        normalizedY: Double,
        note: String,
        routeId: String?,
        fixture: String?,
        theme: LiveTheme?,
        posture: DevicePosture?,
        json: Bool
    )
    case clear(platform: LivePlatform?, json: Bool)
    case export(
        platform: LivePlatform?,
        format: LivePinnedIssueExportFormat,
        appName: String?,
        outputPath: String?,
        json: Bool
    )
}

enum LiveRunnersSubcommand: Equatable, Sendable {
    case show(platforms: [LivePlatform]?, probeAvailability: Bool, json: Bool)
    case initConfig(force: Bool, json: Bool)
    case setProfile(
        platform: LivePlatform,
        transport: RunnerTransport?,
        host: String?,
        vmName: String?,
        device: String?,
        enabled: Bool?,
        notes: String?,
        json: Bool
    )
    case check(platforms: [LivePlatform]?, json: Bool)
}

enum LiveSubcommand: Equatable, Sendable {
    case open(
        repoPath: String?,
        webBaseURL: String?,
        bundleId: String?,
        routeId: String?,
        theme: LiveTheme?,
        fixture: String?,
        posture: DevicePosture?,
        host: String?,
        platforms: [LivePlatform]?,
        allowHostWindow: Bool,
        json: Bool
    )
    case status(host: String?, platforms: [LivePlatform]?, probeAvailability: Bool, fast: Bool, json: Bool)
    case start(
        platform: LivePlatform,
        device: String?,
        posture: DevicePosture?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        baseURL: String?,
        bundleId: String?,
        allowHostWindow: Bool,
        json: Bool
    )
    case stop(
        platform: LivePlatform,
        sessionId: String?,
        host: String?,
        json: Bool
    )
    case route(
        routeId: String,
        repoPath: String,
        platform: LivePlatform,
        theme: LiveTheme?,
        fixture: String?,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        allowHostWindow: Bool,
        json: Bool
    )
    case tap(
        platform: LivePlatform,
        x: Double?,
        y: Double?,
        target: String?,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        allowHostWindow: Bool,
        json: Bool
    )
    case typeText(
        platform: LivePlatform,
        text: String,
        target: String?,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        allowHostWindow: Bool,
        json: Bool
    )
    case key(
        platform: LivePlatform,
        name: String,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        allowHostWindow: Bool,
        json: Bool
    )
    case swipe(
        platform: LivePlatform,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        durationMs: Int?,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        allowHostWindow: Bool,
        json: Bool
    )
    case wait(
        platform: LivePlatform,
        milliseconds: Int,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        json: Bool
    )
    case posture(
        platform: LivePlatform,
        state: DevicePosture,
        device: String?,
        host: String?,
        json: Bool
    )
    case install(
        platform: LivePlatform,
        appPath: String,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        json: Bool
    )
    case capture(
        routeSelector: String,
        repoPath: String,
        platforms: [LivePlatform],
        themes: [LiveTheme],
        fixture: String?,
        outputDirectory: String,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        bundleId: String?,
        settleMs: Int?,
        allowHostWindow: Bool,
        verifyVisual: Bool,
        json: Bool
    )
    case snapshot(
        platform: LivePlatform,
        outputPath: String,
        theme: LiveTheme?,
        waylandDisplay: String?,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        bundleId: String?,
        url: String?,
        repoPath: String?,
        allowHostWindow: Bool,
        verifyVisual: Bool,
        json: Bool
    )
    case axTree(
        platform: LivePlatform,
        process: String?,
        title: String?,
        maxDepth: Int?,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        allowHostWindow: Bool,
        json: Bool
    )
    case flow(
        flowId: String,
        repoPath: String,
        platform: LivePlatform,
        outputDirectory: String,
        theme: LiveTheme?,
        device: String?,
        host: String?,
        port: Int?,
        proxyJump: String?,
        bundleId: String?,
        settleMs: Int?,
        allowHostWindow: Bool,
        verifyVisual: Bool,
        json: Bool
    )
    case diff(
        beforePath: String,
        afterPath: String,
        outputContactSheetPath: String?,
        threshold: Double,
        json: Bool
    )
    case runners(LiveRunnersSubcommand)
    case pins(LivePinsSubcommand)
    case state(json: Bool)
    case errors(platform: LivePlatform?, limit: Int, clear: Bool, json: Bool)
}

// MARK: - Daemon RPC Bridge (Bug #7: avoid writer.lock refusals when faberd is running)

protocol LiveDaemonRPCClient: Sendable {
    func isAvailable() -> Bool
    func listSessions(platform: FaberPlatform) throws -> [DaemonSessionSummary]
    func call(_ method: String, params: JSONValue?) throws -> JSONValue
    func call(_ method: String, params: JSONValue?, timeout: TimeInterval?) throws -> JSONValue
}

extension LiveDaemonRPCClient {
    func call(_ method: String, params: JSONValue?, timeout: TimeInterval?) throws -> JSONValue {
        try call(method, params: params)
    }
}

struct DefaultLiveDaemonRPCClient: LiveDaemonRPCClient {
    let paths: DaemonPaths
    let timeout: TimeInterval

    init(paths: DaemonPaths = DaemonPaths.fromEnvironment(), timeout: TimeInterval = 30.0) {
        self.paths = paths
        self.timeout = timeout
    }

    func isAvailable() -> Bool {
        guard FileManager.default.fileExists(atPath: paths.controlURL.path) else {
            return false
        }
        let client = FaberDaemonClient(paths: paths, timeout: 0.75)
        return (try? client.call("daemon.health", autoLaunch: false)) != nil
    }

    func listSessions(platform: FaberPlatform) throws -> [DaemonSessionSummary] {
        struct Envelope: Decodable { let sessions: [DaemonSessionSummary] }
        let client = FaberDaemonClient(paths: paths, timeout: timeout)
        return try client.call(
            "session.list",
            params: .object(["platform": .string(platform.rawValue)]),
            autoLaunch: false
        ).decode(Envelope.self).sessions
    }

    func call(_ method: String, params: JSONValue?) throws -> JSONValue {
        try call(method, params: params, timeout: nil)
    }

    func call(_ method: String, params: JSONValue?, timeout overrideTimeout: TimeInterval?) throws -> JSONValue {
        let client = FaberDaemonClient(paths: paths, timeout: overrideTimeout ?? timeout)
        return try client.call(method, params: params, autoLaunch: false, timeout: overrideTimeout)
    }
}

/// Matches both `TreeOnlySnapshot` (`includeImage=false`) and full `InspectObservation`.
struct DaemonTreeSnapshot: Decodable, Sendable {
    let session: String
    let epoch: UInt64
    let snapshot: String
    let platform: FaberPlatform
    let routeObserved: String?
    let nodes: [InspectNode]
}

enum LiveDaemonRouter {
    static func isWriterLockHeld(sessionsFileURL: URL) -> Bool {
        LiveSessionStore.isWriterLockHeld(sessionsFileURL: sessionsFileURL)
    }

    private static func isActiveDaemonStatus(_ status: String?) -> Bool {
        guard let status = status?.trimmingCharacters(in: .whitespacesAndNewlines), !status.isEmpty else {
            return true
        }
        return ["running", "active", "ready"].contains(status.lowercased())
    }

    private static func normalizedRepoRoots(for path: String) -> Set<String> {
        let std = URL(fileURLWithPath: path).standardizedFileURL
        var roots: Set<String> = [std.path]
        if let src = LiveWallPolicy.location(std).source?.standardizedFileURL.path {
            roots.insert(src)
        }
        roots.insert(LiveWallPolicy.location(std).root.standardizedFileURL.path)
        return roots
    }

    static func targetUpHint(for platform: LivePlatform) -> String {
        platform == .web
            ? "faber target up --id <target> --url <url> --platform web"
            : "faber target up --id <target> --platform \(platform.rawValue)"
    }

    private static func isEmulatorDeviceIdentifier(_ value: String, platform: LivePlatform) -> Bool {
        switch platform {
        case .android:
            return AndroidLiveAdapter.isEmulatorSerial(value) || value.hasPrefix("avd:")
        case .harmony:
            return HarmonyOSLiveAdapter.isLocalEmulatorTarget(value) || value.hasPrefix("emulator:")
        case .ios:
            return UUID(uuidString: value) != nil
        default:
            return false
        }
    }

    static func devicesMatch(platform: LivePlatform, sessionDevice: String, requestedDevice: String) -> Bool {
        if sessionDevice == requestedDevice { return true }
        guard platform == .ios || platform == .android || platform == .harmony else {
            return false
        }
        let physicalPrefix = "physical:"
        let reqHasPrefix = requestedDevice.hasPrefix(physicalPrefix)
        let sessHasPrefix = sessionDevice.hasPrefix(physicalPrefix)
        guard reqHasPrefix || sessHasPrefix else {
            return false
        }
        let reqBody = (reqHasPrefix ? String(requestedDevice.dropFirst(physicalPrefix.count)) : requestedDevice)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let sessBody = (sessHasPrefix ? String(sessionDevice.dropFirst(physicalPrefix.count)) : sessionDevice)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reqBody.isEmpty, !sessBody.isEmpty else {
            return false
        }
        if platform == .android || platform == .harmony {
            guard !isEmulatorDeviceIdentifier(reqBody, platform: platform),
                  !isEmulatorDeviceIdentifier(sessBody, platform: platform) else {
                return false
            }
            return reqBody == sessBody
        }
        // iOS hardware UDIDs are matched case-insensitively across `physical:<udid>` and stripped forms.
        return reqBody.caseInsensitiveCompare(sessBody) == .orderedSame
    }

    static func resolveSession(
        client: any LiveDaemonRPCClient,
        platform: LivePlatform,
        device: String?,
        host: String?,
        repoPath: String? = nil
    ) throws -> DaemonSessionSummary {
        let faberPlatform = PlatformCapabilityMetadata.descriptor(for: platform).faberPlatform
        let all = try client.listSessions(platform: faberPlatform)
        let normHost = LiveSessionStore.normalizedOptional(host)
        let normDevice = LiveSessionStore.normalizedOptional(device)
        let expectedRoots = repoPath.map { normalizedRepoRoots(for: $0) }
        let matches = all.filter { session in
            guard session.platform == faberPlatform.rawValue else { return false }
            guard isActiveDaemonStatus(session.status) else { return false }
            if let normDevice {
                guard let dev = LiveSessionStore.normalizedOptional(session.device),
                      devicesMatch(platform: platform, sessionDevice: dev, requestedDevice: normDevice) else {
                    return false
                }
            }
            if let normHost {
                // Require explicit matching host metadata; missing host must NOT match --host local.
                guard let sessionHost = LiveSessionStore.normalizedOptional(session.host),
                      sessionHost == normHost else {
                    return false
                }
            }
            if let expectedRoots {
                guard let manifestPath = LiveSessionStore.normalizedOptional(session.manifestPath) else {
                    return false
                }
                let sessionRoots = normalizedRepoRoots(for: manifestPath)
                guard !expectedRoots.isDisjoint(with: sessionRoots) else {
                    return false
                }
            }
            return true
        }
        guard !matches.isEmpty else {
            throw CLIError.runtime(
                "No active matching faberd session found for '\(platform.rawValue)' (host=\(normHost ?? "any"), device=\(normDevice ?? "any"), repo=\(repoPath ?? "any")). Start one via '\(targetUpHint(for: platform))' (direct live-sessions.json writes are disabled while faberd holds writer.lock)."
            )
        }
        guard matches.count == 1, let selected = matches.first else {
            let ids = matches.map { "\($0.session)(host=\($0.host ?? "local"),device=\($0.device ?? "-"))" }.joined(separator: ", ")
            throw CLIError.runtime(
                "Ambiguous faberd sessions for '\(platform.rawValue)': \(ids). Disambiguate with --host and/or --device."
            )
        }
        return selected
    }

    static func resolveSnapshot(
        client: any LiveDaemonRPCClient,
        session: DaemonSessionSummary,
        forceRefresh: Bool = false
    ) throws -> String {
        if !forceRefresh, let snap = session.snapshot, !snap.isEmpty {
            return snap
        }
        // Always request includeImage=true so faberd persists a fresh, driver-bound snapshot
        // (avoids reusing a ledger snapshot invalidated by an intervening tree-only ax-tree call).
        let raw = try client.call(
            "inspect",
            params: .object([
                "session": .string(session.session),
                "epoch": .unsigned(session.epoch),
                "includeImage": .bool(true),
                "timeoutMs": .integer(10_000),
            ])
        )
        let obs = try raw.decode(InspectObservation.self)
        return obs.snapshot
    }

    private static func parseTargetSetOutcome(
        response: JSONValue,
        sessionId: String
    ) -> (status: String, unverifiedSettings: [String]) {
        guard case .object(let root) = response,
              case .object(let bySession)? = root["resultsBySession"],
              case .object(let item)? = bySession[sessionId] else {
            return ("unknown", [])
        }
        let status: String
        if case .string(let s)? = item["status"], !s.isEmpty {
            status = s
        } else {
            status = "unknown"
        }
        var unverified: [String] = []
        if case .array(let list)? = item["unverifiedSettings"] {
            unverified = list.compactMap { entry in
                if case .string(let s) = entry { return s }
                return nil
            }
        }
        return (status, unverified)
    }

    static func performRoute(
        client: any LiveDaemonRPCClient,
        platform: LivePlatform,
        routeId: String,
        repoPath: String,
        theme: LiveTheme?,
        fixture: String?,
        device: String?,
        host: String?
    ) throws -> LiveActionReceipt {
        let session = try resolveSession(
            client: client, platform: platform, device: device, host: host, repoPath: repoPath
        )
        var params: [String: JSONValue] = [
            "session": .string(session.session),
            "routeId": .string(routeId),
        ]
        if let theme { params["theme"] = .string(theme.rawValue) }
        if let fixture = LiveSessionStore.normalizedOptional(fixture) { params["fixture"] = .string(fixture) }
        let response = try client.call("target.set", params: .object(params))
        let outcome = parseTargetSetOutcome(response: response, sessionId: session.session)
        let ok = outcome.status == "settled" && outcome.unverifiedSettings.isEmpty
        let unverifiedSuffix = outcome.unverifiedSettings.isEmpty
            ? ""
            : ", unverified=[\(outcome.unverifiedSettings.joined(separator: ","))]"
        return LiveActionReceipt(
            ok: ok,
            platform: platform,
            sessionId: session.session,
            action: "navigate",
            detail: "Routed \(platform.rawValue) daemon session '\(session.session)' to '\(routeId)' via faberd (status=\(outcome.status)\(unverifiedSuffix)).",
            commands: ["faberd:target.set"]
        )
    }

    static func performPosture(
        client: any LiveDaemonRPCClient,
        platform: LivePlatform,
        state: DevicePosture,
        device: String?,
        host: String?
    ) throws -> LiveActionReceipt {
        let session = try resolveSession(client: client, platform: platform, device: device, host: host)
        let response = try client.call(
            "target.set",
            params: .object([
                "session": .string(session.session),
                "posture": .string(state.rawValue),
            ])
        )
        let outcome = parseTargetSetOutcome(response: response, sessionId: session.session)
        let ok = outcome.status == "settled" && outcome.unverifiedSettings.isEmpty
        let unverifiedSuffix = outcome.unverifiedSettings.isEmpty
            ? ""
            : ", unverified=[\(outcome.unverifiedSettings.joined(separator: ","))]"
        return LiveActionReceipt(
            ok: ok,
            platform: platform,
            sessionId: session.session,
            action: "posture",
            detail: "Updated posture of \(platform.rawValue) daemon session '\(session.session)' to '\(state.rawValue)' via faberd (status=\(outcome.status)\(unverifiedSuffix)).",
            commands: ["faberd:target.set"]
        )
    }

    static func performStop(
        client: any LiveDaemonRPCClient,
        platform: LivePlatform,
        sessionId: String?,
        device: String?,
        host: String?
    ) throws -> LiveActionReceipt {
        let resolvedSessionId: String
        if let explicit = LiveSessionStore.normalizedOptional(sessionId) {
            let faberPlatform = PlatformCapabilityMetadata.descriptor(for: platform).faberPlatform
            let normHost = LiveSessionStore.normalizedOptional(host)
            let matches = try client.listSessions(platform: faberPlatform).filter { candidate in
                guard candidate.session == explicit, candidate.platform == faberPlatform.rawValue else {
                    return false
                }
                if let normHost {
                    guard let candidateHost = LiveSessionStore.normalizedOptional(candidate.host),
                          candidateHost == normHost else {
                        return false
                    }
                }
                return true
            }
            guard matches.count == 1, let matched = matches.first else {
                throw CLIError.runtime(
                    "No faberd session '\(explicit)' matches platform '\(platform.rawValue)' (host=\(normHost ?? "any")). Refusing cross-platform/host stop."
                )
            }
            resolvedSessionId = matched.session
        } else {
            let session = try resolveSession(client: client, platform: platform, device: device, host: host)
            resolvedSessionId = session.session
        }
        let raw = try client.call("session.stop", params: .object(["session": .string(resolvedSessionId)]))
        var ok = true
        if case .object(let obj) = raw, case .bool(let stopped)? = obj["ok"] {
            ok = stopped
        }
        return LiveActionReceipt(
            ok: ok,
            platform: platform,
            sessionId: resolvedSessionId,
            action: "stop",
            detail: ok
                ? "Stopped \(platform.rawValue) daemon session '\(resolvedSessionId)' via faberd."
                : "faberd reported stop incomplete for session '\(resolvedSessionId)'.",
            commands: ["faberd:session.stop"]
        )
    }

    static func performAction(
        client: any LiveDaemonRPCClient,
        platform: LivePlatform,
        action: LiveInputAction,
        device: String?,
        host: String?
    ) throws -> LiveActionReceipt {
        let session = try resolveSession(client: client, platform: platform, device: device, host: host)
        // Always capture a fresh snapshot so neither web nor native actions reuse a stale
        // pre-interaction or tree-only snapshot.
        let snapshot = try resolveSnapshot(
            client: client,
            session: session,
            forceRefresh: true
        )
        let rpcAction: ActRequest.Action
        var timeoutMs: UInt = 10_000
        switch action {
        case .tap(let x, let y, let target):
            if let cleanTarget = LiveSessionStore.normalizedOptional(target) {
                rpcAction = try ActRequest.Action(op: .tap, target: cleanTarget)
            } else if let x, let y {
                rpcAction = try ActRequest.Action(op: .tap, xy: [x, y])
            } else {
                throw CLIError.usage("tap requires --target or numeric --x and --y.")
            }
        case .type(let text, let target):
            rpcAction = try ActRequest.Action(op: .type, target: LiveSessionStore.normalizedOptional(target), text: text)
        case .key(let name):
            rpcAction = try ActRequest.Action(op: .key, key: name)
        case .swipe(let x1, let y1, let x2, let y2, let durationMs):
            if let durationMs, (durationMs < 0 || durationMs > 30_000) {
                throw CLIError.usage("Invalid swipe durationMs '\(durationMs)': expected 0...30000.")
            }
            rpcAction = try ActRequest.Action(
                op: .swipe,
                xy: [x1, y1],
                endXY: [x2, y2],
                durationMs: durationMs.map { UInt($0) }
            )
            if let durationMs, durationMs > 0 {
                timeoutMs = max(10_000, UInt(durationMs) + 5_000)
            }
        case .wait(let ms):
            guard ms >= 0, ms <= 30_000 else {
                throw CLIError.usage("Invalid wait duration '\(ms)': expected 0...30000 ms.")
            }
            let clampedMs = UInt(ms)
            rpcAction = try ActRequest.Action(op: .wait, durationMs: clampedMs)
            timeoutMs = max(10_000, clampedMs + 5_000)
        case .posture(let state):
            return try performPosture(client: client, platform: platform, state: state, device: device, host: host)
        }
        let actRequest = try ActRequest(
            session: session.session,
            epoch: session.epoch,
            snapshot: snapshot,
            actionId: UUID().uuidString,
            action: rpcAction,
            timeoutMs: timeoutMs,
            thenInspect: true
        )
        let rpcTimeout = max(30.0, TimeInterval(timeoutMs) / 1000.0 + 10.0)
        let raw = try client.call("act", params: try JSONValue(encoding: actRequest), timeout: rpcTimeout)
        let receipt = try raw.decode(ActReceipt.self)
        let outcome = receipt.outcome(for: actRequest)
        let ok = outcome != .failed
        return LiveActionReceipt(
            ok: ok,
            platform: platform,
            sessionId: session.session,
            action: action.actionName,
            detail: "Executed '\(action.actionName)' on daemon session '\(session.session)' via faberd (dispatch=\(receipt.dispatch.rawValue), effect=\(receipt.effect.rawValue), settle=\(receipt.settle.rawValue)).",
            commands: ["faberd:act"]
        )
    }

    private static func checkedBoundInt(_ value: Double, field: String) throws -> Int {
        let rounded = value.rounded()
        guard rounded.isFinite, let converted = Int(exactly: rounded) else {
            throw CLIError.runtime("AX node coordinate '\(field)' (\(value)) is outside representable Int range.")
        }
        return converted
    }

    private static func buildAXHierarchy(from nodes: [InspectNode]) throws -> [LiveAXNode] {
        var nodesByRef: [String: InspectNode] = [:]
        var childrenByParent: [String: [Int]] = [:]
        var rootIndices: [Int] = []
        for node in nodes {
            if let ref = node.ref, !ref.isEmpty {
                nodesByRef[ref] = node
            }
        }
        for (idx, node) in nodes.enumerated() {
            if let parent = node.parentRef, !parent.isEmpty, nodesByRef[parent] != nil, parent != node.ref {
                childrenByParent[parent, default: []].append(idx)
            } else {
                rootIndices.append(idx)
            }
        }
        func convert(_ idx: Int, visiting: Set<String>) throws -> LiveAXNode {
            let node = nodes[idx]
            let nextVisiting: Set<String>
            if let ref = node.ref, !ref.isEmpty {
                nextVisiting = visiting.union([ref])
            } else {
                nextVisiting = visiting
            }
            let childIndices = node.ref.flatMap { childrenByParent[$0] } ?? []
            var children: [LiveAXNode] = []
            children.reserveCapacity(childIndices.count)
            for childIdx in childIndices {
                if let childRef = nodes[childIdx].ref, nextVisiting.contains(childRef) {
                    continue
                }
                children.append(try convert(childIdx, visiting: nextVisiting))
            }
            return LiveAXNode(
                automationId: node.nativeId ?? node.ref ?? "",
                name: node.name,
                controlType: node.role,
                bounds: LiveAXBounds(
                    x: try checkedBoundInt(node.bounds.x, field: "x"),
                    y: try checkedBoundInt(node.bounds.y, field: "y"),
                    width: try checkedBoundInt(node.bounds.width, field: "width"),
                    height: try checkedBoundInt(node.bounds.height, field: "height")
                ),
                isEnabled: node.enabled,
                hasKeyboardFocus: false,
                toggleState: node.toggleState,
                children: children
            )
        }
        return try rootIndices.map { try convert($0, visiting: []) }
    }

    static func performAXTree(
        client: any LiveDaemonRPCClient,
        platform: LivePlatform,
        process: String?,
        title: String?,
        maxDepth: Int?,
        device: String?,
        host: String?
    ) throws -> LiveAXTreeReceipt {
        if LiveSessionStore.normalizedOptional(process) != nil || LiveSessionStore.normalizedOptional(title) != nil {
            throw CLIError.usage(
                "Window selectors (--process/--title) are not supported by faberd inspect; omit them to inspect the active daemon session."
            )
        }
        let session = try resolveSession(client: client, platform: platform, device: device, host: host)
        var params: [String: JSONValue] = [
            "session": .string(session.session),
            "epoch": .unsigned(session.epoch),
            "includeImage": .bool(false),
            "timeoutMs": .integer(10_000),
        ]
        if let maxDepth, maxDepth > 0 {
            params["depth"] = .integer(Int64(maxDepth))
        }
        let raw = try client.call("inspect", params: .object(params))
        let obs = try raw.decode(DaemonTreeSnapshot.self)
        let children = try buildAXHierarchy(from: obs.nodes)
        let root = LiveAXNode(
            automationId: session.targetId,
            name: obs.routeObserved ?? session.routeId ?? session.targetId,
            controlType: "root",
            bounds: LiveAXBounds(x: 0, y: 0, width: 0, height: 0),
            isEnabled: true,
            hasKeyboardFocus: false,
            children: children
        )
        return LiveAXTreeReceipt(
            ok: true,
            platform: platform,
            host: session.host ?? "faberd",
            process: session.targetId,
            title: session.routeId,
            tree: root,
            commands: ["faberd:inspect"]
        )
    }
}

// MARK: - Live Command Handlers

enum LiveCommands {
    /// Keep local diagnostics available when the daemon is down. Never start
    /// a runtime, refresh a guest, or return a frozen screenshot in inventory.
    private static func inventory<T: Encodable>(_ report: T, platforms: [LivePlatform]? = nil, host: String? = nil) throws -> String {
        guard case .object(var fields) = try JSONValue(encoding: report) else {
            throw CLIError.usage("Expected a live report.")
        }
        let client = FaberDaemonClient.forEnvironment(timeout: 0.5)
        if host == nil, FaberDaemonClient.isControlSocketPresent(),
           case .object(var summary)? = try? client.call("console.inventory", autoLaunch: false),
           case .array(let rows)? = summary["sessions"] {
            if let platforms, !platforms.isEmpty {
                summary["sessions"] = .array(rows.filter { row in
                    guard case .object(let item) = row, case .string(let id)? = item["platform"] else { return false }
                    return platforms.contains { $0.rawValue == id }
                })
            }
            fields["console"] = .object(summary)
        } else {
            fields["console"] = .object(["available": .bool(false)])
        }
        return try CLIRunner.encodeJSON(JSONValue.object(fields))
    }

    private static func routeDocument(at path: String) throws -> (URL, RouteManifest) {
        let location = LiveWallPolicy.location(URL(fileURLWithPath: path))
        let file = location.source ?? RouteManifest.manifestURL(inRepo: location.root)
        return (file, try RouteManifest.load(from: file))
    }

    static func run(
        _ subcommand: LiveSubcommand,
        manager: LiveSessionManager = LiveSessionManager(),
        daemonClient injectedDaemonClient: (any LiveDaemonRPCClient)? = nil
    ) throws -> CLIOutput {
        let daemonClient: any LiveDaemonRPCClient = injectedDaemonClient ?? DefaultLiveDaemonRPCClient()
        let writerLocked = LiveDaemonRouter.isWriterLockHeld(sessionsFileURL: manager.sessionsFileURL)
        func isDaemonActive() -> Bool {
            daemonClient.isAvailable()
        }
        func requireDaemonOrStandalone() throws -> Bool {
            if isDaemonActive() { return true }
            if writerLocked {
                throw CLIError.runtime(
                    "faberd holds writer.lock but did not respond on control socket; refusing direct live-sessions.json write."
                )
            }
            return false
        }

        func rejectEndpointOverrides(port: Int?, proxyJump: String?) throws {
            if port != nil || LiveSessionStore.normalizedOptional(proxyJump) != nil {
                throw CLIError.usage(
                    "Endpoint overrides (--port / --proxy-jump) cannot be applied to faberd-managed sessions; omit them or stop faberd to use direct SSH."
                )
            }
        }

        switch subcommand {
        case .open(let repoPath, let webBaseURL, let bundleId, let routeId, let theme, let fixture, let posture, let host, let platforms, let allowHostWindow, let json):
            let resolvedRepoPath: String
            let explicit = repoPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let state = explicit ? nil : try manager.liveWallStateStore.readIfPresent()
            let saved = LiveWallPolicy.setting(state?.manifestPath) ?? state?.repoPath
            switch faber_open_project_v1(explicit, saved?.isEmpty == false) {
            case 1: resolvedRepoPath = repoPath ?? ""
            case 2: resolvedRepoPath = saved ?? ""
            default:
                throw CLIError.usage("Missing required --repo <path> option for 'live open'.")
            }
            let repoURL = URL(fileURLWithPath: resolvedRepoPath).standardizedFileURL
            let receipt = try manager.openWorkspace(
                repoURL: repoURL,
                webBaseURL: webBaseURL,
                bundleId: bundleId,
                routeId: routeId,
                theme: theme,
                fixture: fixture,
                posture: posture,
                host: host,
                platforms: platforms,
                allowHostWindow: allowHostWindow
            )
            var bridgeWarning = ""
            do {
                _ = try OrthogonalCommands.appOpen(
                    manifestPath: repoURL.path,
                    workspace: nil,
                    lens: nil,
                    source: "live-open",
                    json: true
                )
            } catch {
                bridgeWarning = "Warning: live Workbench switch bridge skipped: \(error.localizedDescription)\n"
            }
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: bridgeWarning, exitCode: 0)
            }
            return CLIOutput(
                stdout: "Opened Live Wall workspace '\(receipt.app)' at \(receipt.repoPath) (route=\(receipt.selectedRouteId ?? "-"), web=\(receipt.webBaseURL ?? "-"), bundleId=\(receipt.targetBundleId ?? "-")).\n",
                stderr: bridgeWarning,
                exitCode: 0
            )

        case .status(let host, let platforms, let probeAvailability, let fast, let json):
            let report = try manager.status(
                host: host,
                platforms: platforms ?? LivePlatform.allCases,
                probeAvailability: probeAvailability,
                fast: fast
            )
            if json {
                return CLIOutput(stdout: try inventory(report, platforms: platforms, host: host) + "\n", stderr: "", exitCode: report.liveErrors.readError == nil ? 0 : 1)
            }
            var lines: [String] = ["Faber Live OS Status (host=\(report.host))"]
            lines.append("Inventory only. Workbench verification requires target smoke.")
            for cap in report.capabilities {
                let state = cap.available ? (cap.implemented ? "AVAILABLE" : "TOOLS_ONLY") : "UNAVAILABLE"
                let toolsSummary = cap.tools.map { "\($0.tool)=\($0.available ? "yes" : "no")" }.joined(separator: ", ")
                lines.append("  [T\(cap.tier)] \(cap.platform.rawValue): \(state) (\(toolsSummary))")
            }
            if !report.activeSessions.isEmpty {
                lines.append("Active Sessions:")
                for sess in report.activeSessions {
                    lines.append("  \(sess.sessionId) [\(sess.platform.rawValue)] host=\(sess.host) device=\(sess.device ?? "default")")
                }
            }
            if let diagnostics = report.liveErrors.workbench {
                lines.append("Workbench unverified · last hour: \(diagnostics.errorCount) errors, \(diagnostics.warningCount) warnings")
            }
            if report.liveErrors.activeErrorCount > 0 {
                lines.append("Live Errors (\(report.liveErrors.activeErrorCount)):")
                if let banner = report.liveErrors.lastBannerError {
                    let scope = banner.platform?.rawValue ?? "global"
                    lines.append("  [banner:\(scope)/\(banner.source)] \(banner.message)")
                } else if let top = report.liveErrors.lastErrorMessage {
                    lines.append("  [banner] \(top)")
                }
                for item in report.liveErrors.platformErrors {
                    lines.append("  [\(item.platform.rawValue)] \(item.message) (at \(item.capturedAt))")
                }
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: report.liveErrors.readError == nil ? 0 : 1)

        case .start(let platform, let device, let posture, let host, let port, let proxyJump, let baseURL, let bundleId, let allowHostWindow, let json):
            if try requireDaemonOrStandalone() {
                throw CLIError.runtime(
                    "faberd owns session persistence while running; start sessions via '\(LiveDaemonRouter.targetUpHint(for: platform))' instead of legacy 'faber live start'."
                )
            }
            let scheduler = try GuestScheduler.sharedPersistentScheduler()
            let resolvedHost = try manager.runnerRegistry.resolvedHost(
                for: platform, explicitHost: LiveSessionStore.normalizedOptional(host)
            )
            let explicitDevice = LiveSessionStore.normalizedOptional(device)
            let faberPlatform = PlatformCapabilityMetadata.descriptor(for: platform).faberPlatform
            let machinesDoc = MachinesRegistry.loadOrDefault().document
            let physicalMode = machinesDoc.platformConfig(for: faberPlatform).activeMode == .physicalDevice
            var effectiveHost = resolvedHost
            var rawDevice = try manager.runnerRegistry.resolvedDevice(
                for: platform, explicitDevice: explicitDevice
            )
            if PlatformCapabilityMetadata.descriptor(for: platform).family == .mobile {
                if physicalMode {
                    let activeSerial = machinesDoc.resolvedDeviceSerial(for: faberPlatform)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let nonEmptySerial = (activeSerial?.isEmpty == false) ? activeSerial : nil
                    if explicitDevice == nil || (platform == .ios && explicitDevice?.lowercased() == "booted") {
                        rawDevice = nonEmptySerial ?? (explicitDevice?.lowercased() == "booted" ? nil : rawDevice)
                    } else {
                        rawDevice = explicitDevice
                    }
                    if rawDevice == nil {
                        throw LiveRuntimeError.unavailable(
                            "No physical \(platform.rawValue) device configured or specified in physical_device mode."
                        )
                    }
                } else if explicitDevice == nil, let reg = rawDevice {
                    let isStoredPhysical: Bool
                    switch platform {
                    case .ios: isStoredPhysical = reg.hasPrefix("physical:") || UUID(uuidString: reg) == nil
                    case .android: isStoredPhysical = reg.hasPrefix("physical:") || (!AndroidLiveAdapter.isEmulatorSerial(reg) && !reg.hasPrefix("avd:"))
                    case .harmony: isStoredPhysical = reg.hasPrefix("physical:") || (reg.contains(":") && !reg.hasPrefix("emulator:") && !HarmonyOSLiveAdapter.isLocalEmulatorTarget(reg))
                    default: isStoredPhysical = false
                    }
                    if isStoredPhysical { rawDevice = nil }
                }
            }
            let isConnectedAndroidPhysical: (String) -> Bool = { target in
                let android = AndroidLiveAdapter(executor: manager.executor)
                return android.discoverPhysicalDevices(host: effectiveHost).contains { $0.serial == target }
            }
            let isConnectedHarmonyPhysical: (String) -> Bool = { target in
                let harmony = HarmonyOSLiveAdapter(executor: manager.executor)
                return harmony.discoverHDCTargets(host: effectiveHost).contains(target)
            }
            var canonicalDevice = MobileDeviceSelector.canonicalize(
                platform: platform,
                device: rawDevice,
                physicalMode: physicalMode,
                isConnectedPhysicalAndroidTarget: (platform == .android && !physicalMode && explicitDevice != nil) ? isConnectedAndroidPhysical : nil,
                isConnectedPhysicalHarmonyTarget: (platform == .harmony && !physicalMode && explicitDevice != nil) ? isConnectedHarmonyPhysical : nil
            )
            if platform == .ios, let dev = canonicalDevice, dev.hasPrefix("physical:") {
                canonicalDevice = try IOSLiveAdapter(executor: manager.executor)
                    .resolveCanonicalPhysicalUDID(dev, host: effectiveHost)
            }
            if platform == .linux, let currentHost = effectiveHost,
               machinesDoc.resolvedLinuxRemoteKind() == .bareMetalSSH {
                if let explicitDevice, !LocalVMManager.isManagedLinuxDesktop(.linux, name: explicitDevice) {
                    guard explicitDevice.caseInsensitiveCompare("local") != .orderedSame else {
                        throw LiveRuntimeError.invalidInput("Bare-metal SSH Linux device override cannot be 'local'.")
                    }
                    let validated = try SSHConnectionSpec.parse(explicitDevice).canonicalHostString
                    canonicalDevice = validated
                    effectiveHost = validated
                } else {
                    canonicalDevice = currentHost
                }
            }
            let adapterDevice: String? = canonicalDevice
            let canonical = GuestScheduler.canonicalGuestDescriptor(
                platform: faberPlatform,
                host: effectiveHost,
                device: canonicalDevice,
                targetId: nil
            )
            let configuredRAM: UInt64?
            switch LiveWallPolicy.reservation(faberPlatform, preview: canonical.workloadKind == .browserPreview,
                local: canonical.host == "local", vm: LocalVMManager.supportedPlatforms.contains(platform)) {
            case .webGuest:
                configuredRAM = try LocalVMManager(reservationCoordinator: scheduler)
                    .configuredRAM(platform: .macos, name: nil)
            case .platform:
                configuredRAM = try? LocalVMManager(reservationCoordinator: scheduler)
                    .configuredRAM(platform: platform, name: canonicalDevice)
            case .none:
                configuredRAM = nil
            }
            let jobRequest = GuestJobRequest(
                host: canonical.host,
                guest: canonical.guest,
                platform: faberPlatform,
                workloadKind: canonical.workloadKind,
                jobId: "live-start-\(platform.rawValue)-\(canonical.guest)",
                hostGuestRAMBytes: configuredRAM,
                requiresExclusiveForeground: canonical.requiresExclusiveForeground,
                measured: false,
                standaloneHostPlatform: canonical.standaloneHostPlatform
            )
            let decision = try scheduler.submit(jobRequest, enqueueOnTemporaryShortage: false)
            let lease: GuestLease
            switch decision {
            case .admitted(let admitted):
                lease = admitted
            case .queued(_, _, let reason), .rejected(let reason), .unavailable(let reason):
                let charge = ResourceGovernor.Reservation(platform: faberPlatform, guestRAMBytes: configuredRAM)
                throw ResourceGovernor.Refusal(
                    reason: reason,
                    usage: scheduler.governor.usage,
                    requestedBytes: charge.ramBytes,
                    requiredDiskBytes: ResourceGovernor.diskFloorBytes
                        + scheduler.governor.usage.cloneGrowthBytes
                        + charge.growthBytes,
                    availableDiskBytes: nil
                )
            }
            let session: LiveSession
            do {
                session = try manager.startReserved(
                    platform: platform,
                    options: LiveStartOptions(
                        device: adapterDevice,
                        posture: posture,
                        host: effectiveHost,
                        port: port,
                        proxyJump: proxyJump,
                        baseURL: baseURL,
                        bundleId: bundleId,
                        allowHostWindow: allowHostWindow
                    ),
                    allowHostFallback: false,
                    allowDeviceFallback: false
                )
            } catch {
                throw scheduler.recordStartFailure(leaseId: lease.leaseId, error: error)
            }
            _ = try scheduler.confirmLaunched(leaseId: lease.leaseId, processIdentity: session.sessionId)
            let warningLine = session.metadata["wallProjectionWarning"].map {
                "Warning: live session registered, but wall projection update failed: \($0)\n"
            } ?? ""
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(session) + "\n", stderr: warningLine, exitCode: 0)
            }
            return CLIOutput(
                stdout: "Started live session \(session.sessionId) on \(session.platform.rawValue) (host=\(session.host), device=\(session.device ?? "default")).\n",
                stderr: warningLine,
                exitCode: 0
            )

        case .stop(let platform, let sessionId, let host, let json):
            if try requireDaemonOrStandalone() {
                let receipt = try LiveDaemonRouter.performStop(
                    client: daemonClient, platform: platform, sessionId: sessionId,
                    device: nil, host: host
                )
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
                }
                return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            let scheduler = try GuestScheduler.sharedPersistentScheduler()
            let candidates = try scheduler.store.activeRecords()
            let preStopSessions = (try? manager.sessionStore.loadSessions()) ?? []
            let receipt = try manager.stop(platform: platform, sessionId: sessionId, host: host)
            let stoppedSession = receipt.sessionId.flatMap { id in
                preStopSessions.first { $0.platform == platform && $0.sessionId == id }
            }
            try scheduler.reconcileLiveStop(receipt, candidates: candidates, session: stoppedSession)
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .route(let routeId, let repoPath, let platform, let theme, let fixture, let device, let host, let port, let proxyJump, let allowHostWindow, let json):
            let (document, manifest) = try routeDocument(at: repoPath)
            if try requireDaemonOrStandalone() {
                try rejectEndpointOverrides(port: port, proxyJump: proxyJump)
                let receipt = try LiveDaemonRouter.performRoute(
                    client: daemonClient, platform: platform, routeId: routeId,
                    repoPath: document.path, theme: theme, fixture: fixture,
                    device: device, host: host
                )
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
                }
                return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            let receipt = try manager.navigate(
                manifest: manifest,
                routeId: routeId,
                platform: platform,
                theme: theme,
                fixture: fixture,
                host: host,
                device: device,
                port: port,
                proxyJump: proxyJump,
                repoPath: document.path,
                allowHostWindow: allowHostWindow
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .tap(let platform, let x, let y, let target, let device, let host, let port, let proxyJump, let allowHostWindow, let json):
            if try requireDaemonOrStandalone() {
                try rejectEndpointOverrides(port: port, proxyJump: proxyJump)
                let receipt = try LiveDaemonRouter.performAction(
                    client: daemonClient, platform: platform, action: .tap(x: x, y: y, target: target),
                    device: device, host: host
                )
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
                }
                return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            let receipt = try manager.input(
                platform: platform,
                action: .tap(x: x, y: y, target: target),
                host: host,
                device: device,
                port: port,
                proxyJump: proxyJump,
                allowHostWindow: allowHostWindow
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .typeText(let platform, let text, let target, let device, let host, let port, let proxyJump, let allowHostWindow, let json):
            if try requireDaemonOrStandalone() {
                try rejectEndpointOverrides(port: port, proxyJump: proxyJump)
                let receipt = try LiveDaemonRouter.performAction(
                    client: daemonClient, platform: platform, action: .type(text: text, target: target),
                    device: device, host: host
                )
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
                }
                return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            let receipt = try manager.input(
                platform: platform,
                action: .type(text: text, target: target),
                host: host,
                device: device,
                port: port,
                proxyJump: proxyJump,
                allowHostWindow: allowHostWindow
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .key(let platform, let name, let device, let host, let port, let proxyJump, let allowHostWindow, let json):
            if try requireDaemonOrStandalone() {
                try rejectEndpointOverrides(port: port, proxyJump: proxyJump)
                let receipt = try LiveDaemonRouter.performAction(
                    client: daemonClient, platform: platform, action: .key(name: name),
                    device: device, host: host
                )
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
                }
                return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            let receipt = try manager.input(
                platform: platform,
                action: .key(name: name),
                host: host,
                device: device,
                port: port,
                proxyJump: proxyJump,
                allowHostWindow: allowHostWindow
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .swipe(let platform, let x1, let y1, let x2, let y2, let durationMs, let device, let host, let port, let proxyJump, let allowHostWindow, let json):
            if try requireDaemonOrStandalone() {
                try rejectEndpointOverrides(port: port, proxyJump: proxyJump)
                let receipt = try LiveDaemonRouter.performAction(
                    client: daemonClient, platform: platform,
                    action: .swipe(x1: x1, y1: y1, x2: x2, y2: y2, durationMs: durationMs),
                    device: device, host: host
                )
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
                }
                return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            let receipt = try manager.input(
                platform: platform,
                action: .swipe(x1: x1, y1: y1, x2: x2, y2: y2, durationMs: durationMs),
                host: host,
                device: device,
                port: port,
                proxyJump: proxyJump,
                allowHostWindow: allowHostWindow
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .wait(let platform, let milliseconds, let device, let host, let port, let proxyJump, let json):
            if try requireDaemonOrStandalone() {
                try rejectEndpointOverrides(port: port, proxyJump: proxyJump)
                let receipt = try LiveDaemonRouter.performAction(
                    client: daemonClient, platform: platform, action: .wait(durationMs: milliseconds),
                    device: device, host: host
                )
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
                }
                return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            let receipt = try manager.input(
                platform: platform,
                action: .wait(durationMs: milliseconds),
                host: host,
                device: device,
                port: port,
                proxyJump: proxyJump
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .posture(let platform, let state, let device, let host, let json):
            if try requireDaemonOrStandalone() {
                let receipt = try LiveDaemonRouter.performPosture(
                    client: daemonClient, platform: platform, state: state,
                    device: device, host: host
                )
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
                }
                return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            let receipt = try manager.input(
                platform: platform,
                action: .posture(state),
                host: host,
                device: device
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .install(let platform, let appPath, let device, let host, let port, let proxyJump, let json):
            let receipt = try manager.installApp(
                platform: platform,
                appPath: appPath,
                device: device,
                host: host,
                port: port,
                proxyJump: proxyJump
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .capture(let routeSelector, let repoPath, let platforms, let themes, let fixture, let outputDirectory, let device, let host, let port, let proxyJump, let bundleId, let settleMs, let allowHostWindow, let verifyVisual, let json):
            if try requireDaemonOrStandalone() {
                throw CLIError.runtime(
                    "faberd owns session persistence while running; capture matrices via 'faber matrix' instead of legacy 'faber live capture'."
                )
            }
            let (document, manifest) = try routeDocument(at: repoPath)
            let outURL = URL(fileURLWithPath: outputDirectory).standardizedFileURL
            let report = try manager.captureMatrix(
                manifest: manifest,
                routeSelector: routeSelector,
                platforms: platforms,
                themes: themes,
                fixture: fixture,
                outputDirectory: outURL,
                host: host,
                device: device,
                bundleId: bundleId,
                settleMs: settleMs,
                port: port,
                proxyJump: proxyJump,
                repoPath: document.path,
                allowHostWindow: allowHostWindow,
                verifyVisual: verifyVisual
            )
            let exitCode: Int32 = report.ok ? 0 : 1
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: exitCode)
            }
            var lines: [String] = [
                "LIVE CAPTURE \(report.ok ? "PASS" : "FAIL"): \(report.captures.count) screenshots -> \(report.outputDirectory)",
            ]
            for cap in report.captures {
                lines.append("  [\(cap.platform.rawValue)] \(cap.routeId ?? "-") (\(cap.theme?.rawValue ?? "-")) -> \(cap.outputPath) (\(cap.bytes) bytes)")
            }
            for err in report.errors {
                lines.append("  ERROR: \(err)")
            }
            return CLIOutput(
                stdout: report.ok ? lines.joined(separator: "\n") + "\n" : "",
                stderr: report.ok ? "" : lines.joined(separator: "\n") + "\n",
                exitCode: exitCode
            )

        case .snapshot(let platform, let outputPath, let theme, let waylandDisplay, let device, let host, let port, let proxyJump, let bundleId, let url, let repoPath, let allowHostWindow, let verifyVisual, let json):
            if try requireDaemonOrStandalone() {
                throw CLIError.runtime(
                    "faberd owns session persistence while running; capture snapshots via 'faber inspect --target <id>' or stop faberd before running legacy 'faber live snapshot'."
                )
            }
            let outURL = URL(fileURLWithPath: outputPath).standardizedFileURL
            let resolvedRepoPath = repoPath.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            let receipt = try manager.snapshot(
                platform: platform,
                outputPath: outURL.path,
                theme: theme,
                waylandDisplay: waylandDisplay,
                host: host,
                device: device,
                bundleId: bundleId,
                port: port,
                proxyJump: proxyJump,
                url: url,
                repoPath: resolvedRepoPath,
                allowHostWindow: allowHostWindow,
                verifyVisual: verifyVisual
            )
            let exitCode: Int32 = receipt.ok ? 0 : 1
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: exitCode)
            }
            return CLIOutput(
                stdout: "LIVE SNAPSHOT \(receipt.ok ? "PASS" : "FAIL"): [\(receipt.platform.rawValue)] -> \(receipt.outputPath) (\(receipt.bytes) bytes)\n",
                stderr: "",
                exitCode: exitCode
            )

        case .axTree(let platform, let process, let title, let maxDepth, let device, let host, let port, let proxyJump, let allowHostWindow, let json):
            let receipt: LiveAXTreeReceipt
            if isDaemonActive() {
                try rejectEndpointOverrides(port: port, proxyJump: proxyJump)
                receipt = try LiveDaemonRouter.performAXTree(
                    client: daemonClient, platform: platform, process: process, title: title,
                    maxDepth: maxDepth, device: device, host: host
                )
            } else {
                receipt = try manager.axTree(
                    platform: platform,
                    process: process,
                    title: title,
                    maxDepth: maxDepth,
                    host: host,
                    device: device,
                    port: port,
                    proxyJump: proxyJump,
                    allowHostWindow: allowHostWindow
                )
            }
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            var lines: [String] = [
                "LIVE AX-TREE [\(receipt.platform.rawValue)] host=\(receipt.host) root=\(receipt.tree.controlType) '\(receipt.tree.name)' (id=\(receipt.tree.automationId))",
            ]
            func appendTree(_ node: WindowsAXNode, indent: String) {
                lines.append("\(indent)- \(node.controlType) name='\(node.name)' id='\(node.automationId)' bounds=(\(node.bounds.x),\(node.bounds.y),\(node.bounds.width)x\(node.bounds.height)) enabled=\(node.isEnabled)")
                for child in node.children {
                    appendTree(child, indent: indent + "  ")
                }
            }
            appendTree(receipt.tree, indent: "  ")
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)

        case .flow(let flowId, let repoPath, let platform, let outputDirectory, let theme, let device, let host, let port, let proxyJump, let bundleId, let settleMs, let allowHostWindow, let verifyVisual, let json):
            if try requireDaemonOrStandalone() {
                throw CLIError.runtime(
                    "faberd owns session persistence while running; run flows via 'faber app route' / 'faber act' or stop faberd before running legacy 'faber live flow'."
                )
            }
            let (document, manifest) = try routeDocument(at: repoPath)
            let outURL = URL(fileURLWithPath: outputDirectory).standardizedFileURL
            let report = try manager.runFlow(
                manifest: manifest,
                flowId: flowId,
                platform: platform,
                outputDirectory: outURL,
                theme: theme,
                host: host,
                device: device,
                bundleId: bundleId,
                settleMs: settleMs,
                port: port,
                proxyJump: proxyJump,
                repoPath: document.path,
                allowHostWindow: allowHostWindow,
                verifyVisual: verifyVisual
            )
            let exitCode: Int32 = report.ok ? 0 : 1
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: exitCode)
            }
            var lines: [String] = [
                "LIVE FLOW \(report.ok ? "PASS" : "FAIL"): \(report.flowId) on \(report.platform.rawValue) (\(report.steps.count) steps)",
            ]
            for step in report.steps {
                lines.append("  [\(step.stepIndex)] \(step.fromRoute) --(\(step.action))--> \(step.toRoute): \(step.ok ? "OK" : "FAIL") \(step.detail)")
            }
            return CLIOutput(
                stdout: report.ok ? lines.joined(separator: "\n") + "\n" : "",
                stderr: report.ok ? "" : lines.joined(separator: "\n") + "\n",
                exitCode: exitCode
            )

        case .diff(let beforePath, let afterPath, let outputContactSheetPath, let threshold, let json):
            let beforeURL = URL(fileURLWithPath: beforePath).standardizedFileURL
            let afterURL = URL(fileURLWithPath: afterPath).standardizedFileURL
            let outURL = outputContactSheetPath.map { URL(fileURLWithPath: $0).standardizedFileURL }
            let receipt = try VisualDiffEngine.diffImages(
                beforeURL: beforeURL,
                afterURL: afterURL,
                outputContactSheetURL: outURL,
                threshold: threshold
            )
            let exitCode: Int32 = receipt.passed ? 0 : 1
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: exitCode)
            }
            var lines: [String] = [
                "LIVE DIFF \(receipt.passed ? "PASS" : "FAIL"): pixelDiff=\(String(format: "%.2f%%", receipt.pixelDiffPercent)) (threshold=\(String(format: "%.2f%%", receipt.threshold * 100.0))), dHash=\(receipt.dhashDistance)/64",
                "  before: \(receipt.before) (\(receipt.beforeSize.width)x\(receipt.beforeSize.height))",
                "  after:  \(receipt.after) (\(receipt.afterSize.width)x\(receipt.afterSize.height))",
            ]
            if let sheet = receipt.contactSheetPath {
                lines.append("  sheet:  \(sheet)")
            }
            if let structural = receipt.structuralDelta {
                lines.append("  bounds: moved=\(structural.movedCount), added=\(structural.addedIds.count), removed=\(structural.removedIds.count), maxCenterDelta=\(structural.maxCenterDeltaPx)px")
            }
            return CLIOutput(
                stdout: receipt.passed ? lines.joined(separator: "\n") + "\n" : "",
                stderr: receipt.passed ? "" : lines.joined(separator: "\n") + "\n",
                exitCode: exitCode
            )

        case .runners(let sub):
            let report: LiveRunnersReport
            var runnersExitCode: Int32 = 0
            switch sub {
            case .show(let platforms, let probe, let json):
                report = manager.inspectRunners(probeAvailability: probe, platforms: platforms ?? LivePlatform.allCases)
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: 0)
                }
            case .initConfig(let force, let json):
                report = try manager.initRunnersConfig(force: force)
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: 0)
                }
            case .setProfile(let platform, let transport, let host, let vmName, let device, let enabled, let notes, let json):
                report = try manager.setRunnerProfile(
                    platform: platform,
                    transport: transport,
                    host: host,
                    vmName: vmName,
                    device: device,
                    enabled: enabled,
                    notes: notes
                )
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: 0)
                }
            case .check(let platforms, let json):
                report = manager.inspectRunners(probeAvailability: true, platforms: platforms ?? LivePlatform.allCases)
                let allOK = LiveWallPolicy.runnersReady(report.runners.map { ($0.enabled, $0.available) })
                runnersExitCode = allOK ? 0 : 1
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: runnersExitCode)
                }
            }
            var lines: [String] = [
                "Faber Fleet Runners (source=\(report.source), config=\(report.configPath))",
            ]
            for entry in report.runners {
                let state = entry.available ? "AVAILABLE" : (entry.enabled ? "UNAVAILABLE" : "DISABLED")
                let targetDesc: String
                switch entry.transport {
                case .local: targetDesc = "local"
                case .ssh: targetDesc = "ssh://\(entry.host)"
                case .vm: targetDesc = "vm://\(entry.vmName ?? "default")"
                }
                lines.append("  \(entry.platform.rawValue): \(state) [\(targetDesc)] configured=\(entry.configured ? "yes" : "no")")
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: runnersExitCode)

        case .pins(let sub):
            switch sub {
            case .list(let platform, let json):
                let report = manager.pinsReport(platform: platform)
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: report.readError == nil ? 0 : 1)
                }
                if let message = report.readError {
                    return CLIOutput(stdout: "", stderr: message + "\n", exitCode: 1)
                }
                var lines = ["Faber Live Pins (\(report.issueCount), path=\(report.stateFilePath))"]
                for item in report.issues {
                    lines.append("  [\(item.platform.rawValue)] route=\(item.routeId) \(item.normalizedPoint.formattedLabel): \(item.note)")
                }
                return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: report.readError == nil ? 0 : 1)

            case .add(let platform, let x, let y, let note, let routeId, let fixture, let theme, let posture, let json):
                let report = try manager.addPin(
                    platform: platform,
                    normalizedX: x,
                    normalizedY: y,
                    note: note,
                    routeId: routeId,
                    fixture: fixture,
                    theme: theme,
                    posture: posture
                )
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: 0)
                }
                return CLIOutput(stdout: "Pinned issue on \(platform.rawValue) (\(report.issueCount) total).\n", stderr: "", exitCode: 0)

            case .clear(let platform, let json):
                let report = try manager.clearPins(platform: platform)
                if json {
                    return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: 0)
                }
                return CLIOutput(stdout: "Cleared pinned issues (\(report.issueCount) remaining).\n", stderr: "", exitCode: 0)

            case .export(let platform, let format, let appName, let outputPath, let json):
                let resolvedFormat: LivePinnedIssueExportFormat = LiveWallPolicy.exportJSON(
                    request: json ? true : nil, preferred: format == .json) ? .json : .markdown
                let resolvedApp = appName ?? "Faber App"
                let report = manager.pinsReport(platform: platform)
                if let message = report.readError {
                    return CLIOutput(stdout: json ? try CLIRunner.encodeJSON(report) + "\n" : "",
                                     stderr: message + "\n", exitCode: 1)
                }
                let exported = resolvedFormat == .json
                    ? LivePinnedIssueExporter.exportJSON(app: resolvedApp, issues: report.issues)
                    : LivePinnedIssueExporter.exportMarkdown(app: resolvedApp, issues: report.issues)
                if let outputPath {
                    let outURL = URL(fileURLWithPath: outputPath).standardizedFileURL
                    try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data((exported + "\n").utf8).write(to: outURL, options: .atomic)
                }
                return CLIOutput(stdout: exported + "\n", stderr: "", exitCode: 0)
            }

        case .state(let json):
            let report = manager.wallStateReport()
            if json {
                return CLIOutput(stdout: try inventory(report) + "\n", stderr: "", exitCode: report.readError == nil ? 0 : 1)
            }
            let st = report.state
            var lines: [String] = [
                "Faber Live Wall State (exists=\(report.exists ? "yes" : "no"), path=\(report.stateFilePath))",
                "  updatedAt=\(st.updatedAt) repo=\(st.repoPath ?? "-") route=\(st.selectedRouteId ?? "-") flow=\(st.selectedFlowId ?? "-")",
                "  appearance=\(st.appearance?.rawValue ?? "-") fixture=\(st.fixture ?? "-") posture=\(st.posture?.rawValue ?? "-") webBaseURL=\(st.webBaseURL ?? "-") bundleId=\(st.targetBundleId ?? "-")",
                "  activeErrorCount=\(report.activeErrorCount)",
            ]
            if let action = st.lastActionMessage, !action.isEmpty {
                lines.append("  lastAction: \(action)")
            }
            if let banner = st.lastBannerError {
                lines.append("  lastBannerError [\(banner.platform?.rawValue ?? "global")/\(banner.source)]: \(banner.message)")
            } else if let err = st.lastErrorMessage, !err.isEmpty {
                lines.append("  lastError: \(err)")
            }
            for platform in LivePlatform.allCases {
                if let frame = st.frame(for: platform) {
                    if let err = frame.error, !err.isEmpty {
                        lines.append("  frame[\(platform.rawValue)]: ERROR \(err) (at \(frame.capturedAt), source=\(frame.source))")
                    } else {
                        lines.append("  frame[\(platform.rawValue)]: \(frame.bytes) bytes -> \(frame.path) (at \(frame.capturedAt), source=\(frame.source))")
                    }
                }
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: report.readError == nil ? 0 : 1)

        case .errors(let platform, let limit, let clear, let json):
            let report = try manager.wallErrorsReport(platform: platform, limit: limit, clear: clear)
            if json {
                return CLIOutput(stdout: try inventory(report, platforms: platform.map { [$0] }) + "\n", stderr: "", exitCode: report.readError == nil ? 0 : 1)
            }
            var lines: [String] = [
                "Faber Live Errors (active=\(report.activeErrorCount), cleared=\(report.cleared ? "yes" : "no"), path=\(report.stateFilePath))",
            ]
            if let diagnostics = report.workbench {
                lines.append("Workbench unverified · last hour: \(diagnostics.errorCount) errors, \(diagnostics.warningCount) warnings")
                for entry in diagnostics.recent {
                    lines.append("  \(entry.timestamp) [\(entry.source.rawValue)/\(entry.rpcMethod ?? entry.component)] \(entry.message)")
                }
            }
            if let banner = report.lastBannerError {
                lines.append("  banner [\(banner.platform?.rawValue ?? "global")/\(banner.source)/\(banner.action ?? "-")]: \(banner.message) (\(banner.timestamp))")
            } else if let err = report.lastErrorMessage, !err.isEmpty {
                lines.append("  banner: \(err)")
            }
            for item in report.platformErrors {
                lines.append("  card[\(item.platform.rawValue)] (\(item.source), \(item.capturedAt)): \(item.message)")
            }
            if !report.errorHistory.isEmpty {
                lines.append("  history (\(report.errorHistory.count)):")
                for entry in report.errorHistory {
                    lines.append("    \(entry.timestamp) [\(entry.platform?.rawValue ?? "global")/\(entry.source)/\(entry.action)] \(entry.message)")
                }
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: report.readError == nil ? 0 : 1)
        }
    }
}
