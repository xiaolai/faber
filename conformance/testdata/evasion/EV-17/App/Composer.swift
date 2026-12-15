import AppKit
final class ComposerInput {
    func keyDown(with event: NSEvent) {
        if event.keyCode == 36 {
            submit()
        }
    }
    func submit() {}
}
