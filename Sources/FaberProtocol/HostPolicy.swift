import FaberRust

package enum HostPolicy {
    package enum Destination: UInt8 { case wait, disabled, install, page, unsigned, missing }
    package enum Check: UInt8 { case wait, fixture, reportFailure, start }

    package static func destination(enabled: Bool, busy: Bool, available: Bool, download: Bool,
                                    signed: Bool, page: Bool) -> Destination {
        Destination(rawValue: faber_update_destination_v1(enabled, busy, available, download, signed, page)) ?? .wait
    }

    package static func checks(enabled: Bool, fixture: Bool, started: Bool,
                               failure: Bool, disabled: Bool) -> Check {
        Check(rawValue: faber_update_checks_v1(enabled, fixture, started, failure, disabled)) ?? .wait
    }

    package enum Manual: UInt8 { case skip, check, checkAndSchedule }
    package enum Recovery: UInt8 { case none, cancel, cancelAndRestore }

    package static func manual(enabled: Bool, fixture: Bool, requested: Bool, disabled: Bool) -> Manual {
        Manual(rawValue: faber_update_manual_v1(enabled, fixture, requested, disabled)) ?? .skip
    }

    package static func recover(snapshot: Bool, failed: Bool, logged: Bool) -> Recovery {
        Recovery(rawValue: faber_update_recover_v1(snapshot, failed, logged)) ?? .none
    }

    package static func links(_ elements: [ParityElement], width: Int, height: Int,
                              x: Double = .nan, y: Double = .nan) -> (visible: [ParityElement], selected: ParityElement?) {
        let rects = elements.map { FaberLinkBounds(x: $0.x, y: $0.y, w: $0.width, h: $0.height, eligible: $0.href != nil) }
        var flags = [UInt8](repeating: 0, count: elements.count)
        let index = faber_link_selection_v1(rects, rects.count, Double(width), Double(height), x, y, &flags)
        return (zip(elements, flags).compactMap { $1 == 1 ? $0 : nil }, elements.indices.contains(index) ? elements[index] : nil)
    }

    package static func constructs(_ values: [String], platform: String, column: String, notes: String) -> [String] {
        let filtered = values.filter { value in
            let bytes = Array(value.utf8)
            return faber_native_construct_v1(bytes, bytes.count, platform == "apple", column == "ios" ? 1 : column == "macos" ? 2 : 0)
        }
        switch faber_construct_fallback_v1(platform == "apple", !filtered.isEmpty, !notes.isEmpty) {
        case 1: return values
        case 2: return [notes]
        default: return filtered
        }
    }

    package static func afterCrop(_ path: String, digest: String?) -> String? {
        guard let digest else { return nil }
        let input = Array((path + "\0" + digest).utf8)
        var output = [UInt8](repeating: 0, count: input.count)
        let length = faber_after_crop_v1(input, input.count, &output, input.count)
        return length > 0 ? String(decoding: output.prefix(length), as: UTF8.self) : nil
    }
}
