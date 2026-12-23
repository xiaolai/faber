import FaberRust

extension WorkbenchWorkflow {
    package enum ProbeReadiness: UInt8 { case clear, apply, preserve }
    package static func probeReadiness(_ probe: DaemonRuntimeCapability?, desktop: Bool) -> ProbeReadiness {
        ProbeReadiness(rawValue: faber_probe_readiness_v1(probe != nil, probe?.status == "VERIFIED",
            probe.flatMap { FaberErrorLog.parseTimestamp($0.checkedAt) } != nil,
            probe?.quarantined.isEmpty == true, desktop)) ?? .clear
    }

    package enum Dismiss: UInt8 { case none, draft, pin, overlay, diff }
    package static func dismiss(draft: Bool, pin: Bool, overlay: Bool, diff: Bool) -> Dismiss {
        Dismiss(rawValue: faber_workbench_dismiss_v1(draft, pin, overlay, diff)) ?? .none
    }

    package enum Diff: UInt8 { case none, inline, focus }
    package static func diff(found: Bool, inline: Bool, target: Bool) -> Diff {
        Diff(rawValue: faber_workbench_diff_v1(found, inline, target)) ?? .none
    }

    package enum Restart: UInt8 { case ignore, start, stopFirst }
    package static func restart(present: Bool, busy: Bool, session: Bool) -> Restart {
        Restart(rawValue: faber_workbench_restart_v1(present, busy, session)) ?? .ignore
    }

    package enum Confirm: UInt8 { case ignore, stale, commit }
    package static func confirm(draft: Bool, target: Bool, valid: Bool, sameScenario: Bool) -> Confirm {
        Confirm(rawValue: faber_workbench_draft_v1(draft, target, valid, sameScenario)) ?? .ignore
    }

    package static func acceptPinReply(current: Bool, identity: Bool, pending: Bool, present: Bool) -> Bool {
        faber_pin_reply_v1(current, identity, pending, present)
    }

    package enum PreviewEffect: UInt8 { case reject, dispatch, merge }
    package static func previewEffect(current: Bool, same: Bool = false,
                                      scroll: Bool = false, previous: Bool = false) -> PreviewEffect {
        PreviewEffect(rawValue: faber_preview_effect_v1(current, same, scroll, previous)) ?? .reject
    }

    package enum Rebind: UInt8 { case keep, reset, clearMedia }
    package static func rebind(changed: Bool, media: Bool) -> Rebind {
        Rebind(rawValue: faber_rebind_v1(changed, media)) ?? .keep
    }

    package static func phoneRank(_ platform: FaberPlatform) -> UInt8 {
        faber_phone_rank_v1(UInt64(ProjectTargetPolicy.platformID(platform)))
    }

    package static func removeColumn(count: Int, member: Bool) -> Bool {
        faber_remove_column_v1(UInt64(clamping: count), member)
    }

    package static func eraMatches(_ platform: FaberPlatform, keys: Set<String>) -> Bool {
        faber_era_match_v1(keys.contains(platform.rawValue), keys.contains("apple"),
                           UInt64(ProjectTargetPolicy.platformID(platform)))
    }

    package enum Workspace: UInt8 { case standard, icon, atlas }
    package static func workspace(icon: Bool, atlas: Bool) -> Workspace {
        Workspace(rawValue: faber_workspace_mode_v1(icon, atlas)) ?? .standard
    }

    package static func focusRank(selected: Bool, frame: Bool, session: Bool) -> UInt8 {
        faber_focus_rank_v1(selected, frame, session)
    }
}

extension WorkbenchWorkflow {
    package enum Keyboard: UInt8 { case reject, key, text }

    package static func keyboard(blocked: Bool, key: Bool, text: String, controls: Bool) -> Keyboard {
        let restricted = controls || text.unicodeScalars.contains { faber_workbench_scalar_v1($0.value) }
        return Keyboard(rawValue: faber_workbench_key_v1(blocked, key, !text.isEmpty, restricted)) ?? .reject
    }

    package static func dispatch(current: Bool, same: Bool, action: ActRequest.Action,
                                 previous: ActRequest.Action?, count: Int) -> (operation: Input, delta: [Double]) {
        let plan = faber_workbench_dispatch_v1(current, same, action.op == .scroll, previous?.op == .scroll,
            UInt64(clamping: count), previous?.delta?.first ?? .nan, previous?.delta?.last ?? .nan,
            action.delta?.first ?? .nan, action.delta?.last ?? .nan)
        return (Input(rawValue: plan.operation) ?? .reject, [plan.x, plan.y])
    }

    package static func pixel(_ position: Double, _ size: Int) -> Double {
        faber_workbench_pixel_v1(position, UInt64(clamping: size))
    }

    package static func duration(_ seconds: Double) -> UInt { UInt(faber_workbench_duration_v1(seconds)) }
    package static func tap(x: Double, y: Double) -> Bool { faber_workbench_tap_v1(x, y) }
    package static func running(bound: Bool, asleep: Bool) -> Bool { faber_workbench_running_v1(bound, asleep) }

    package static func reopen(local: Bool, file: Bool, png: Bool, replace: Bool) -> Bool {
        faber_workbench_reopen_v1(local, file, png, replace)
    }

    package enum Restore: UInt8 { case keep, live, sampled }
    package static func resubscribe(media: String?, last: String?, sampled: Bool) -> Restore {
        Restore(rawValue: faber_workbench_resubscribe_v1(media != nil, media == last, last != nil, sampled)) ?? .keep
    }

    package static func precedes(_ left: Int, _ right: Int, classesDiffer: Bool, desktop: Bool, name: Bool) -> Bool {
        faber_workbench_order_v1(left != right, left < right, classesDiffer, desktop, name)
    }
}

extension WorkbenchWorkflow {
    package static func verifyRemote(connected: Bool, pending: Bool) -> Bool {
        faber_pin_verify_remote_v1(connected, pending)
    }

    package enum PinAck: UInt8 { case ignore, report, apply }
    package static func acknowledge(current: Bool, present: Bool, expected: Bool, valid: Bool) -> PinAck {
        PinAck(rawValue: faber_pin_ack_v1(current, present, expected, valid)) ?? .ignore
    }

    package static func identity(original: PinRecord, reply: PinRecord?, resolved: Bool) -> Bool {
        faber_pin_identity_v1(original.projectId == reply?.projectId, original.targetId == reply?.targetId,
            original.pinId == reply?.pinId, original.screenId == reply?.screenId,
            resolved ? reply?.status == .resolved : original.status == reply?.status)
    }

    package enum VerificationEffect: UInt8 { case ignore, local, remote, report }
    package static func verification(context: Bool, unchanged: Bool, reply: PinRecord?,
                                     original: PinRecord, requested: Bool) -> VerificationEffect {
        let valid = identity(original: original, reply: reply, resolved: false)
        if acknowledge(current: context, present: unchanged, expected: requested, valid: valid) == .report {
            return .report
        }
        return VerificationEffect(rawValue: faber_workbench_verify_pin_v1(context, unchanged, reply != nil, valid)) ?? .ignore
    }

    package static func provision(_ status: String?) -> Bool {
        var value = status ?? ""
        return value.withUTF8 { faber_workbench_provision_v1($0.baseAddress, $0.count) }
    }

    package enum Drain: UInt8 { case keep, drop, send }
    package static func drain(failure: Bool = false, same: Bool = false,
                               current: Bool = false, head: Bool = false) -> Drain {
        Drain(rawValue: faber_workbench_drain_v1(failure, same, current, head)) ?? .drop
    }
}

/// Native input payloads stay typed. Rust defines admission, queue order,
/// coalescing, cancellation and survivor selection for each source.
package struct PreviewPayloads<Source: Equatable> {
    private var rows: [(Source, ActRequest.Action)] = []
    package init() {}

    private mutating func project(_ operation: UInt8, matching: Source? = nil) {
        guard !rows.isEmpty else { return }
        var flags: [UInt8] = rows.map { $0.0 == matching ? 1 : 0 }
        let count = flags.count
        guard faber_queue_project_v1(operation, &flags, count) else {
            rows.removeAll()
            return
        }
        rows = zip(rows, flags).compactMap { $1 == 1 ? $0 : nil }
    }

    package mutating func invalidate(context: Bool = false, held: Bool = false, pin: Bool = false) {
        if faber_queue_invalidate_v1(context, held, pin) { rows.removeAll() }
    }

    package mutating func enqueue(_ action: ActRequest.Action, source: Source, current: Bool) -> WorkbenchWorkflow.Input {
        let plan = WorkbenchWorkflow.dispatch(current: current, same: rows.last?.0 == source,
            action: action, previous: rows.last?.1, count: rows.count)
        let payload: ActRequest.Action?
        switch plan.operation {
        case .reject: return .reject
        case .append: payload = action
        case .cancel: payload = nil
        case .merge:
            guard let merged = try? ActRequest.Action(op: .scroll, norm: action.norm, delta: plan.delta)
            else { return .reject }
            payload = merged
        }
        project(plan.operation.rawValue)
        if let payload { rows.append((source, payload)) }
        return plan.operation
    }

    package mutating func take() -> (Source, ActRequest.Action)? {
        let head = rows.first
        project(5)
        return head
    }

    package mutating func failed(_ source: Source) {
        project(4, matching: source)
    }
}

extension WorkbenchWorkflow {
    package struct Reset: OptionSet {
        package let rawValue: UInt8
        package init(rawValue: UInt8) { self.rawValue = rawValue }
        package static let media = Self(rawValue: 1)
        package static let scene = Self(rawValue: 2)
        package static let observations = Self(rawValue: 4)
        package static let settings = Self(rawValue: 8)
        package static let epoch = Self(rawValue: 16)
        package static let diagnostic = Self(rawValue: 32)
    }
    package static func reset(changed: Bool, media: Bool) -> Reset {
        Reset(rawValue: faber_workbench_reset_v1(changed, media))
    }
    package static func recomputeSummary(_ count: Int) -> Bool {
        faber_workbench_summary_v1(UInt64(clamping: count))
    }
    package static func browser(_ targetID: String) -> String? {
        var copy = targetID
        switch copy.withUTF8({ faber_workbench_browser_v1($0.baseAddress, $0.count) }) {
        case 1: return "Safari"
        case 2: return "Google Chrome"
        case 3: return "Mozilla Firefox"
        default: return nil
        }
    }
}

extension WorkbenchWorkflow {
    package static func pinScreen(applied: String?, selected: String, first: String?) -> String {
        switch faber_pin_screen_v1(applied != nil, !selected.isEmpty, first != nil) {
        case 1: return applied ?? ""
        case 2: return selected
        case 3: return first ?? ""
        default: return "default"
        }
    }
    package enum Save: UInt8 { case local = 1, add, resolve }
    package static func save(connected: Bool, session: Bool, resolved: Bool) -> Save {
        Save(rawValue: faber_pin_save_v1(connected, session, resolved)) ?? .local
    }

    package enum PinReply: UInt8 { case ignore, replace, select }
    package static func response(current: Bool, pending: Bool, original: PinRecord, reply: PinRecord,
                                 session: String, present: Bool, selected: Bool) -> PinReply {
        let identity = reply.projectId == original.projectId && reply.targetId == original.targetId
            && reply.session == session && reply.screenId == original.screenId
        return PinReply(rawValue: faber_pin_response_v1(current, pending, identity, present, selected)) ?? .ignore
    }
}

extension WorkbenchWorkflow {
    package struct ProjectReset: OptionSet {
        package let rawValue: UInt8
        package init(rawValue: UInt8) { self.rawValue = rawValue }
        package static let generation = Self(rawValue: 1)
        package static let pins = Self(rawValue: 2)
        package static let viewport = Self(rawValue: 4)
        package static let review = Self(rawValue: 8)
        package static let scope = Self(rawValue: 16)
        package static let focus = Self(rawValue: 32)
        package static let posture = Self(rawValue: 64)
    }

    package static func projectReset(primary: Bool, posture: Bool) -> ProjectReset {
        ProjectReset(rawValue: faber_workbench_project_v1(primary, posture))
    }

    package static func restore(saved: Bool, available: Bool) -> Bool {
        faber_workbench_restore_v1(saved, available)
    }

    package enum Cells: Equatable { case keep, declared, samples(Int) }
    package static func cells(existing: Bool, declared: Bool, count: Int) -> Cells {
        switch faber_workbench_cells_v1(existing, declared, UInt64(clamping: count)) {
        case 0: return .keep
        case 5: return .declared
        case let n: return .samples(Int(n))
        }
    }

    package static var reviewDefaults: (fixture: String, route: String, status: String) {
        let values = faber_workbench_review_defaults_v1()
        return (String(cString: values.fixture), String(cString: values.route), String(cString: values.status))
    }
}

extension WorkbenchWorkflow {
    package static func appRank(_ platform: FaberPlatform, value: String) -> UInt8? {
        var copy = value
        let rank = copy.withUTF8 { faber_app_rank_v1(ProjectTargetPolicy.platformID(platform), $0.baseAddress, $0.count) }
        return rank == 0 ? nil : rank
    }

    package enum LinuxPair: UInt8 { case unavailable, keep, reset }
    package static func linuxPair(gnome: Bool, kde: Bool, validRoute: Bool) -> LinuxPair {
        LinuxPair(rawValue: faber_workbench_linux_pair_v1(gnome, kde, validRoute)) ?? .unavailable
    }

    package static func viewport(chosen: [Int]?, current: [Int]?, fallback: [Int]) -> [Int] {
        switch faber_workbench_viewport_v1(chosen.map(validViewport) == true, current.map(validViewport) == true) {
        case 1: return chosen ?? fallback
        case 2: return current ?? fallback
        default: return fallback
        }
    }

    package static func option(valid: Bool, duplicate: Bool) -> Bool {
        faber_workbench_option_v1(valid, duplicate)
    }
}

extension WorkbenchWorkflow {
    package enum FrameStatus: UInt8 { case keep, live, sampled, issues }
    package static func frameStatus(applying: Bool, error: Bool, audit: AuditReceipt?,
                                    sampled: Bool, unverified: Bool) -> FrameStatus {
        FrameStatus(rawValue: faber_workbench_frame_status_v1(applying, error, audit?.status == .fail,
                                                               sampled, unverified)) ?? .keep
    }

    package enum External: UInt8 { case ignore, mismatch, metadata, inspect }
    package static func external(context: Bool, epoch: Bool, applying: Bool,
                                 matched: Bool, error: Bool) -> External {
        External(rawValue: faber_workbench_external_v1(context, epoch, applying, matched, error)) ?? .ignore
    }

    package enum Observed: UInt8 { case ignore, target, focus }
    package static func observed(route: Bool, desktop: Bool, focused: Bool) -> Observed {
        Observed(rawValue: faber_workbench_observed_v1(route, desktop, focused)) ?? .ignore
    }

    package enum Outcome: UInt8 { case remote, failed, uncertain }
    package static func outcome(remote: Bool, transport: Bool, ambiguous: Bool) -> Outcome {
        Outcome(rawValue: faber_workbench_outcome_v1(remote, transport, ambiguous)) ?? .uncertain
    }
}

extension WorkbenchWorkflow {
    package static func projectPins(_ pins: [PinRecord], project: String, status: PinRecord.Status? = nil) -> [PinRecord] {
        pins.filter { faber_pin_projection_v1($0.projectId == project, status != nil, $0.status == status) }
    }

    package static func stage(_ record: PinRecord, connected: Bool, session: Bool,
                              pins: inout [PinRecord], pending: inout Set<String>) -> Save? {
        let index = pins.firstIndex { $0.pinId == record.pinId && $0.projectId == record.projectId }
        guard let effect = Save(rawValue: faber_pin_stage_v1(record.status == .resolved, index != nil,
            pending.contains(record.pinId), connected, session)) else { return nil }
        if let index { pins[index] = record } else { pins.insert(record, at: 0) }
        pending.insert(record.pinId)
        return effect
    }

    package enum PinAddition { case ignore, invalid, saved, resolve(PinRecord) }

    /// A human can resolve or verify an optimistic pin before the daemon assigns its permanent ID.
    package static func acknowledgeAddition(_ reply: PinRecord, original: PinRecord, current: Bool,
        session: String, pins: inout [PinRecord], pending: inout Set<String>, selected: inout String?) throws -> PinAddition {
        guard let index = pins.firstIndex(where: {
            $0.pinId == original.pinId && $0.projectId == original.projectId && $0.session == original.session
        }) else { return .ignore }
        let edited = pins[index]
        let effect = response(current: current, pending: pending.contains(original.pinId),
            original: original, reply: reply, session: session, present: true, selected: selected == original.pinId)
        let plan = faber_pin_rebase_v1(current, pending.contains(original.pinId),
            effect != .ignore && reply.status == .open, edited.status == .resolved, edited.verifyState != nil)
        var replacement = reply
        switch plan {
        case 0: return .ignore
        case 1: return .invalid
        case 3, 5:
            guard let state = edited.verifyState,
                  let verified = try replacement.applying(.verified(state, edited.afterSha256)) else { return .invalid }
            replacement = verified
        case 2, 4: break
        default: return .invalid
        }
        let result: PinAddition
        switch plan {
        case 4, 5:
            guard let date = edited.resolvedAt,
                  let resolved = try replacement.applying(.resolved(date)) else { return .invalid }
            replacement = resolved
            result = .resolve(resolved)
        default: result = .saved
        }
        pending.remove(original.pinId)
        if case .resolve = result { pending.insert(reply.pinId) }
        pins[index] = replacement
        // A parallel pins.list can deliver the assigned ID before pins.add returns.
        if original.pinId != reply.pinId {
            pins = pins.enumerated().compactMap { offset, pin in
                offset != index && pin.pinId == reply.pinId && pin.projectId == reply.projectId ? nil : pin
            }
        }
        if effect == .select { selected = reply.pinId }
        return result
    }
}

extension WorkbenchWorkflow {
    package typealias CompareCandidate = (platform: FaberPlatform, phone: Bool, selected: Bool, frame: Bool, session: Bool)
    package struct ComparePlan {
        package let candidates: [Int]
        package let focus: Int?
        package let columns: [Int]?
    }

    package static func comparison(_ candidates: [CompareCandidate], phone: Bool, cross: Bool) -> ComparePlan {
        var items = candidates.enumerated().map { index, item in
            FaberCompareItem(index: index, platform: ProjectTargetPolicy.platformID(item.platform),
                phone: item.phone, selected: item.selected, frame: item.frame, session: item.session)
        }
        let plan = items.withUnsafeMutableBufferPointer {
            faber_workbench_compare_v1($0.baseAddress, $0.count, phone, cross)
        }
        let ordered = items.prefix(plan.matched).map(\.index)
        let columns = plan.columns > faber_compare_columns_v1() ? nil : Array(ordered.prefix(Int(plan.columns)))
        return ComparePlan(candidates: ordered, focus: items.indices.contains(plan.focus) ? plan.focus : nil,
                           columns: columns)
    }

    package static func initialCapture(_ platform: FaberPlatform) -> CaptureKind {
        faber_workbench_sampled_v1(UInt64(ProjectTargetPolicy.platformID(platform))) ? .sampledPreview : .continuousVideo
    }

    package static func restoreProject(explicit: Bool, saved: Bool = true, available: Bool = true) -> Bool {
        faber_workbench_initial_v1(explicit, saved, available)
    }
}

extension WorkbenchWorkflow {
    package enum ChangeStatus: UInt8 { case failed, settled, sampled }
    package static func changeStatus(_ status: String?, error: String?) -> ChangeStatus {
        var value = status ?? ""
        let code = value.withUTF8 { faber_workbench_change_status_v1($0.baseAddress, $0.count, error?.isEmpty == false) }
        return ChangeStatus(rawValue: code) ?? .failed
    }

    package enum SyncReply: UInt8 { case ignore, apply, report, disconnect }
    package static func syncReply(current: Bool, ticket: Bool = true, failed: Bool, preserve: Bool = true) -> SyncReply {
        SyncReply(rawValue: faber_workbench_sync_reply_v1(current, ticket, failed, preserve)) ?? .ignore
    }

    package enum Idle: UInt8 { case offline, settled, asleep, issues }
    package static func idle(asleep: Bool, frame: Bool, error: Bool) -> Idle {
        Idle(rawValue: faber_workbench_idle_v1(asleep, frame, error)) ?? .issues
    }
}

extension BrowserWorkflow {
    package static func delay(cancelled: Bool, current: Bool) -> Int {
        Int(faber_board_delay_v1(cancelled, current))
    }

    package enum Scroll: UInt8 { case stop, drop, deliver }
    package static func scroll(current: Bool, working: Bool, pending: Bool, same: Bool) -> Scroll {
        Scroll(rawValue: faber_board_scroll_v1(current, working, pending, same)) ?? .stop
    }

    package enum Release: UInt8 { case keep, close, wait }
    package static func release(owned: Bool, attached: Bool, archived: Bool, closing: Bool, refreshing: Bool) -> Release {
        Release(rawValue: faber_board_release_v1(owned, attached, archived, closing, refreshing)) ?? .keep
    }

    package enum Driver: UInt8 { case safari = 1, chrome, firefox }
    package static func driver(_ browser: ParityBrowser) -> Driver? {
        Driver(rawValue: faber_driver_product_v1(browser == .webkit, browser == .chromium, browser == .firefox))
    }

    private static func actionID(_ action: ParityAction) -> UInt64 {
        switch action {
        case .open: 0
        case .navigate: 1
        case .reload: 2
        case .scroll: 3
        case .capture: 4
        case .close: 5
        }
    }

    package enum DriverStep: UInt8 { case missing, close, duplicate, unavailable, open, resume }
    package static func driverStep(_ action: ParityAction, exists: Bool, endpoint: Bool) -> DriverStep {
        DriverStep(rawValue: faber_driver_step_v1(actionID(action), exists, endpoint)) ?? .missing
    }

    package enum Capture: UInt8 { case reject, navigate, reload, scroll, capture }
    package static func capture(_ action: ParityAction, verified: Bool, version: String, same: Bool,
                                scroll: Double?) -> Capture {
        let known = !version.isEmpty && version.lowercased() != "unknown"
        let position = scroll.map { faber_parity_position_v1(0, 0, $0) } ?? false
        return Capture(rawValue: faber_driver_capture_v1(actionID(action), verified, known, same, position)) ?? .reject
    }

    package static func evidence(width: Bool, height: Bool, pixels: Bool) -> Bool {
        faber_driver_evidence_v1(width, height, pixels)
    }

    package struct Warning: OptionSet {
        package let rawValue: UInt8
        package init(rawValue: UInt8) { self.rawValue = rawValue }
        package static let theme = Self(rawValue: 1)
        package static let locale = Self(rawValue: 2)
        package static let scroll = Self(rawValue: 4)
    }
    package static func warnings(_ command: ParityCommand, observed: Double) -> Warning {
        let aligned = command.scroll.map {
            faber_parity_compare_v2(FaberParityCompareInput(
                op: 5, b0: false, b1: false, b2: false, b3: false, b4: false, b5: false, count: 0, value: $0 - observed
            )).flag
        } ?? false
        return Warning(rawValue: faber_driver_warning_v1(command.theme == "system", command.locale == "system",
                                                         command.action == .scroll, aligned))
    }
}

extension WorkbenchWorkflow {
    package static func namedReadiness(_ receipt: TargetProvisionReceipt?, device: String?,
                                       platform: FaberPlatform) -> String? {
        let status = receipt?.status.lowercased()
        switch faber_named_ready_v1(device != nil, receipt != nil, receipt?.ok == true, status == "ready",
                                   status == "provisioned", receipt?.name == device && receipt?.platform == platform.rawValue) {
        case 0: return nil
        case 2: return "VERIFIED"
        default: return "UNKNOWN"
        }
    }

    package enum SceneState: UInt8 { case unknown, running, asleep }
    package static func sceneState(_ session: String, _ status: String?) -> SceneState {
        let status = status?.lowercased()
        return SceneState(rawValue: faber_scene_status_v1(!session.isEmpty, status == "running",
            status == "live", status == "asleep", status == "paused")) ?? .unknown
    }
}
