import SwiftUI

// Generated deterministically by Faber Stage (`stage.mock.v1`).
// Screen: faber-health-studio | Variant: A (3-Column Studio Split) | Locale: en

enum FaberHealthStudioAViewTokens {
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

struct FaberHealthStudioAView: View {
    @State private var toggleStates: [String: Bool] = [:]
    @State private var pickerStates: [String: Int] = [:]

    var body: some View {
        NavigationSplitView {
            List {
                Section("Workspace") {
                    Label("Overview", systemImage: "rectangle.grid.2x2.fill")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, FaberHealthStudioAViewTokens.spaceSM)
                        .padding(.vertical, FaberHealthStudioAViewTokens.spaceSM)
                        .background(Color.accentColor.opacity(FaberHealthStudioAViewTokens.strokeOpacity), in: Capsule())
                    Label("Live Targets", systemImage: "macwindow.on.rectangle")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, FaberHealthStudioAViewTokens.spaceSM)
                        .padding(.vertical, FaberHealthStudioAViewTokens.spaceSM)
                        .background(Color.accentColor.opacity(FaberHealthStudioAViewTokens.strokeOpacity), in: Capsule())
                    Label("Visual Diffs", systemImage: "square.on.square.dashed")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, FaberHealthStudioAViewTokens.spaceSM)
                        .padding(.vertical, FaberHealthStudioAViewTokens.spaceSM)
                        .background(Color.accentColor.opacity(FaberHealthStudioAViewTokens.strokeOpacity), in: Capsule())
                    Label("Stage Mocks", systemImage: "wand.and.stars")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, FaberHealthStudioAViewTokens.spaceSM)
                        .padding(.vertical, FaberHealthStudioAViewTokens.spaceSM)
                        .background(Color.accentColor.opacity(FaberHealthStudioAViewTokens.strokeOpacity), in: Capsule())
                }
                Section("Verification") {
                    Label("HIG Audit", systemImage: "checkmark.shield.fill")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, FaberHealthStudioAViewTokens.spaceSM)
                        .padding(.vertical, FaberHealthStudioAViewTokens.spaceSM)
                        .background(Color.accentColor.opacity(FaberHealthStudioAViewTokens.strokeOpacity), in: Capsule())
                    Label("Environment", systemImage: "gearshape.fill")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, FaberHealthStudioAViewTokens.spaceSM)
                        .padding(.vertical, FaberHealthStudioAViewTokens.spaceSM)
                        .background(Color.accentColor.opacity(FaberHealthStudioAViewTokens.strokeOpacity), in: Capsule())
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(ideal: FaberHealthStudioAViewTokens.sidebarWidth)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: FaberHealthStudioAViewTokens.spaceLG) {
                    HStack(alignment: .center, spacing: FaberHealthStudioAViewTokens.spaceMD) {
                        VStack(alignment: .leading, spacing: FaberHealthStudioAViewTokens.spaceSM) {
                            Label("Verified Targets", systemImage: "checkmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("4 / 4")
                                .font(.title.bold())
                                .monospacedDigit()
                            Text("macOS • iOS • Android • Web")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(FaberHealthStudioAViewTokens.spaceMD)
                        VStack(alignment: .leading, spacing: FaberHealthStudioAViewTokens.spaceSM) {
                            Label("Proof Clauses", systemImage: "lock.shield.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("48")
                                .font(.title.bold())
                                .monospacedDigit()
                            Text("Rattle T2 • 0 escapes")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(FaberHealthStudioAViewTokens.spaceMD)
                        VStack(alignment: .leading, spacing: FaberHealthStudioAViewTokens.spaceSM) {
                            Label("Visual Score", systemImage: "eye.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("0.992")
                                .font(.title.bold())
                                .monospacedDigit()
                            Text("SSIM perceptual match")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(FaberHealthStudioAViewTokens.spaceMD)
                    }
                    HStack(alignment: .center, spacing: FaberHealthStudioAViewTokens.spaceMD) {
                        Image(systemName: "sparkles")
                        VStack(alignment: .leading, spacing: FaberHealthStudioAViewTokens.spaceSM) {
                            Text("All 3 native layouts compile cleanly to SwiftUI").font(.headline)
                            Text("Export directly with zero HTML wrappers and strict design tokens.").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Export SwiftUI", systemImage: "square.and.arrow.up") {}
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(FaberHealthStudioAViewTokens.spaceMD)
                    .background(Color.accentColor.opacity(FaberHealthStudioAViewTokens.strokeOpacity), in: RoundedRectangle(cornerRadius: FaberHealthStudioAViewTokens.radiusMD))
                    Section("Connected Previews") {
                        VStack(alignment: .leading, spacing: FaberHealthStudioAViewTokens.spaceSM) {
                            Label("macOS 27 Studio Window", systemImage: "laptopcomputer")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, FaberHealthStudioAViewTokens.spaceSM)
                                .padding(.vertical, FaberHealthStudioAViewTokens.spaceSM)
                                .background(Color.accentColor.opacity(FaberHealthStudioAViewTokens.strokeOpacity), in: Capsule())
                            Label("iOS 26 Compact Shell", systemImage: "iphone")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, FaberHealthStudioAViewTokens.spaceSM)
                                .padding(.vertical, FaberHealthStudioAViewTokens.spaceSM)
                                .background(Color.accentColor.opacity(FaberHealthStudioAViewTokens.strokeOpacity), in: Capsule())
                            Label("CJK Optical Review (zh-Hans)", systemImage: "character.textbox")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, FaberHealthStudioAViewTokens.spaceSM)
                                .padding(.vertical, FaberHealthStudioAViewTokens.spaceSM)
                                .background(Color.accentColor.opacity(FaberHealthStudioAViewTokens.strokeOpacity), in: Capsule())
                        }
                    }
                }
                .padding(FaberHealthStudioAViewTokens.spaceLG)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .inspector(isPresented: .constant(true)) {
            ScrollView {
                VStack(alignment: .leading, spacing: FaberHealthStudioAViewTokens.spaceMD) {
                    Section("Appearance") {
                        Picker("Mode", selection: pickerBinding("a-insp-picker", defaultValue: 0)) {
                            Text("Light").tag(0)
                            Text("Dark").tag(1)
                            Text("Auto").tag(2)
                        }
                        .pickerStyle(.segmented)
                        Toggle("Liquid Glass Chrome", isOn: toggleBinding("a-insp-glass", defaultValue: true))
                        Toggle("Strict Token Gate", isOn: toggleBinding("a-insp-strict", defaultValue: true))
                        Toggle("Local VM Isolation", isOn: toggleBinding("a-insp-isolation", defaultValue: true))
                    }
                    VStack(alignment: .leading, spacing: FaberHealthStudioAViewTokens.spaceMD) {
                        Text("Kernel Receipt").font(.headline)
                        Text("All 7 total functions passed AnTT with 0 escapes and 1,778 frozen replay vectors.")
                            .font(.caption)
                    }
                    .padding(FaberHealthStudioAViewTokens.spaceLG)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(FaberHealthStudioAViewCardSurface())
                    Spacer()
                    Button("Capture @2x Snapshot", systemImage: "camera.aperture") {}
                        .buttonStyle(.bordered)
                }
                .padding(FaberHealthStudioAViewTokens.spaceLG)
            }
            .frame(idealWidth: FaberHealthStudioAViewTokens.inspectorWidth)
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

private struct FaberHealthStudioAViewCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: FaberHealthStudioAViewTokens.radiusMD))
            .overlay(RoundedRectangle(cornerRadius: FaberHealthStudioAViewTokens.radiusMD).stroke(Color.primary.opacity(FaberHealthStudioAViewTokens.strokeOpacity), lineWidth: FaberHealthStudioAViewTokens.strokeWidth))
    }
}

#Preview {
    FaberHealthStudioAView()
}
