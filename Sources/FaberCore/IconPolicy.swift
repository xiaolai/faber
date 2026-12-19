import Foundation
#if FABER_RUST_CORE
import FaberRust
#endif

enum IconPolicy {
    #if FABER_RUST_CORE
    static let maximumCanvas = Int(faber_icon_canvas_max_v1())
    #else
    static let maximumCanvas = 4096
    #endif

    static func transformIssues(_ layer: ForegroundLayer) -> UInt8 {
        #if FABER_RUST_CORE
        faber_icon_transform_issues_v1(FaberIconTransform(scale: layer.scale, x: layer.offsetX,
            y: layer.offsetY, rotation: layer.rotationDegrees, opacity: layer.opacity))
        #else
        var flags: UInt8 = 0
        if !ForegroundLayer.validScaleRange.contains(layer.scale) { flags |= 1 }
        if !(0.0...1.0).contains(layer.opacity) { flags |= 2 }
        if !layer.offsetX.isFinite || !layer.offsetY.isFinite || !layer.rotationDegrees.isFinite { flags |= 4 }
        return flags
        #endif
    }

    static func issues(schema: Int, name: String, targets: Int, canvas: Int? = nil) -> [String] {
        let hasName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        #if FABER_RUST_CORE
        let bits = faber_icon_issues_v1(UInt64(clamping: schema), hasName ? 1 : 0,
                                        UInt64(clamping: targets), UInt64(clamping: canvas ?? 1))
        #else
        var bits: UInt8 = 0
        if schema < 1 { bits |= 1 }
        if !hasName { bits |= 2 }
        if targets == 0 { bits |= 4 }
        if let canvas, !(1...maximumCanvas).contains(canvas) { bits |= 8 }
        #endif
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
        #if FABER_RUST_CORE
        let overrideID: UInt8 = switch style {
        case .osDefault: 0
        case .freeformTransparent: 1
        case .platedBackground: 2
        }
        return faber_icon_plate_v1(platformID(target), overrideID) == 1
        #else
        switch style {
        case .osDefault: return target == .apple || target == .android || target == .harmony
        case .freeformTransparent: return false
        case .platedBackground: return true
        }
        #endif
    }
}

extension IconProject {
    /// A layer deletion updates selection and preview visibility together.
    @discardableResult
    public mutating func deleteLayer(_ id: UUID, selection: inout UUID?, hidden: inout Set<UUID>) -> Bool {
        guard let removed = foregroundLayers.firstIndex(where: { $0.id == id }) else { return false }
        let n = foregroundLayers.count
        let selected = selection.flatMap { id in foregroundLayers.firstIndex(where: { $0.id == id }) } ?? n
        #if FABER_RUST_CORE
        let next = Int(faber_icon_deletion_v1(UInt64(n), UInt64(selected), UInt64(removed)))
        #else
        let next = selected == removed ? 0 : selected - (selected > removed ? 1 : 0)
        #endif
        guard next < n else { return false }
        foregroundLayers.remove(at: removed)
        hidden.remove(id)
        selection = next < foregroundLayers.count ? foregroundLayers[next].id : nil
        return true
    }

    /// The destination is a gap in the original list. Reorder foreground layers atomically.
    /// A stale selection, invalid destination or unchanged order leaves the project untouched.
    @discardableResult
    public mutating func moveLayers(from source: IndexSet, to destination: Int) -> Bool {
        let n = foregroundLayers.count
        guard (0...n).contains(destination), let first = source.first, first >= 0,
              let last = source.last, last < n else { return false }
        let before = source.count(in: 0..<destination)
        #if FABER_RUST_CORE
        var order = Array(repeating: -1, count: n)
        var movingRank = 0
        for index in 0..<n {
            let moving = source.contains(index)
            let rank = moving ? movingRank : index - movingRank
            let position = faber_icon_rank_v1(UInt64(n), UInt64(source.count), UInt64(destination),
                                              UInt64(before), moving ? 1 : 0, UInt64(rank))
            guard position < UInt64(n), order[Int(position)] == -1 else { return false }
            order[Int(position)] = index
            if moving { movingRank += 1 }
        }
        #else
        var order = foregroundLayers.indices.filter { !source.contains($0) }
        order.insert(contentsOf: source, at: destination - before)
        #endif
        guard !order.elementsEqual(foregroundLayers.indices) else { return false }
        foregroundLayers = order.map { foregroundLayers[$0] }
        return true
    }
}


extension ForegroundLayer {
    public static var studioScale: Double {
        #if FABER_RUST_CORE
        faber_icon_reset_v1().scale
        #else
        0.74
        #endif
    }

    public mutating func resetTransform() {
        #if FABER_RUST_CORE
        let v = faber_icon_reset_v1()
        (scale, offsetX, offsetY, rotationDegrees, opacity) = (v.scale, v.x, v.y, v.rotation, v.opacity)
        #else
        (scale, offsetX, offsetY, rotationDegrees, opacity) = (Self.studioScale, 0, 0, 0, 1)
        #endif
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
        foregroundLayers[index] = candidate
        return true
    }
}
