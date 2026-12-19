import FaberRust
import Foundation

/// IDs and transport objects stay with the native host. This adapter maps their
/// observed relationships to the same policy for CLI and native clients.
package enum WorkbenchWorkflow {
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
