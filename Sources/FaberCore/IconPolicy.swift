import Foundation
import FaberRust

enum IconPolicy {
    static let maximumCanvas = Int(faber_icon_canvas_max_v1())

    static func transformIssues(_ layer: ForegroundLayer) -> UInt8 {
        faber_icon_transform_issues_v1(FaberIconTransform(scale: layer.scale, x: layer.offsetX,
            y: layer.offsetY, rotation: layer.rotationDegrees, opacity: layer.opacity))
    }

    static func issues(schema: Int, name: String, targets: Int, canvas: Int? = nil) -> [String] {
        let hasName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let bits = faber_icon_issues_v1(UInt64(clamping: schema), hasName ? 1 : 0,
                                        UInt64(clamping: targets), UInt64(clamping: canvas ?? 1))
        var issues = [String]()
        if bits & 1 != 0 { issues.append("schemaVersion must be >= 1") }
        if bits & 2 != 0 { issues.append("name must not be empty") }
        if let canvas, bits & 8 != 0 { issues.append("canvasSize (\(canvas)) must be in 1...\(maximumCanvas)") }
        if bits & 4 != 0 { issues.append("at least one platform target is required") }
        return issues
    }

    static func platformID(_ target: PlatformTarget) -> UInt8 {
        switch target {
        case .apple: 1
        case .android: 2
        case .windows: 3
        case .linux: 4
        case .harmony: 5
        case .web: 6
        }
    }

    static func plate(for target: PlatformTarget, style: PlatformBackgroundStyle = .osDefault) -> Bool {
        let overrideID: UInt8 = switch style {
        case .osDefault: 0
        case .freeformTransparent: 1
        case .platedBackground: 2
        }
        return faber_icon_plate_v1(platformID(target), overrideID) == 1
    }
}

extension IconProject {
    enum LayerEdit: UInt8 { case insert = 1, replace, remove, toggle, move, visible }

    /// The host supplies stable payload indices. Rust emits the new order,
    /// selected position and visibility in one transaction.
    @discardableResult
    mutating func applyLayers(_ edit: LayerEdit, index: Int = 0, source: IndexSet = [],
                              payload: ForegroundLayer? = nil, selection: inout UUID?, hidden: inout Set<UUID>) -> Bool {
        let layers = foregroundLayers
        let count = layers.count
        guard index >= 0, (source.last ?? -1) < count, (source.first ?? 0) >= 0 else { return false }
        var slots = layers.enumerated().map { offset, layer in
            FaberLayerSlot(slot: offset, hidden: hidden.contains(layer.id) ? 1 : 0, moving: source.contains(offset) ? 1 : 0)
        }
        slots.append(FaberLayerSlot())
        let selected = selection.flatMap { id in layers.firstIndex { $0.id == id } } ?? count
        let result = faber_icon_edit_v1(&slots, count, selected, edit.rawValue, index)
        guard (0...slots.count).contains(result.count) else { return false }
        let output = slots.prefix(result.count)
        var next = [ForegroundLayer]()
        var visibility = Set<UUID>()
        for slot in output {
            guard let layer = slot.slot == count ? payload : layers[slot.slot] else { return false }
            next.append(layer)
            if slot.hidden == 1 { visibility.insert(layer.id) }
        }
        let focus = result.selected == result.count ? nil : next[result.selected].id
        guard next != layers || visibility != hidden || focus != selection else { return false }
        foregroundLayers = next
        selection = focus
        hidden = visibility
        return true
    }

    @discardableResult
    public mutating func deleteLayer(_ id: UUID, selection: inout UUID?, hidden: inout Set<UUID>) -> Bool {
        guard let index = foregroundLayers.firstIndex(where: { $0.id == id }) else { return false }
        return applyLayers(.remove, index: index, selection: &selection, hidden: &hidden)
    }

    @discardableResult
    public mutating func moveLayers(from source: IndexSet, to destination: Int) -> Bool {
        var selection: UUID?
        var hidden = Set<UUID>()
        return applyLayers(.move, index: destination, source: source, selection: &selection, hidden: &hidden)
    }
}

extension ForegroundLayer {
    public static var studioScale: Double {
        faber_icon_reset_v1().scale
    }

    public mutating func resetTransform() {
        let v = faber_icon_reset_v1()
        (scale, offsetX, offsetY, rotationDegrees, opacity) = (v.scale, v.x, v.y, v.rotation, v.opacity)
    }
}

extension IconProject {
    /// Transform an isolated copy so invalid values never reach autosave or render.
    @discardableResult
    public mutating func editLayer(_ id: UUID, _ edit: (inout ForegroundLayer) -> Void) -> Bool {
        guard let index = foregroundLayers.firstIndex(where: { $0.id == id }) else { return false }
        var candidate = foregroundLayers[index]
        edit(&candidate)
        guard candidate.id == id, IconPolicy.transformIssues(candidate) == 0,
              candidate != foregroundLayers[index] else { return false }
        var selection: UUID?
        var hidden = Set<UUID>()
        return applyLayers(.replace, index: index, payload: candidate, selection: &selection, hidden: &hidden)
    }
}
