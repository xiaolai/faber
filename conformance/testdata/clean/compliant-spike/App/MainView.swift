import SwiftUI

struct MainView: View {
    var body: some View {
        NavigationSplitView {
            List {
                Text("Icons")
            }
        } detail: {
            VStack(spacing: DS.Space.md) {
                HStack(spacing: DS.Space.md) {
                    Button(action: {}) {
                        Image(systemName: "plus").fontWeight(.regular)
                    }
                    .accessibilityLabel("Add Icon")
                    .help("Add Icon")
                    Button(action: {}) {
                        Image(systemName: "square.and.arrow.up").fontWeight(.regular)
                    }
                    .accessibilityLabel("Export Icon")
                    .help("Export Icon")
                }
                // faber-allow: semantic-separator
                Divider()
                Text("Faber Studio")
                    .padding(DS.Space.md)
            }
        }
    }
}

final class SafeComposer {
    func keyDown(with event: Any) {
        if hasMarkedText() { return }
    }
    func hasMarkedText() -> Bool { false }
}
