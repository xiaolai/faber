// Faber iOS / iPadOS Compile Probe — verifies SwiftUI adaptive size classes,
// safe-area insets, and token-driven layout against the pinned iOS SDK.

#if canImport(SwiftUI)
import SwiftUI

public struct FaberIOSProbeToken {
    public static let spaceMD: CGFloat = 16
    public static let spaceSM: CGFloat = 8
    public static let radiusMD: CGFloat = 12
}

@available(iOS 17.0, macOS 14.0, *)
public struct FaberIOSAdaptiveProbeView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedItem: String? = "Overview"
    @State private var showInspector: Bool = false

    public init() {}

    public var body: some View {
        NavigationSplitView {
            List(["Overview", "Tokens", "Audit"], id: \.self, selection: $selectedItem) { item in
                Label(item, systemImage: "square.grid.2x2")
            }
            .navigationTitle("Faber Probe")
        } detail: {
            VStack(alignment: .leading, spacing: FaberIOSProbeToken.spaceMD) {
                Text(selectedItem ?? "Overview")
                    .font(.title2)
                Text(horizontalSizeClass == .compact ? "Compact Posture" : "Regular Posture")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .padding(FaberIOSProbeToken.spaceMD)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: FaberIOSProbeToken.spaceSM) {
                    Button("Inspect") { showInspector.toggle() }
                        .accessibilityLabel("Toggle Inspector")
                }
                .padding(FaberIOSProbeToken.spaceSM)
            }
            .inspector(isPresented: $showInspector) {
                Text("Inspector Surface")
                    .padding(FaberIOSProbeToken.spaceMD)
            }
        }
    }
}
#endif
