import FaberProtocol
import Foundation

/// A platform tree before `@e` identity is assigned. Missing hit insets fall back to bounds.
public struct RawAccessibilityNode: Sendable, Equatable {
    public var role: String
    public var name: String
    public var nativeId: String?
    public var x, y, width, height: Double
    public var hitX, hitY, hitWidth, hitHeight: Double?
    public var interactive: Bool
    public var enabled: Bool
    public var children: [RawAccessibilityNode]
    public var text: String?

    public init(
        role: String,
        name: String,
        nativeId: String? = nil,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        hitX: Double? = nil,
        hitY: Double? = nil,
        hitWidth: Double? = nil,
        hitHeight: Double? = nil,
        interactive: Bool,
        enabled: Bool,
        children: [RawAccessibilityNode] = [],
        text: String? = nil
    ) {
        self.role = role
        self.name = name
        self.nativeId = nativeId
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.hitX = hitX
        self.hitY = hitY
        self.hitWidth = hitWidth
        self.hitHeight = hitHeight
        self.interactive = interactive
        self.enabled = enabled
        self.children = children
        self.text = text
    }
}

public enum AXNormalizer {
    /// Preorder `@e1...@eN`. `depth == nil` keeps the whole tree. `depth == 1` keeps the roots only.
    public static func normalize(_ roots: [RawAccessibilityNode], depth: UInt? = nil) throws -> [InspectNode] {
        var nodes: [InspectNode] = []
        var next = 1
        func visit(_ node: RawAccessibilityNode, parent: String?, level: UInt) throws {
            if let depth, level > depth { return }
            let ref = "@e\(next)"
            next += 1
            let bounds = try AgentRect(x: node.x, y: node.y, width: node.width, height: node.height)
            let hit = try AgentRect(
                x: node.hitX ?? node.x,
                y: node.hitY ?? node.y,
                width: node.hitWidth ?? node.width,
                height: node.hitHeight ?? node.height
            )
            var inspect = InspectNode(
                ref: ref,
                role: node.role,
                name: node.name,
                nativeId: node.nativeId,
                bounds: bounds,
                hit: hit,
                interactive: node.interactive,
                enabled: node.enabled
            )
            inspect.parentRef = parent
            inspect.text = node.text
            nodes.append(inspect)
            for child in node.children {
                try visit(child, parent: ref, level: level + 1)
            }
        }
        for root in roots {
            try visit(root, parent: nil, level: 1)
        }
        return nodes
    }
}
