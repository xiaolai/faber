import FaberRust

/// Adapter for the shared icon policy. The caller owns all strings and UI state.
package enum IconFixturePolicy {
    package static func authorization(fixture: Bool, picker: Bool, count: Int, busy: Bool) -> UInt8 {
        faber_icon_authorize_v1(fixture, picker, UInt64(count), busy)
    }

    package static func current(_ previous: UInt64, _ now: UInt64) -> Bool {
        faber_icon_fresh_v1(previous, now)
    }

    package struct Manifest {
        private var bytes: [UInt8] = []
        package init() {}
        package mutating func append(_ value: Int) {
            withUnsafeBytes(of: UInt64(clamping: value).littleEndian) { bytes.append(contentsOf: $0) }
        }
        package mutating func append(_ value: Bool) { append(value ? 1 : 0) }
        package mutating func append(_ value: String) {
            append(value.utf8.count)
            bytes.append(contentsOf: value.utf8)
        }
        package func validate() -> (code: Int, state: Int, target: Int) {
            let result = bytes.withUnsafeBufferPointer { faber_icon_manifest_v1($0.baseAddress, $0.count) }
            return (Int(clamping: result.code), Int(clamping: result.state), Int(clamping: result.target))
        }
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
