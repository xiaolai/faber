import FaberRust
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
    public var overflowX, overflowY: String?
    public var isInline, decorative: Bool?
    public var truncated, visible: Bool?
    public var fontSizePt, lineHeightPt: Double?
    public var fgColor, bgColor: String?
    public var isLargeText, isUIComponent: Bool?
    public var fontCJKVerified: Bool?
    public var toggleState: ToggleState?
    public var hasKeyboardFocus: Bool?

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
        overflowX: String? = nil,
        overflowY: String? = nil,
        isInline: Bool? = nil,
        decorative: Bool? = nil,
        truncated: Bool? = nil,
        visible: Bool? = nil,
        fontSizePt: Double? = nil,
        lineHeightPt: Double? = nil,
        fgColor: String? = nil,
        bgColor: String? = nil,
        isLargeText: Bool? = nil,
        isUIComponent: Bool? = nil,
        fontCJKVerified: Bool? = nil,
        toggleState: ToggleState? = nil,
        hasKeyboardFocus: Bool? = nil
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
        self.overflowX = overflowX
        self.overflowY = overflowY
        self.isInline = isInline
        self.decorative = decorative
        self.truncated = truncated
        self.visible = visible
        self.fontSizePt = fontSizePt
        self.lineHeightPt = lineHeightPt
        self.fgColor = fgColor
        self.bgColor = bgColor
        self.isLargeText = isLargeText
        self.isUIComponent = isUIComponent
        self.fontCJKVerified = fontCJKVerified
        self.toggleState = toggleState
        self.hasKeyboardFocus = hasKeyboardFocus
    }
}

public enum AXNormalizer {
    /// Preorder `@e1...@eN`. `depth == nil` keeps the whole tree. `depth == 1` keeps the roots only.
    public static func normalize(_ roots: [RawAccessibilityNode], depth: UInt? = nil) throws -> [InspectNode] {
        var nodes: [InspectNode] = []
        var next = 1
        func visit(_ node: RawAccessibilityNode, parent: String?, level: UInt) throws {
            let included = faber_observe_ax_keep_v1(level <= (depth ?? .max), false, node.interactive)
            guard faber_observe_ax_step_v1(level == 1, parent != nil, included) != 0 else { return }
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
            inspect.overflowX = node.overflowX
            inspect.overflowY = node.overflowY
            inspect.isInline = node.isInline
            inspect.decorative = node.decorative
            inspect.truncated = node.truncated
            inspect.visible = node.visible
            inspect.fontSizePt = node.fontSizePt
            inspect.lineHeightPt = node.lineHeightPt
            inspect.fgColor = node.fgColor
            inspect.bgColor = node.bgColor
            inspect.isLargeText = node.isLargeText
            inspect.isUIComponent = node.isUIComponent
            inspect.fontCJKVerified = node.fontCJKVerified
            switch faber_observe_ax_toggle_v1(node.toggleState != nil, Self.isToggleRole(node.role)) {
            case 1: inspect.toggleState = node.toggleState
            case 2: inspect.toggleState = .unknown
            default: inspect.toggleState = nil
            }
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

    /// Returns true when the accessibility role represents a toggle/checkbox/switch control
    /// whose missing state must explicitly normalize to `.unknown` (never `.off` or `.on`).
    public static func isToggleRole(_ rawRole: String) -> Bool {
        !rawRole.utf8.contains(0) && faber_observe_text_v1(rawRole, 0) == 1
    }
}

/// Full-tree identity survives interactive-only and depth filtering. Preorder
/// ordinals alone cannot distinguish a replacement dialog with the same buttons.
package struct AXIdentityIndex: Sendable {
    private struct Element: Equatable, Sendable {
        let role, name: String
        let nativeId, parentRef: String?
    }

    private let elements: [String: Element]
    private let references: [String: Int]

    package init(_ tree: [InspectNode]) {
        var index = [String: Element]()
        for node in tree {
            guard let ref = node.ref else { continue }
            index[ref] = Element(role: node.role, name: node.name, nativeId: node.nativeId, parentRef: node.parentRef)
        }
        elements = index
        references = Dictionary(uniqueKeysWithValues: index.keys.enumerated().map { ($0.element, $0.offset + 1) })
    }

    package func matchesPath(to node: InspectNode, in current: AXIdentityIndex) -> Bool {
        guard let ref = node.ref, let start = references[ref] else { return false }
        var links = [FaberAXLink](repeating: .init(), count: elements.count)
        for (ref, old) in elements {
            guard let index = references[ref] else { return false }
            // Zero denotes a root. An unresolved parent must fail traversal.
            let parent = old.parentRef.map { references[$0] ?? (elements.count + 1) } ?? 0
            links[index - 1] = FaberAXLink(parent: parent, matching: current.elements[ref] == old)
        }
        return faber_observe_path_v1(links, links.count, start)
    }
}

extension AXNormalizer {
    package static func filtered(_ tree: [InspectNode], for request: InspectRequest) -> [InspectNode] {
        guard request.depth != nil || request.interactive == true else { return tree }
        var levels = [String: UInt]()
        return tree.filter { node in
            let depth = (node.parentRef.flatMap { levels[$0] } ?? 0) + 1
            if let ref = node.ref { levels[ref] = depth }
            return faber_observe_ax_keep_v1(depth <= (request.depth ?? .max), request.interactive == true, node.interactive)
        }
    }
}
