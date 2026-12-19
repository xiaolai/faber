import FaberRust

/// Adapter for the shared icon policy. The caller owns all strings and UI state.
package enum IconFixturePolicy {
    package static func authorization(fixture: Bool, picker: Bool, count: Int, busy: Bool) -> UInt8 {
        faber_icon_authorize_v1(fixture, picker, UInt64(count), busy)
    }

    package static func current(_ previous: UInt64, _ now: UInt64) -> Bool {
        faber_icon_fresh_v1(previous, now)
    }

    package static func safety(picker: Bool, write: Bool, isolated: Bool) -> UInt8 {
        faber_icon_safety_v1(picker, write, isolated)
    }

    package static func spacing(_ value: Int) -> Bool {
        faber_icon_spacing_v1(UInt64(clamping: value))
    }

    package static func timing(runs: Int, pairs: Int, percent: Int, disabled: Bool, metrics: Bool) -> UInt8 {
        faber_icon_timing_v1(UInt64(clamping: runs), UInt64(clamping: pairs),
                             UInt64(clamping: percent), disabled, metrics)
    }

    package static func launch(scene: String, appearance: String, targets: String?)
        -> (status: UInt8, active: Bool, appearance: IconAppearance, targets: Set<PlatformTarget>) {
        guard !scene.utf8.contains(0), !appearance.utf8.contains(0), targets?.utf8.contains(0) != true else {
            return (1, false, .defaultLight, [])
        }
        let plan = faber_icon_launch_v1(scene, appearance, targets)
        let order: [PlatformTarget] = [.apple, .android, .windows, .linux, .harmony, .web]
        let selected = Set(order.enumerated().compactMap { (i, target) in
            plan.selection & (1 << i) != 0 ? target : nil
        })
        let styles: [IconAppearance] = [.defaultLight, .dark, .clear, .tinted]
        guard styles.indices.contains(Int(plan.appearance)) else { return (2, false, .defaultLight, []) }
        return (plan.status, plan.active, styles[Int(plan.appearance)], selected)
    }
}
