import SwiftUI
struct TrayApp: App {
    @State var indexingProgress = 0.5
    var body: some Scene {
        MenuBarExtra("Faber") {
            Text("Menu")
        } label: {
            Image(systemName: "hammer").opacity(indexingProgress)
        }
    }
}
