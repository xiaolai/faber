import SwiftUI
struct BadView: View {
    let base = 8
    let pad = base + 8
    var body: some View {
        Text("Hello").padding(pad)
    }
}
