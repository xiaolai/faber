import FaberRust
import Foundation

package enum LiveWallPolicy {
    package static func failingHit(_ node: InspectNode, platform: FaberPlatform) -> Bool {
        let rect = node.hit ?? node.bounds
        return faber_wall_hit_v1(ProjectTargetPolicy.platformID(platform), node.interactive,
                                 node.enabled, rect.width, rect.height)
    }

    package static func failingText(_ node: InspectNode) -> Bool {
        let role = node.role.lowercased()
        let cjk = (node.text ?? node.name).unicodeScalars.contains { faber_wall_cjk_v1($0.value) }
        return faber_wall_text_v1(node.truncated == true,
            role.contains("heading") || role.contains("navigation"), !node.name.isEmpty, cjk,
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
                              !host.isEmpty && host != "local")
    }

    package static func stale(_ message: String, missing: Bool, available: Bool, mac: Bool,
                              allow: Bool, host: String) -> Bool {
        let lower = message.lowercased()
        let active = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return faber_wall_error_v1(missing, available, mac, allow, !active.isEmpty && active != "local",
            lower.contains(active), lower.contains("/usr/bin/ssh"), lower.contains("nonexistent.invalid"),
            lower.contains("not authorized to send apple events to system events") || lower.contains("(-1743)"),
            lower.contains("/usr/sbin/screencapture"))
    }
}
