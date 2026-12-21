import Foundation

/// Compact structural delta between two `InspectObservation` snapshots.
/// Shrinks LLM context payloads by emitting only added, removed, and changed nodes.
public struct InspectNodeChange: Codable, Equatable, Sendable {
    public let key: String
    public let ref: String?
    public let role: String
    public let name: String
    public let bounds: AgentRect
    public let previousBounds: AgentRect?
    public let changedFields: [String]

    public init(
        key: String,
        ref: String?,
        role: String,
        name: String,
        bounds: AgentRect,
        previousBounds: AgentRect? = nil,
        changedFields: [String]
    ) {
        self.key = key
        self.ref = ref
        self.role = role
        self.name = name
        self.bounds = bounds
        self.previousBounds = previousBounds
        self.changedFields = changedFields
    }
}

public struct SnapshotDelta: Codable, Equatable, Sendable {
    public let baseSnapshot: String
    public let snapshot: String
    public let epoch: UInt64
    public let routeChanged: Bool
    public let routeObserved: String?
    public let unchangedCount: Int
    public let added: [InspectNode]
    public let removed: [String]
    public let modified: [InspectNodeChange]

    public init(
        baseSnapshot: String,
        snapshot: String,
        epoch: UInt64,
        routeChanged: Bool,
        routeObserved: String?,
        unchangedCount: Int,
        added: [InspectNode],
        removed: [String],
        modified: [InspectNodeChange]
    ) {
        self.baseSnapshot = baseSnapshot
        self.snapshot = snapshot
        self.epoch = epoch
        self.routeChanged = routeChanged
        self.routeObserved = routeObserved
        self.unchangedCount = unchangedCount
        self.added = added
        self.removed = removed
        self.modified = modified
    }

    public var changedCount: Int {
        added.count + removed.count + modified.count
    }

    private static func identityKey(for node: InspectNode) -> String {
        if let ref = node.ref, !ref.isEmpty { return ref }
        if let nativeId = node.nativeId, !nativeId.isEmpty { return "id:\(nativeId)" }
        return "\(node.role)|\(node.name)"
    }

    /// Computes a deterministic delta from `base` nodes/route to `current` nodes/route.
    public static func compute(
        baseSnapshot: String,
        baseRoute: String?,
        baseNodes: [InspectNode],
        snapshot: String,
        epoch: UInt64,
        routeObserved: String?,
        currentNodes: [InspectNode]
    ) -> SnapshotDelta {
        var baseMap: [String: InspectNode] = [:]
        baseMap.reserveCapacity(baseNodes.count)
        for node in baseNodes {
            baseMap[identityKey(for: node)] = node
        }

        var currentMap: [String: InspectNode] = [:]
        currentMap.reserveCapacity(currentNodes.count)
        for node in currentNodes {
            currentMap[identityKey(for: node)] = node
        }

        var added: [InspectNode] = []
        var modified: [InspectNodeChange] = []
        var unchanged = 0

        for node in currentNodes {
            let key = identityKey(for: node)
            guard let prev = baseMap[key] else {
                added.append(node)
                continue
            }
            var changed: [String] = []
            if prev.role != node.role { changed.append("role") }
            if prev.name != node.name { changed.append("name") }
            if prev.text != node.text { changed.append("text") }
            if prev.enabled != node.enabled { changed.append("enabled") }
            if prev.visible != node.visible { changed.append("visible") }
            if prev.interactive != node.interactive { changed.append("interactive") }
            if prev.toggleState != node.toggleState { changed.append("toggleState") }
            if prev.bounds != node.bounds { changed.append("bounds") }
            if changed.isEmpty {
                unchanged += 1
            } else {
                modified.append(InspectNodeChange(
                    key: key,
                    ref: node.ref,
                    role: node.role,
                    name: node.name,
                    bounds: node.bounds,
                    previousBounds: prev.bounds == node.bounds ? nil : prev.bounds,
                    changedFields: changed
                ))
            }
        }

        let removed = baseNodes.compactMap { node -> String? in
            let key = identityKey(for: node)
            return currentMap[key] == nil ? key : nil
        }

        return SnapshotDelta(
            baseSnapshot: baseSnapshot,
            snapshot: snapshot,
            epoch: epoch,
            routeChanged: baseRoute != routeObserved,
            routeObserved: routeObserved,
            unchangedCount: unchanged,
            added: added,
            removed: removed,
            modified: modified
        )
    }
}
