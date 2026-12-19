import ApplicationServices
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
guard let pid = Int32(CommandLine.arguments.last ?? ""), pid > 0 else { fail("Invalid harness process") }
guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else { fail("Accessibility and screen capture permissions are required") }
func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
    return value
}
func bounds(_ node: AXUIElement) -> CGRect? {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let p = attribute(node, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
          let s = attribute(node, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
          AXValueGetValue(p as! AXValue, .cgPoint, &origin),
          AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else { return nil }
    return CGRect(origin: origin, size: size)
}
let app = AXUIElementCreateApplication(pid)
guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement],
      let window = windows.first, let frame = bounds(window) else { fail("No accessible harness window") }
let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String:Any]]
guard let matching = info?.first(where: {
    ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
}), let number = matching[kCGWindowNumber as String] as? Int else { fail("No visible harness window") }
var elements: [[String:Any]] = []
struct Item {
    let node: AXUIElement
    let scrollArea: CGRect?
}
func children(_ parent: AXUIElement, scrolling: CGRect?) -> [Item] {
    let nodes = attribute(parent, kAXChildrenAttribute) as? [AXUIElement] ?? []
    return nodes.map { Item(node: $0, scrollArea: scrolling) }
}
var pending = children(window, scrolling: nil)
var seen = Set<AXUIElement>()
while let item = pending.popLast(), seen.count < 500 {
    let node = item.node
    guard seen.insert(node).inserted else { continue }
    let box = bounds(node)
    let roleName = attribute(node, kAXRoleAttribute) as? String
    let scrolling = roleName == kAXScrollAreaRole ? box : item.scrollArea
    pending += children(node, scrolling: scrolling)
    guard let raw = box, frame.intersects(raw) else { continue }
    let rect = item.scrollArea.map { raw.intersection($0) } ?? raw
    guard !rect.isNull, !rect.isEmpty else { continue }
    let role = roleName ?? "AXUnknown"
    let label: String? = {
        guard let title = attribute(node, kAXTitleUIElementAttribute),
            CFGetTypeID(title) == AXUIElementGetTypeID() else { return nil }
        return attribute(title as! AXUIElement, kAXValueAttribute) as? String
    }()
    let text = [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap {
        attribute(node, $0) as? String
    }.first(where: { !$0.isEmpty }) ?? ""
    let object: [String:Any] = [
        "subrole": attribute(node, kAXSubroleAttribute) as? String ?? "",
        "roleDescription": attribute(node, kAXRoleDescriptionAttribute) as? String ?? "",
        "label": label ?? "",
        "id": "ax_\(elements.count)", "role": role, "text": text, "visible": true,
        "rect": ["x":rect.minX-frame.minX, "y":rect.minY-frame.minY, "width":rect.width, "height":rect.height]
    ]
    elements.append(object)
}
let document: [String:Any] = [
    "viewport": ["x":0, "y":0, "width":frame.width, "height":frame.height],
    "windowTitle": attribute(window, kAXTitleAttribute) as? String ?? "",
    "windowNumber": number, "elements": elements
]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: document))
