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
    public var fullText, rowGroup: String?
    public var container: AgentRect?
    public var scrollWidth, clientWidth, scrollHeight, clientHeight: Double?
    public var truncated, visible: Bool?
    public var fontSizePt, lineHeightPt: Double?
    public var fgColor, bgColor: String?
    public var isLargeText, isUIComponent: Bool?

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
        text: String? = nil,
        fullText: String? = nil,
        rowGroup: String? = nil,
        container: AgentRect? = nil,
        scrollWidth: Double? = nil,
        clientWidth: Double? = nil,
        scrollHeight: Double? = nil,
        clientHeight: Double? = nil,
        truncated: Bool? = nil,
        visible: Bool? = nil,
        fontSizePt: Double? = nil,
        lineHeightPt: Double? = nil,
        fgColor: String? = nil,
        bgColor: String? = nil,
        isLargeText: Bool? = nil,
        isUIComponent: Bool? = nil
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
        self.fullText = fullText
        self.rowGroup = rowGroup
        self.container = container
        self.scrollWidth = scrollWidth
        self.clientWidth = clientWidth
        self.scrollHeight = scrollHeight
        self.clientHeight = clientHeight
        self.truncated = truncated
        self.visible = visible
        self.fontSizePt = fontSizePt
        self.lineHeightPt = lineHeightPt
        self.fgColor = fgColor
        self.bgColor = bgColor
        self.isLargeText = isLargeText
        self.isUIComponent = isUIComponent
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
            inspect.fullText = node.fullText
            inspect.rowGroup = node.rowGroup
            inspect.container = node.container
            inspect.scrollWidth = node.scrollWidth
            inspect.clientWidth = node.clientWidth
            inspect.scrollHeight = node.scrollHeight
            inspect.clientHeight = node.clientHeight
            inspect.truncated = node.truncated
            inspect.visible = node.visible
            inspect.fontSizePt = node.fontSizePt
            inspect.lineHeightPt = node.lineHeightPt
            inspect.fgColor = node.fgColor
            inspect.bgColor = node.bgColor
            inspect.isLargeText = node.isLargeText
            inspect.isUIComponent = node.isUIComponent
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
