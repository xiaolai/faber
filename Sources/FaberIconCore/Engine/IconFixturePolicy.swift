import CryptoKit
import Foundation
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
        fileprivate var bytes: [UInt8] = []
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
    private final class Sink {
        var values: [(UInt8, String)] = []
        var hash = SHA256()
        let hashing: Bool
        init(hashing: Bool) { self.hashing = hashing }
    }

    private static func fields(_ operation: UInt8, _ packet: Manifest) -> Sink {
        let sink = Sink(hashing: operation == 4)
        let ok = packet.bytes.withUnsafeBufferPointer {
            faber_icon_fields_v1(operation, $0.baseAddress, $0.count, Unmanaged.passUnretained(sink).toOpaque()) {
                context, tag, base, length in
                let out = Unmanaged<Sink>.fromOpaque(context!).takeUnretainedValue()
                let bytes = UnsafeBufferPointer(start: base, count: length)
                if out.hashing {
                    out.hash.update(bufferPointer: UnsafeRawBufferPointer(bytes))
                } else {
                    out.values.append((tag, String(decoding: bytes, as: UTF8.self)))
                }
            }
        }
        precondition(ok, "Malformed Studio ABI packet")
        return sink
    }

    package static func options(_ arguments: [String], environment: [String: String])
        -> (scene: String?, name: String, appearance: String?, selection: String?) {
        var packet = Manifest()
        for key in ["FABER_DESIGN_SCENE", "FABER_DESIGN_FIXTURE",
                    "FABER_DESIGN_FIXTURE_APP_NAME", "FABER_DESIGN_FIXTURE_APPEARANCE"] {
            let value = environment[key]
            packet.append(value != nil)
            if let value { packet.append(value) }
        }
        for arg in arguments { packet.append(arg) }
        let map = Dictionary(uniqueKeysWithValues: fields(1, packet).values)
        return (map[0], map[1]!, map[2], map[3])
    }

    static func assets(_ names: [String]) -> [String] {
        var packet = Manifest()
        for name in names { packet.append(name) }
        return fields(2, packet).values.map { $0.1 }
    }

    static func assetPlan(_ name: String, available: Bool = true) -> UInt8 {
        let bytes = Array(name.utf8)
        return faber_icon_asset_v1(bytes, bytes.count, AppleIconBundleCodec.isSafeAssetName(name), available)
    }

    package static func fingerprint(_ targets: Set<PlatformTarget>) -> String {
        var packet = Manifest()
        for target in targets { packet.append(target.rawValue) }
        return fields(3, packet).values[0].1
    }

    package static func starterDigest(_ asset: Data, name: String, appearance: IconAppearance, script: String) -> String {
        var packet = Manifest()
        packet.append(name)
        packet.append(appearance.rawValue)
        packet.append(script)
        packet.bytes.append(contentsOf: asset)
        return fields(4, packet).hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    package enum Startup: UInt8 { case keep, standalone, sync, reload }
    package static func startup(project: Bool, restored: Bool) -> Startup {
        Startup(rawValue: faber_icon_startup_v1(project, restored)) ?? .keep
    }

    package static var templateScale: Double {
        faber_icon_preview_value_v1(faber_icon_preview_job_v1(8), false, true)
    }

    package static func autosave(enabled: Bool, rendered: Bool, fixture: Bool) -> Bool {
        faber_icon_autosave_v1(enabled, rendered, fixture)
    }

    package static func starter(template: Data?, templateName: String, emblem: @autoclosure () -> Data?,
                                emblemName: String) -> (assets: [String: Data], layers: [ForegroundLayer]) {
        let fallback = faber_icon_starter_v1(template != nil, false) == 0 ? emblem() : nil
        switch faber_icon_starter_v1(template != nil, fallback != nil) {
        case 1:
            return ([templateName: template!], [ForegroundLayer(name: "Faber Icon", assetPath: templateName,
                                                               scale: templateScale)])
        case 2:
            return ([emblemName: fallback!], [ForegroundLayer(name: "Faber Emblem", assetPath: emblemName,
                                                              scale: ForegroundLayer.studioScale)])
        default: return ([:], [])
        }
    }

    package static func renderCurrent(cancelled: Bool, generation: Bool, appearance: Bool) -> Bool {
        faber_icon_render_current_v1(cancelled, generation, appearance)
    }

    package static func orderedTargets(_ targets: Set<PlatformTarget>) -> [PlatformTarget] {
        let tags = Dictionary(uniqueKeysWithValues: targets.map { (IconPolicy.platformID($0), $0) })
        let mask = tags.keys.reduce(UInt8(0)) { $0 | (1 << ($1 - 1)) }
        var plan = faber_icon_studio_order_v1(mask)
        var result: [PlatformTarget] = []
        while plan != 0 {
            if let item = tags[UInt8(plan & 15)] { result.append(item) }
            plan >>= 4
        }
        return result
    }

    package static func renderPlan(ok: Bool, save: Bool, fixture: Bool, enabled: Bool, overridden: Bool)
        -> (save: Bool, refine: Bool) {
        let flags = faber_icon_render_plan_v1(ok, save, fixture, enabled, overridden)
        return (flags & 1 != 0, flags & 2 != 0)
    }

    /// Rust calls the port synchronously on the initiating thread. No closures escape into Rust.
    private final class SnapshotPort {
        let execute: (UInt8) throws -> Void
        var error: Error?
        init(_ execute: @escaping (UInt8) throws -> Void) { self.execute = execute }
        func invoke(_ tag: UInt8) -> Bool {
            do { try execute(tag); return true }
            catch { self.error = error; return false }
        }
    }

    package static func prepare(cancel: Bool, savePins: @escaping () throws -> Void,
                                saveDocument: @escaping () throws -> Void,
                                clearPins: @escaping () -> Void, clearDocument: @escaping () -> Void) throws {
        let port = SnapshotPort { command in
            switch command {
            case 1: try savePins()
            case 2: try saveDocument()
            case 3: clearPins()
            case 4: clearDocument()
            default: throw CocoaError(.coderInvalidValue)
            }
        }
        let ok = withExtendedLifetime(port) {
            faber_icon_prepare_v1(cancel, Unmanaged.passUnretained(port).toOpaque()) { context, tag in
                guard let context else { return false }
                return Unmanaged<SnapshotPort>.fromOpaque(context).takeUnretainedValue().invoke(tag)
            }
        }
        if !ok { throw port.error ?? CocoaError(.fileWriteUnknown) }
    }
}
