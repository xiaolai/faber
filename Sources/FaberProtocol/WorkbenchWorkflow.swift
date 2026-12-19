import FaberRust
import Foundation

/// IDs and transport objects stay with the native host. This adapter maps their
/// observed relationships to the same policy for CLI and native clients.
package enum WorkbenchWorkflow {
    /// Includes both accessibility samples around a frame on slower mobile guests.
    package static let inspectionTimeoutMs: UInt = 20_000

    package enum Scope: UInt8 { case none, focus, compare, peers, all }
    package enum RequestScope: UInt8 { case focus, visible, all }
    package enum TargetAction: UInt8 { case start, stop, provision, startAll, restart, wallInput }
    package enum Input: UInt8 { case reject, append, merge, cancel }
    package enum Scenario: UInt8 { case dispatch, unavailable, contrast, viewport }
    package enum Read: UInt8 { case stale, reconcile, close, reject, mismatch, preserve, install }
    package enum Change: UInt8 { case ignore, dispose, install, replace }
    package struct Access: OptionSet, Sendable {
        package let rawValue: UInt8
        package init(rawValue: UInt8) { self.rawValue = rawValue }
        package static let pin = Self(rawValue: 1)
        package static let scroll = Self(rawValue: 2)
        package static let invalidDraft = Self(rawValue: 4)
    }

    package static func access(archived: Bool, board: String?, revision: Bool, frames: Bool,
                               working: Bool, pin: Bool, history: Bool, draft: String?) -> Access {
        Access(rawValue: faber_board_access_v1(archived, board != nil, revision, frames, working,
                                              pin, history, draft != nil, draft == board))
    }

    package static func change(current: Bool, ownsNew: Bool, prior: String?, next: String) -> Change {
        Change(rawValue: faber_board_change_v1(current, ownsNew, prior != nil, prior == next)) ?? .ignore
    }

    package static func read(_ request: ParityRequest, _ receipt: ParityReceipt, current: Bool,
                             board: String?, closed: Bool, refreshing: Bool, pinned: Bool) -> Read {
        Read(rawValue: faber_board_read_v1(current, request.op == .status, receipt.ok,
            receipt.code == "conflict" && receipt.id == nil && request.id != nil, closed, receipt.archived,
            request.op == .mark, !receipt.columns.isEmpty, receipt.id == board, refreshing, pinned)) ?? .reject
    }

    package static func scope(_ request: RequestScope, compare: Bool) -> Scope {
        Scope(rawValue: faber_target_scope_v1(request.rawValue, compare)) ?? .none
    }

    package static func routes(_ manifest: FaberManifest, targets: [String], desktops: [String])
        -> (ids: [String], preferred: String) {
        var ids: [String] = []
        var preferred: String?
        for id in manifest.routes.keys.sorted() {
            guard let route = manifest.routes[id] else { continue }
            let bound = targets.filter { route.targets[$0] != nil }.count
            let populated = desktops.filter { route.targets[$0]?.open == "demo:populated" }.count
            let code = faber_route_scope_v1(UInt64(targets.count), UInt64(bound),
                                            UInt64(desktops.count), UInt64(populated))
            if code == 2, preferred == nil { preferred = id }
            if code == 1 || code == 2 { ids.append(id) }
        }
        return (ids, preferred ?? ids.first ?? "")
    }

    package static func selected(_ preferred: String, sameScope: Bool, routes: (ids: [String], preferred: String)) -> String {
        switch faber_route_selection_v1(routes.ids.contains(preferred), !preferred.isEmpty, sameScope) {
        case 1: preferred
        case 2: routes.preferred
        default: ""
        }
    }

    package static func matches(platform: Bool, desktop: LinuxDesktop?, device: String?, path: String?,
                                expected: URL?, sameSession: Bool) -> Bool {
        let known = path?.isEmpty == false
        let actual = known ? path.map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath() } : nil
        let matched = desktop.map { device == $0.defaultDevice }
            ?? !LinuxDesktop.allCases.contains { $0.defaultDevice == device }
        return faber_target_match_v1(platform, desktop != nil, matched, known,
                                     actual == expected?.standardizedFileURL.resolvingSymlinksInPath(), sameSession)
    }

    package static func primary(_ candidates: [(desktop: Bool, width: Int)]) -> Int? {
        var best: Int?
        for (index, target) in candidates.enumerated() {
            let previous = best.map { candidates[$0] }
            if faber_primary_target_v1(previous != nil, previous?.desktop == true,
                UInt64(clamping: previous?.width ?? 0), target.desktop, UInt64(clamping: target.width)) == 2 {
                best = index
            }
        }
        return best
    }

    package static func validViewport(_ size: [Int]) -> Bool {
        size.count == 2 && faber_linux_viewport_v1(Int64(size[0]), Int64(size[1]))
    }

    package static func scenario(populated: Bool, declared: Bool, bound: Bool, viewport: [Int]? = nil,
                                 contrast: Bool = false) -> Scenario {
        Scenario(rawValue: faber_scenario_gate_v1(populated, declared, bound, viewport != nil,
                                                contrast, viewport.map(validViewport) ?? true)) ?? .unavailable
    }

    package static func allows(_ action: TargetAction, busy: Bool, session: Bool = false, verified: Bool = false,
                               web: Bool = false, pin: Bool = false) -> Bool {
        faber_target_action_v1(action.rawValue, busy, session, verified, web, pin)
    }

    package static func accept(_ header: MediaFrameHeader, held: Bool, minimum: UInt64,
                               displayed: UInt64, sequence: UInt64) -> Bool {
        faber_frame_accept_v1(held, minimum, displayed, sequence, header.generation, header.seq)
    }

    package static func acceptsInput(focused: Bool, interactive: Bool, browser: Bool, pin: Bool, draft: Bool,
                                     held: Bool, asleep: Bool, busy: Bool, applying: Bool, error: Bool, offline: Bool) -> Bool {
        faber_input_allowed_v1(focused, interactive, browser, pin, draft, held, asleep, busy, applying, error, offline)
    }

    package static func inputFrame(_ header: MediaFrameHeader, session: String, actual: String?, epoch: UInt64,
                                   generation: UInt64, sequence: UInt64, size: Bool) -> Bool {
        faber_input_frame_v1(session == actual, MediaFrameHeader.sessionHash(session) == header.sessionHash,
                             epoch, header.generation, generation, header.seq, sequence, size)
    }

    package static func input(current: Bool, merge: Bool, count: Int) -> Input {
        Input(rawValue: faber_input_queue_v1(current, merge, UInt64(clamping: count))) ?? .reject
    }

    package static func pinAllowed(applying: Bool, missingScene: Bool, session: Bool = true,
                                   epoch: Bool = true, screen: Bool = true) -> Bool {
        faber_pin_commit_v1(applying, missingScene, session, epoch, screen)
    }

    package static func visible(_ pin: PinRecord, sceneMissing: Bool, target: String, platform: FaberPlatform,
                                screen: String, desktop: Bool, size: [Int], appearance: String?) -> Bool {
        faber_pin_visible_v1(sceneMissing, pin.targetId == target, pin.platform == platform, pin.screenId == screen,
                             desktop, size == pin.scenario.viewport, appearance == nil || appearance == pin.scenario.appearance)
    }

    private struct Snapshot: Codable {
        let savedByPID: Int32
        let pins: [PinRecord]
    }

    package static func snapshot(pins: [PinRecord], pending: inout Set<String>, pid: Int32) throws -> Data? {
        pending.formIntersection(pins.map(\.pinId))
        let records = pins.filter { faber_pin_snapshot_v1(0, pending.contains($0.pinId), $0.session.hasPrefix("offline-")) == 1 }
        guard !records.isEmpty else { return nil }
        return try JSONEncoder().encode(Snapshot(savedByPID: pid, pins: records))
    }

    package static func restore(_ data: Data, pid: Int32, allowSame: Bool, pins: inout [PinRecord],
                                pending: inout Set<String>) -> Bool {
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              faber_pin_snapshot_v1(1, snapshot.savedByPID == pid, allowSame) == 2 else { return false }
        for pin in snapshot.pins.reversed() {
            let index = pins.firstIndex { $0.pinId == pin.pinId }
            switch faber_pin_snapshot_v1(2, index != nil, false) {
            case 3: if let index { pins[index] = pin }
            case 4: pins.insert(pin, at: 0)
            default: return false
            }
            pending.insert(pin.pinId)
        }
        return true
    }
}

extension WorkbenchWorkflow {
    package enum Binding: UInt8 { case keep, detach, bind, desktop, invalidate }
    package enum Status: UInt8 { case preserve, issues, asleep, sampled, live }
    package enum Receipt: UInt8 { case discard, missing, failed, resubscribe, inspect }
    package enum Matrix: UInt8 { case unavailable, sandbox, capture, formal }
    package enum Stage: UInt8 { case initial, inspected, graded, audited }
    package enum Effect: UInt8 { case discard, inspect, grade, audit, finish, report }

    package static func binding(_ session: DaemonSessionSummary?, current: String?, busy: Bool,
                                epoch: UInt64, desktop: Bool) -> Binding {
        Binding(rawValue: faber_session_step_v1(session != nil, busy, session?.session == current,
                                               epoch, session?.epoch ?? 0, desktop)) ?? .keep
    }

    package static func status(media: Bool = false, refresh: Bool = false, preserve: Bool = false,
                               prior: Bool = false, asleep: Bool = false, sampled: Bool, extra: Bool = false) -> Status {
        Status(rawValue: faber_session_status_v1(media, refresh, preserve, prior, asleep, sampled, extra)) ?? .preserve
    }

    package static func capability(desktop: Bool, prior: Bool, verified: Bool) -> Bool {
        faber_session_capability_v1(desktop, prior, verified)
    }

    package static func preview(desktop: Bool, bound: Bool, applied: Bool, failed: Bool,
                                applying: Bool, frame: UInt64, epoch: UInt64) -> (missing: Bool, sync: Bool) {
        let flags = faber_session_preview_v1(desktop, bound, applied, failed, applying, frame, epoch)
        return (flags & 1 != 0, flags & 2 != 0)
    }

    package static func subscribe(bound: Bool, sleeping: Bool, stopping: Bool) -> Bool {
        faber_session_subscribe_v1(bound, sleeping, stopping)
    }

    package static func inspection(_ stage: Stage, current: Bool, matching: Bool = true, failed: Bool = false) -> Effect {
        Effect(rawValue: faber_session_inspect_v1(stage.rawValue, current, matching, failed)) ?? .discard
    }

    package static func receipt(current: Bool, received: Bool, failed: Bool, media: Bool,
                                epoch: UInt64, incoming: UInt64?) -> Receipt {
        Receipt(rawValue: faber_session_result_v1(current, received, failed, media, epoch, incoming ?? epoch)) ?? .discard
    }

    package static func matrix(sandbox: Bool, path: String?, current: Bool = true,
                               capture: Bool? = nil, verdict: String? = nil) -> Matrix {
        let formal = ["PASS", "FAIL"].contains(verdict?.uppercased() ?? "")
        return Matrix(rawValue: faber_session_matrix_v1(sandbox, path != nil, current,
                                                        capture.map { $0 ? 1 : 2 } ?? 0, formal)) ?? .unavailable
    }

    package static func reconcilePins(local: [PinRecord], remote: [PinRecord], project: String,
                                      pending: Set<String>) -> [PinRecord] {
        func managed(_ pin: PinRecord) -> Bool {
            faber_session_pin_merge_v1(pin.projectId == project, pending.contains(pin.pinId))
        }
        return local.filter { !managed($0) } + remote.filter(managed)
    }

    package static func scene(_ route: String, target: String, manifest: FaberManifest) -> String? {
        let direct = manifest.routes[route]?.targets[target] != nil
        let alias = manifest.routes.keys.sorted().first { manifest.routes[$0]?.targets[target]?.open == "demo:\(route)" }
        switch faber_session_route_v1(direct, alias != nil) {
        case 1: return route
        case 2: return alias
        default: return nil
        }
    }

    package static func failure(remote: Bool, uncertain: Bool) -> (issues: Bool, refresh: Bool) {
        let flags = faber_session_failure_v1(remote, uncertain)
        return (flags & 1 != 0, flags & 2 != 0)
    }

    package static func eraFinding(observed: Bool, passed: Bool, shifted: Bool) -> Bool {
        faber_session_scene_v1(observed, passed, shifted)
    }
}

extension WorkbenchWorkflow {
    /// Run only the effects emitted by Rust. Each suspension rechecks session
    /// identity and the submitted snapshot before publishing a result.
    @MainActor
    package static func refresh<Contrast: Sendable>(
        session: String, epoch: UInt64,
        current: () -> Bool,
        displayed: (InspectObservation) -> Bool,
        inspect: (InspectRequest) async throws -> InspectObservation,
        grade: (InspectObservation) async -> Contrast,
        audit: (InspectObservation) async throws -> AuditReceipt,
        showObservation: (InspectObservation) -> Void,
        showContrast: (Contrast) -> Void,
        showAudit: (AuditReceipt) -> Void,
        report: (Error, String) async -> Void
    ) async {
        var stage = Stage.initial
        var observation: InspectObservation?
        var contrast: Contrast?
        var receipt: AuditReceipt?
        var failure: Error?
        while true {
            let matches = observation.map { obs in
                obs.session == session && obs.epoch == epoch && (stage == .inspected || displayed(obs))
            } ?? true
            do {
                switch inspection(stage, current: current(), matching: matches, failed: failure != nil) {
                case .discard: return
                case .inspect:
                    observation = try await inspect(InspectRequest(session: session, epoch: epoch,
                        interactive: false, som: false, timeoutMs: inspectionTimeoutMs))
                    stage = .inspected
                case .grade:
                    guard let observation else { return }
                    showObservation(observation)
                    contrast = await grade(observation)
                    stage = .graded
                case .audit:
                    guard let contrast, let observation else { return }
                    showContrast(contrast)
                    receipt = try await audit(observation)
                    stage = .audited
                case .finish:
                    if let receipt { showAudit(receipt) }
                    return
                case .report:
                    if let failure { await report(failure, stage == .graded ? "audit.run" : "inspect") }
                    return
                }
            } catch {
                failure = error
            }
        }
    }
}

extension WorkbenchWorkflow {
    package static func discardSnapshot(at url: URL) {
        guard let data = try? Data(contentsOf: url),
              (try? JSONDecoder().decode(Snapshot.self, from: data)) != nil else { return }
        try? FileManager.default.removeItem(at: url)
    }

    package static func saveSnapshot(at url: URL, pins: [PinRecord], pending: inout Set<String>) throws {
        guard let data = try snapshot(pins: pins, pending: &pending, pid: ProcessInfo.processInfo.processIdentifier)
        else { discardSnapshot(at: url); return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    package static func loadSnapshot(at url: URL, allowSame: Bool, pins: inout [PinRecord],
                                     pending: inout Set<String>) -> Bool {
        guard let data = try? Data(contentsOf: url),
              restore(data, pid: ProcessInfo.processInfo.processIdentifier, allowSame: allowSame,
                      pins: &pins, pending: &pending) else { return false }
        discardSnapshot(at: url)
        return true
    }
}

extension WorkbenchWorkflow.RequestScope {
    package var wireName: String {
        switch self {
        case .focus: "single"
        case .visible: "visible"
        case .all: "all"
        }
    }

    package func targets(focused: String?, comparing: Bool = false, columns: [String] = [],
                         peers: [String] = [], all: [String] = []) -> [String] {
        switch WorkbenchWorkflow.scope(self, compare: comparing) {
        case .focus: focused.map { [$0] } ?? []
        case .compare: columns
        case .peers: peers
        case .all: all
        case .none: []
        }
    }
}

extension WorkbenchWorkflow {
    package struct Start: Sendable {
        package let targetId: String
        package let platform: FaberPlatform
        package let manifestPath: String?
        package let posture: FaberPosture?
        package let viewport: [Int]?
        package let baseURL, bundleId, device: String?

        package init(targetId: String, platform: FaberPlatform, manifestPath: String?, posture: FaberPosture?,
                     viewport: [Int]?, baseURL: String?, bundleId: String?, device: String?) {
            self.targetId = targetId
            self.platform = platform
            self.manifestPath = manifestPath
            self.posture = posture
            self.viewport = viewport
            self.baseURL = baseURL
            self.bundleId = bundleId
            self.device = device
        }
        package var timeout: TimeInterval { platform == .linux && device != nil ? 1_860 : 180 }
        package var params: JSONValue {
            var p: [String: JSONValue] = ["targetId": .string(targetId), "platform": .string(platform.rawValue)]
            p["manifestPath"] = manifestPath.map(JSONValue.string)
            p["posture"] = posture.map { .string($0.rawValue) }
            p["viewport"] = viewport.map { .array($0.map { .integer(Int64($0)) }) }
            p["baseURL"] = baseURL.map(JSONValue.string)
            p["bundleId"] = bundleId.map(JSONValue.string)
            p["device"] = device.map(JSONValue.string)
            return .object(p)
        }
    }

    package struct ChangeRequest: Sendable {
        package let session: String
        package let routeId, fixture, theme, contrast, locale, scope: String?
        package let textScale: Double?
        package let posture: FaberPosture?
        package let viewport: [Int]?

        package init(session: String, routeId: String?, fixture: String?, theme: String?, contrast: String?,
                     textScale: Double?, locale: String?, posture: FaberPosture?, viewport: [Int]?, scope: String?) {
            self.session = session
            self.routeId = routeId
            self.fixture = fixture
            self.theme = theme
            self.contrast = contrast
            self.textScale = textScale
            self.locale = locale
            self.posture = posture
            self.viewport = viewport
            self.scope = scope
        }

        package var timeout: TimeInterval { viewport == nil ? 30 : 90 }
        package var params: JSONValue {
            var p: [String: JSONValue] = ["session": .string(session)]
            p["routeId"] = routeId.map(JSONValue.string)
            p["fixture"] = fixture.map(JSONValue.string)
            p["theme"] = theme.map(JSONValue.string)
            p["contrast"] = contrast.map(JSONValue.string)
            p["textScale"] = textScale.map(JSONValue.number)
            p["locale"] = locale.map(JSONValue.string)
            p["posture"] = posture.map { .string($0.rawValue) }
            p["viewport"] = viewport.map { .array($0.map { .integer(Int64($0)) }) }
            p["scope"] = scope.map(JSONValue.string)
            return .object(p)
        }
    }
}
