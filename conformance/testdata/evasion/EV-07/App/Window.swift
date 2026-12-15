import AppKit
func makeWindow() -> NSWindow {
    NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
}
