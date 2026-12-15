import SwiftUI
private enum StudioMetrics {
    static let gap: CGFloat = 14
}
struct BadView: View {
    var body: some View {
        VStack(spacing: StudioMetrics.gap) { Text("Hi") }
    }
}
