import SwiftUI

// Generated deterministically by Faber Stage (`stage.mock.v1`).
// Screen: faber-health-studio | Variant: B (Compact Floating Inspector Glass) | Locale: en

enum FaberHealthStudioBViewTokens {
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

struct FaberHealthStudioBView: View {
    @State private var toggleStates: [String: Bool] = [:]
    @State private var pickerStates: [String: Int] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: FaberHealthStudioBViewTokens.spaceMD) {
            if #available(macOS 26, *) {
                GlassEffectContainer(spacing: FaberHealthStudioBViewTokens.spaceSM) {
                    HStack(spacing: FaberHealthStudioBViewTokens.spaceMD) {
                        Label("Faber Stage • Variant B", systemImage: "cube.transparent.fill")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, FaberHealthStudioBViewTokens.spaceSM)
                            .padding(.vertical, FaberHealthStudioBViewTokens.spaceSM)
                            .background(Color.accentColor.opacity(FaberHealthStudioBViewTokens.strokeOpacity), in: Capsule())
                        Spacer()
                        Picker("Canvas", selection: pickerBinding("b-top-picker", defaultValue: 0)) {
                            Text("Overview").tag(0)
                            Text("Targets").tag(1)
                            Text("Diffs").tag(2)
                        }
                        .pickerStyle(.segmented)
                        Spacer()
                        Button("Run Audit", systemImage: "play.fill") {}
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(FaberHealthStudioBViewTokens.spaceMD)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: FaberHealthStudioBViewTokens.radiusLG))
                }
            } else {
                HStack(spacing: FaberHealthStudioBViewTokens.spaceMD) {
                    Label("Faber Stage • Variant B", systemImage: "cube.transparent.fill")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, FaberHealthStudioBViewTokens.spaceSM)
                        .padding(.vertical, FaberHealthStudioBViewTokens.spaceSM)
                        .background(Color.accentColor.opacity(FaberHealthStudioBViewTokens.strokeOpacity), in: Capsule())
                    Spacer()
                    Picker("Canvas", selection: pickerBinding("b-top-picker", defaultValue: 0)) {
                        Text("Overview").tag(0)
                        Text("Targets").tag(1)
                        Text("Diffs").tag(2)
                    }
                    .pickerStyle(.segmented)
                    Spacer()
                    Button("Run Audit", systemImage: "play.fill") {}
                        .buttonStyle(.borderedProminent)
                }
                .padding(FaberHealthStudioBViewTokens.spaceMD)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: FaberHealthStudioBViewTokens.radiusLG))
            }
            HStack(alignment: .center, spacing: FaberHealthStudioBViewTokens.spaceMD) {
                VStack(alignment: .leading, spacing: FaberHealthStudioBViewTokens.spaceMD) {
                    Text("Live Native Readiness")
                        .font(.largeTitle)
                    HStack(alignment: .center, spacing: FaberHealthStudioBViewTokens.spaceMD) {
                        VStack(alignment: .leading, spacing: FaberHealthStudioBViewTokens.spaceSM) {
                            Label("Render Fidelity", systemImage: "sparkles.rectangle.stack.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("100%")
                                .font(.title.bold())
                                .monospacedDigit()
                            Text("WindowServer @2x")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(FaberHealthStudioBViewTokens.spaceMD)
                        VStack(alignment: .leading, spacing: FaberHealthStudioBViewTokens.spaceSM) {
                            Label("Replay Drift", systemImage: "checkmark.shield.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("0")
                                .font(.title.bold())
                                .monospacedDigit()
                            Text("1,778 vectors")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(FaberHealthStudioBViewTokens.spaceMD)
                    }
                    VStack(alignment: .leading, spacing: FaberHealthStudioBViewTokens.spaceSM) {
                        Label("Floating Glass Inspector", systemImage: "macwindow")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, FaberHealthStudioBViewTokens.spaceSM)
                            .padding(.vertical, FaberHealthStudioBViewTokens.spaceSM)
                            .background(Color.accentColor.opacity(FaberHealthStudioBViewTokens.strokeOpacity), in: Capsule())
                        Label("SwiftUI Hot-Swap Ready", systemImage: "bolt.fill")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, FaberHealthStudioBViewTokens.spaceSM)
                            .padding(.vertical, FaberHealthStudioBViewTokens.spaceSM)
                            .background(Color.accentColor.opacity(FaberHealthStudioBViewTokens.strokeOpacity), in: Capsule())
                        Label("Non-Nested Glass Surface", systemImage: "square.stack.3d.up.fill")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, FaberHealthStudioBViewTokens.spaceSM)
                            .padding(.vertical, FaberHealthStudioBViewTokens.spaceSM)
                            .background(Color.accentColor.opacity(FaberHealthStudioBViewTokens.strokeOpacity), in: Capsule())
                    }
                }
                VStack(alignment: .leading, spacing: FaberHealthStudioBViewTokens.spaceMD) {
                    Text("Floating Inspector").font(.headline)
                    Toggle("Dynamic Type Preview", isOn: toggleBinding("b-t1", defaultValue: true))
                    Toggle("Semantic Colors Only", isOn: toggleBinding("b-t2", defaultValue: true))
                    Toggle("Reduce Transparency", isOn: toggleBinding("b-t3", defaultValue: false))
                    Picker("Locale", selection: pickerBinding("b-pick-loc", defaultValue: 1)) {
                        Text("EN").tag(0)
                        Text("中文").tag(1)
                        Text("日本語").tag(2)
                    }
                    .pickerStyle(.segmented)
                    Button("Promote to App Target", systemImage: "arrow.up.forward.app.fill") {}
                        .buttonStyle(.borderedProminent)
                }
                .padding(FaberHealthStudioBViewTokens.spaceLG)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(FaberHealthStudioBViewCardSurface())
            }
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

private struct FaberHealthStudioBViewCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: FaberHealthStudioBViewTokens.radiusMD))
            .overlay(RoundedRectangle(cornerRadius: FaberHealthStudioBViewTokens.radiusMD).stroke(Color.primary.opacity(FaberHealthStudioBViewTokens.strokeOpacity), lineWidth: FaberHealthStudioBViewTokens.strokeWidth))
    }
}

#Preview {
    FaberHealthStudioBView()
}
