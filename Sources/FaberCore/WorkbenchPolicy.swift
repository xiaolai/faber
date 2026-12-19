import FaberProtocol
import FaberRust

/// Workbench policy decisions use stable IDs. App state and window creation stay with the caller.
package enum WorkbenchPolicy {
    package enum Admission: UInt8 { case reject, append, overflow }
    package enum Scope: UInt8 { case hidden, focused, broadcast }

    package static let inlineColumns = Int(faber_compare_columns_v1())
    package static let fullPostureCount = Int(faber_posture_count_v1())

    package static func admission(count: Int, duplicate: Bool, sameClass: Bool, crossClass: Bool) -> Admission {
        guard count >= 0 else { return .reject }
        let raw = faber_compare_admit_v1(UInt64(count), duplicate ? 1 : 0, sameClass ? 1 : 0, crossClass ? 1 : 0)
        return Admission(rawValue: raw) ?? .reject
    }

    package static func scope(platform: FaberPlatform, declared: Int) -> Scope {
        guard declared >= 0 else { return .hidden }
        let id: UInt8 = platform == .android ? 1 : platform == .harmony ? 2 : 0
        return Scope(rawValue: faber_posture_scope_v1(id, UInt64(declared))) ?? .hidden
    }

    // The order is part of the C ABI, independent of CaseIterable declaration order.
    private static let postures: [FaberPosture?] = [nil, .desktop, .phone, .tablet, .folded, .unfolded, .halfOpen]

    package static func broadcast(scope: Scope, selected: FaberPosture, current: FaberPosture?) -> FaberPosture? {
        guard let selectedID = postures.firstIndex(of: selected), let currentID = postures.firstIndex(of: current)
        else { return nil }
        let id = Int(faber_posture_broadcast_v1(scope.rawValue, UInt8(selectedID), UInt8(currentID)))
        return postures.indices.contains(id) ? postures[id] : nil
    }
}
