import FaberRust
import Foundation

package enum LiveWallPolicy {
    package static func failingHit(_ node: InspectNode, platform: FaberPlatform) -> Bool {
        let rect = node.hit ?? node.bounds
        return faber_wall_hit_v1(ProjectTargetPolicy.platformID(platform), node.interactive,
                                 node.enabled, rect.width, rect.height)
    }

    package static func failingText(_ node: InspectNode) -> Bool {
        let title = bytes(node.role) { faber_wall_string_v1(0, $0) }
        let cjk = (node.text ?? node.name).unicodeScalars.contains { faber_wall_cjk_v1($0.value) }
        return faber_wall_text_v1(node.truncated == true,
            title, !node.name.isEmpty, cjk,
            node.fontSizePt ?? 0, node.lineHeightPt ?? .nan)
    }

    package static func backoff(_ error: Error, attempt: UInt64) -> Int? {
        let ms = faber_wall_backoff_v1(error is POSIXError, attempt)
        return ms == 0 ? nil : Int(ms)
    }

    package static func cursor(index: Int, count: Int, after: Bool, forward: Bool) -> Int? {
        Int(exactly: faber_wall_cursor_v1(UInt64(bitPattern: Int64(index)), UInt64(clamping: count), after, forward))
    }

    package enum Change: UInt8 { case none, add, remove }
    package static func toggle(selected: Bool, count: Int) -> Change {
        Change(rawValue: faber_wall_toggle_v1(selected, UInt64(clamping: count))) ?? .none
    }

    package static func missing(platform: FaberPlatform, implemented: Bool, available: Bool, host: String) -> Bool {
        faber_wall_missing_v1(ProjectTargetPolicy.platformID(platform), implemented, available,
                              bytes(host) { faber_wall_string_v1(1, $0) })
    }

    package static func stale(_ message: String, missing: Bool, available: Bool, mac: Bool,
                              allow: Bool, host: String) -> Bool {
        bytes(message) { text in
            bytes(host) { faber_wall_stale_message_v1(text, $0, missing, available, mac, allow) }
        }
    }

    private static func bytes<T>(_ value: String, _ run: (FaberWallString) -> T) -> T {
        var copy = value
        return copy.withUTF8 { run(FaberWallString(data: $0.baseAddress, count: $0.count)) }
    }

    package static func fileManifest(_ ext: String) -> Bool {
        bytes(ext) { faber_wall_string_v1(2, $0) }
    }

    package static func location(_ url: URL) -> (root: URL, source: URL?) {
        guard fileManifest(url.pathExtension) else { return (url.standardizedFileURL, nil) }
        let document = ProjectDocument(url)
        return (document.root, document.source)
    }

    package static func http(_ link: String) -> Bool {
        bytes(link) { faber_wall_string_v1(4, $0) }
    }

    package static func setting(_ text: String?) -> String? {
        guard let text, bytes(text, { faber_wall_string_v1(5, $0) }) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package static func install(repository: Bool, defaults: Bool, web: String?, bundle: String?)
      -> (remember: Bool, web: String?, bundle: String?) {
        let bits = faber_wall_install_v1(repository, defaults, web != nil, bundle != nil)
        return (bits & 1 != 0, bits & 2 != 0 ? web : nil, bits & 4 != 0 ? bundle : nil)
    }

    package enum Pick: UInt8 { case ignore, route, emptyFlow, flow }
    package static func pick(flow: Bool, found: Bool, hasStep: Bool = false) -> Pick {
        Pick(rawValue: faber_wall_pick_v1(flow, found, hasStep)) ?? .ignore
    }

    package static func attach(_ platform: FaberPlatform) -> Bool {
        faber_wall_attach_v1(ProjectTargetPolicy.platformID(platform))
    }

    package static func replace(current: UInt64, next: UInt64) -> Bool {
        faber_wall_replace_v1(current, next)
    }

    package enum BundleSource: UInt8 { case none, manifest, custom }
    package static func bundle(_ platform: FaberPlatform, custom: Bool) -> BundleSource {
        BundleSource(rawValue: faber_wall_bundle_v1(ProjectTargetPolicy.platformID(platform), custom)) ?? .none
    }

    package enum Navigation: UInt8 { case keep, report, clear }
    package static func navigation(_ error: String?, current: String?, previous: String?, loading: Bool) -> Navigation {
        let result = bytes(error ?? "") { message in
            bytes(current ?? "") {
                faber_wall_navigation_v1(message, $0, loading, current != nil && previous == current)
            }
        }
        return Navigation(rawValue: result) ?? .keep
    }

    package enum Frame: UInt8 { case clearError, error, show }
    package static func restore(error: String?, path: String) -> Frame {
        Frame(rawValue: faber_wall_restore_v1(error?.isEmpty == false, !path.isEmpty)) ?? .clearError
    }

    package static func visible(platform: Bool, route: Bool) -> Bool {
        faber_wall_visible_v1(platform, route)
    }

    package static func pinNote(_ note: String?, draft: String, title: String) -> String {
        let value = note ?? draft
        var out = [UInt8](repeating: 0, count: max(value.utf8.count, 32 + title.utf8.count))
        let capacity = out.count
        let size = bytes(value) { candidate in
            bytes(title) { faber_wall_note_v1(note != nil, candidate, $0, &out, capacity) }
        }
        return String(decoding: out.prefix(size), as: UTF8.self)
    }

    package enum Edit: UInt8 { case update = 1, remove, clear }
    package enum PinChange: UInt8 { case keep, update, remove }
    package static func pin(_ edit: Edit, matches: Bool, handled: Bool) -> PinChange {
        PinChange(rawValue: faber_wall_pin_v1(edit.rawValue, matches, handled)) ?? .keep
    }
}

extension LiveWallPolicy {
    package enum Recovery { case retire, disconnect, retry(delay: Int, count: UInt64) }
    package static func recovery(active: Bool, error: Error, retries: UInt64) -> Recovery {
        let plan = faber_wall_recovery_v1(active, error is POSIXError, retries)
        switch plan.action {
        case 0: return .retire
        case 2: return .retry(delay: Int(plan.delay), count: plan.count)
        default: return .disconnect
        }
    }

    package static func advance(_ generation: UInt64, incoming: UInt64) -> UInt64 {
        faber_wall_advance_v1(generation, incoming)
    }
}

extension LiveWallPolicy {
    package struct SessionPlan: OptionSet {
        package let rawValue: UInt8
        package init(rawValue: UInt8) { self.rawValue = rawValue }
        package static let available = Self(rawValue: 1)
        package static let web = Self(rawValue: 2)
        package static let captureURL = Self(rawValue: 4)
        package static let attach = Self(rawValue: 8)
    }

    package static func session(_ platform: FaberPlatform, missing: Bool = false) -> SessionPlan {
        SessionPlan(rawValue: faber_wall_plan_v1(ProjectTargetPolicy.platformID(platform), missing))
    }

    package enum Operation: UInt8 { case start = 1, navigate, input, stop, capture, flow }
    package static func exportJSON(request: Bool?, preferred: Bool) -> Bool {
        faber_wall_export_v1(request != nil, request == true, preferred)
    }

    package static func edits(_ operation: Edit, matches: [Bool]?) -> [PinChange]? {
        guard faber_wall_edit_present_v1(matches != nil, operation.rawValue) else { return nil }
        var flags: [UInt8] = (matches ?? []).map { $0 ? 1 : 0 }
        let count = flags.count
        guard count > 0 else { return [] }
        guard faber_wall_edits_v1(operation.rawValue, &flags, count) else { return nil }
        return flags.map { PinChange(rawValue: $0) ?? .keep }
    }
}

extension LiveWallPolicy {
    package static func selection(_ explicit: String?, fallback: String?) -> String? {
        switch faber_wall_selection_v1(explicit != nil, explicit?.isEmpty == false, fallback?.isEmpty == false) {
        case 1: return explicit
        case 2: return fallback
        default: return nil
        }
    }

    package static func draft(route: String?, note: String?, draft: String, title: String)
        -> (route: String, note: String, consume: Bool) {
        let flags = faber_wall_draft_v1(note != nil, route != nil)
        return (flags & 2 != 0 ? "unknown" : (route ?? ""), pinNote(note, draft: draft, title: title), flags & 1 != 0)
    }

    package struct Flow: OptionSet {
        package let rawValue: UInt8
        package init(rawValue: UInt8) { self.rawValue = rawValue }
        package static let passed = Self(rawValue: 1)
        package static let frame = Self(rawValue: 2)
        package static let fallback = Self(rawValue: 4)
    }
    package static func flow(ok: Bool, shot: Bool, error: Bool) -> Flow {
        Flow(rawValue: faber_wall_flow_v1(ok, shot, error))
    }
}

extension LiveWallPolicy {
    package enum Snapshot: UInt8 { case deferRead, load, apply }
    package static func snapshot(changed: Bool, loaded: Bool? = nil) -> Snapshot {
        Snapshot(rawValue: faber_wall_snapshot_v1(changed, loaded != nil, loaded == true)) ?? .deferRead
    }

    package static func sync(force: Bool, present: Bool, changed: Bool) -> Bool {
        faber_wall_sync_v1(force, present, changed)
    }

    package enum Banner: UInt8 { case clear, structured, legacy, feedback }
    package static func banner(structured: Bool, legacy: String?, action: String?) -> Banner {
        Banner(rawValue: faber_wall_banner_v1(structured, legacy?.isEmpty == false, action?.isEmpty == false)) ?? .clear
    }

    package enum Metadata: UInt8 { case skip, baseURL, bundle }
    package static func metadata(platform: FaberPlatform, web: Bool, mac: Bool) -> Metadata {
        Metadata(rawValue: faber_wall_metadata_v1(ProjectTargetPolicy.platformID(platform), web, mac)) ?? .skip
    }

    package static func runnerError(_ message: String) -> Bool {
        bytes(message) { faber_wall_string_v1(3, $0) }
    }
}

extension LiveWallPolicy {
    package enum Launch: UInt8 { case explicit, fallback, ready }
    package static func launch(explicit: Bool = false, synced: Bool = false, restored: Bool = false) -> Launch {
        Launch(rawValue: faber_wall_launch_v1(explicit, synced, restored)) ?? .explicit
    }

    package static func base(_ platform: FaberPlatform, custom: String?, session: String?, fallback: String?) -> String? {
        switch faber_wall_base_v1(ProjectTargetPolicy.platformID(platform), custom != nil, session != nil) {
        case 1: return custom
        case 2: return session
        case 3: return fallback
        default: return nil
        }
    }

    package static func clamp(_ index: Int, count: Int) -> Int {
        Int(faber_wall_clamp_v1(UInt64(clamping: index), UInt64(clamping: count)))
    }
}

extension LiveWallPolicy {
    package static func clearError(cleared: Bool, remaining: Bool, failed: Bool) -> Bool {
        faber_wall_clear_error_v1(cleared, remaining, failed)
    }

    package static func directTap(direct: Bool, x: Bool, y: Bool) -> Bool {
        faber_wall_tap_v1(direct, x, y)
    }
}

extension LiveWallPolicy {
    package enum Capability: UInt8 { case stub, ready, noDevice, offline, missing, unavailable }
    package static func capability(platform: FaberPlatform, implemented: Bool, available: Bool,
                                    empty: Bool, host: String) -> (Capability, String?) {
        let remote = bytes(host) { faber_wall_string_v1(1, $0) }
        let status = faber_wall_capability_v1(ProjectTargetPolicy.platformID(platform), implemented,
                                              available, empty, remote)
        return (Capability(rawValue: status) ?? .stub, remote ? host : nil)
    }

    package enum PinReceipt: UInt8 { case reject, applied, consume }
    package static func pinReceipt(saved: Bool, matched: Bool, draft: Bool) -> PinReceipt {
        PinReceipt(rawValue: faber_wall_pin_receipt_v1(saved, matched, draft)) ?? .reject
    }

    package enum RefreshReply: UInt8 { case superseded, discard, apply, report }
    package static func refreshReply(ticket: Bool, project: Bool, host: Bool, failed: Bool) -> RefreshReply {
        RefreshReply(rawValue: faber_wall_refresh_reply_v1(ticket, project, host, failed)) ?? .discard
    }

    package static func captureReply(project: Bool, scene: Bool, runner: Bool, session: Bool) -> Bool {
        faber_wall_capture_reply_v1(project, scene, runner, session)
    }

    package static func proceed(current: Bool, pending: Bool = true) -> Bool {
        faber_wall_continue_v1(current, Task.isCancelled, pending)
    }

    package static func publish(deliberate: Bool, repoPath: String?, current: URL?) -> Bool {
        let repo = setting(repoPath).map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        return faber_wall_publish_v1(deliberate, repo != nil, current != nil, repo == current?.standardizedFileURL.path)
    }

    package static func move(index: Int, count: Int, after: Bool, forward: Bool) -> (index: Int, after: Bool)? {
        let next = cursor(index: index, count: count, after: after, forward: forward)
        let face = faber_wall_cursor_face_v1(next != nil, after)
        guard let next, face != 0 else { return nil }
        return (next, face == 2)
    }

    package static func incoming(current: Bool, same: Bool, newer: Bool) -> Bool {
        faber_wall_incoming_v1(current, same, newer)
    }

    package enum Read: UInt8 { case missing, existing, reject }
    package static func read(absent: Bool, decoded: Bool, supported: Bool) -> Read {
        Read(rawValue: faber_wall_read_v1(absent, decoded, supported)) ?? .reject
    }

    package static func activeErrors(platforms: Int, banner: Bool, legacy: String?) -> Int {
        Int(clamping: faber_wall_errors_v1(UInt64(clamping: platforms), banner, legacy?.isEmpty == false))
    }
}

extension LiveWallPolicy {
    package enum Reservation: UInt8 { case none, webGuest, platform }
    package static func reservation(_ platform: FaberPlatform, preview: Bool, local: Bool, vm: Bool) -> Reservation {
        Reservation(rawValue: faber_wall_reservation_v1(ProjectTargetPolicy.platformID(platform),
                                                          preview, local, vm)) ?? .none
    }

    package static func runnersReady(_ entries: [(enabled: Bool, available: Bool)]) -> Bool {
        entries.reduce(true) { faber_wall_runner_status_v1($0, $1.enabled, $1.available) }
    }

    package static func matches<T: Equatable>(_ filter: T?, _ actual: T?) -> Bool {
        faber_wall_matches_v1(filter != nil, filter == actual)
    }

    package enum ClearFrame: UInt8 { case keep, restore, remove }
    package static func clearFrame(failed: Bool, path: String, bytes: Int, explicit: Bool) -> ClearFrame {
        ClearFrame(rawValue: faber_wall_clear_frame_v1(failed, !path.isEmpty, UInt64(clamping: bytes), explicit)) ?? .keep
    }

    package static func dismiss(platform: String?, structured: Bool, same: Bool, empty: Bool, legacy: String?) -> Bool {
        let prefix = platform.map { legacy?.lowercased().hasPrefix("[\($0)]") == true } ?? false
        return faber_wall_dismiss_v1(platform != nil, structured, same, empty, prefix)
    }

    package enum Record: UInt8 { case ignore, banner, frame }
    package static func record(_ message: String, platform: Bool, frame: Bool) -> Record {
        Record(rawValue: faber_wall_record_v1(!message.isEmpty, platform, frame)) ?? .ignore
    }

    package static func history(_ count: Int) -> Int {
        Int(faber_wall_history_v1(UInt64(clamping: count)))
    }
}

extension LiveWallPolicy {
    package static func begin(_ operation: Operation, busy: Bool, missing: Bool) -> Bool {
        faber_wall_begin_action_v1(operation.rawValue, busy, missing)
    }

    package static func receipt(ok: Bool, same: Bool, bytes: Int? = nil, path: String? = nil) -> Bool {
        faber_wall_receipt_v1(ok, same, bytes != nil, UInt64(clamping: bytes ?? 0), path?.isEmpty == false)
    }

    package struct Effects: OptionSet {
        package let rawValue: UInt8
        package init(rawValue: UInt8) { self.rawValue = rawValue }
        package static let bind = Self(rawValue: 1)
        package static let persist = Self(rawValue: 2)
        package static let capture = Self(rawValue: 4)
        package static let route = Self(rawValue: 8)
        package static let settle = Self(rawValue: 16)
        package static let detach = Self(rawValue: 32)
        package static let frame = Self(rawValue: 64)
        package static let flow = Self(rawValue: 128)
    }

    package enum Completion: Equatable { case stale, report, apply(Effects) }
    package static func completion(_ operation: Operation, current: Bool, valid: Bool) -> Completion {
        switch faber_wall_operation_v1(operation.rawValue, current, valid) {
        case 0: return .stale
        case 255: return .report
        case let flags: return .apply(Effects(rawValue: flags))
        }
    }
}

extension LiveWallPolicy {
    package enum SessionRead: UInt8 { case apply = 1, report, retain, recover }
    package static func sessionRead(error: String?, previous: String?) -> SessionRead {
        SessionRead(rawValue: faber_wall_session_read_v1(error != nil, error == previous, previous != nil)) ?? .retain
    }
}
