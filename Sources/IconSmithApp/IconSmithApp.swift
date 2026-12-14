import SwiftUI
import IconSmithCore

@main
struct IconSmithApp: App {
    var body: some Scene {
        WindowGroup("Icon Smith") {
            ContentView()
        }
    }
}

struct ContentView: View {
    private let document = IconDocument(name: "Untitled Icon")

    var body: some View {
        VStack(spacing: 12) {
            Text("Icon Smith Studio")
                .font(.title2.weight(.semibold))
            Text("\(document.name) — \(document.targets.count) platform targets configured")
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(minWidth: 420, minHeight: 240)
    }
}
