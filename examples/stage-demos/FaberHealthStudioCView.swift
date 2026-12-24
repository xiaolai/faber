import SwiftUI

// Generated deterministically by Faber Stage (`stage.mock.v1`).
// Screen: faber-health-studio | Variant: C (Focused Single-Canvas + Toolbar Pill) | Locale: en

enum FaberHealthStudioCViewTokens {
    static let spaceSM: CGFloat = 8
    static let spaceMD: CGFloat = 12
    static let spaceLG: CGFloat = 16
    static let radiusMD: CGFloat = 12
    static let radiusLG: CGFloat = 16
    static let sidebarWidth: CGFloat = 216
    static let inspectorWidth: CGFloat = 276
    static let strokeOpacity: Double = 0.14
    static let strokeWidth: CGFloat = 1
}

struct FaberHealthStudioCView: View {
    @State private var toggleStates: [String: Bool] = [:]
    @State private var pickerStates: [String: Int] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: FaberHealthStudioCViewTokens.spaceMD) {
            if #available(macOS 26, *) {
                GlassEffectContainer(spacing: FaberHealthStudioCViewTokens.spaceSM) {
                    HStack(spacing: FaberHealthStudioCViewTokens.spaceMD) {
                        Label("Variant C", systemImage: "target")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, FaberHealthStudioCViewTokens.spaceSM)
                            .padding(.vertical, FaberHealthStudioCViewTokens.spaceSM)
                            .background(Color.accentColor.opacity(FaberHealthStudioCViewTokens.strokeOpacity), in: Capsule())
                        Spacer()
                        Picker("Step", selection: pickerBinding("c-pill-seg", defaultValue: 1)) {
                            Text("Design").tag(0)
                            Text("Verify").tag(1)
                            Text("Export").tag(2)
                        }
                        .pickerStyle(.segmented)
                        Spacer()
                        Button("Export", systemImage: "square.and.arrow.up") {}
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(FaberHealthStudioCViewTokens.spaceMD)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: FaberHealthStudioCViewTokens.radiusLG))
                }
            } else {
                HStack(spacing: FaberHealthStudioCViewTokens.spaceMD) {
                    Label("Variant C", systemImage: "target")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, FaberHealthStudioCViewTokens.spaceSM)
                        .padding(.vertical, FaberHealthStudioCViewTokens.spaceSM)
                        .background(Color.accentColor.opacity(FaberHealthStudioCViewTokens.strokeOpacity), in: Capsule())
                    Spacer()
                    Picker("Step", selection: pickerBinding("c-pill-seg", defaultValue: 1)) {
                        Text("Design").tag(0)
                        Text("Verify").tag(1)
                        Text("Export").tag(2)
                    }
                    .pickerStyle(.segmented)
                    Spacer()
                    Button("Export", systemImage: "square.and.arrow.up") {}
                        .buttonStyle(.borderedProminent)
                }
                .padding(FaberHealthStudioCViewTokens.spaceMD)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: FaberHealthStudioCViewTokens.radiusLG))
            }
            Text("Ready to Review Your Native Mock")
                .font(.largeTitle)
            Text("One focused column keeps typography, spacing, and real macOS 27 controls effortless to evaluate.")
                .font(.callout)
            Form {
                Section("Quality Gates") {
                    Toggle("Zero HTML / Wireframe Fallbacks", isOn: toggleBinding("c-g1", defaultValue: true))
                    Toggle("Monotonic Generation Fencing", isOn: toggleBinding("c-g2", defaultValue: true))
                    Toggle("Compilable SwiftUI Output", isOn: toggleBinding("c-g3", defaultValue: true))
                }
                HStack(alignment: .center, spacing: FaberHealthStudioCViewTokens.spaceMD) {
                    Image(systemName: "square.split.2x2")
                    VStack(alignment: .leading, spacing: FaberHealthStudioCViewTokens.spaceSM) {
                        Text("Switch seamlessly between Variants A, B, and C").font(.headline)
                        Text("Compare Light, Dark, and Chinese layouts side-by-side before writing production UI code.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Approve Variant C", systemImage: "checkmark.circle.fill") {}
                        .buttonStyle(.borderedProminent)
                }
                .padding(FaberHealthStudioCViewTokens.spaceMD)
                .background(Color.accentColor.opacity(FaberHealthStudioCViewTokens.strokeOpacity), in: RoundedRectangle(cornerRadius: FaberHealthStudioCViewTokens.radiusMD))
            }
            .formStyle(.grouped)
        }
    }

    private func toggleBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { toggleStates[key] ?? defaultValue },
            set: { toggleStates[key] = $0 }
        )
    }

    private func pickerBinding(_ key: String, defaultValue: Int) -> Binding<Int> {
        Binding(
            get: { pickerStates[key] ?? defaultValue },
            set: { pickerStates[key] = $0 }
        )
    }
}

private struct FaberHealthStudioCViewCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: FaberHealthStudioCViewTokens.radiusMD))
            .overlay(RoundedRectangle(cornerRadius: FaberHealthStudioCViewTokens.radiusMD).stroke(Color.primary.opacity(FaberHealthStudioCViewTokens.strokeOpacity), lineWidth: FaberHealthStudioCViewTokens.strokeWidth))
    }
}

#Preview {
    FaberHealthStudioCView()
}
