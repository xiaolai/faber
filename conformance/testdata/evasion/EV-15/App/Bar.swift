import SwiftUI
struct Bar: View {
    var body: some View {
        HStack {
            Image(systemName: "plus").fontWeight(.regular)
            Image(systemName: "mic").fontWeight(.heavy)
        }
    }
}
