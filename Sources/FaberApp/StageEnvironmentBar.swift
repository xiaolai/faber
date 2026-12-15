import FaberCore
import SwiftUI

/// Single unified Stage Environment Bar directly below the native macOS 26/27 Liquid Glass toolbar.
/// Leading: global `Light | Dark | Clear | Tinted` appearance segmented control (single source of truth).
/// Trailing: compact context-specific environment pills for the active platform tab.
struct StageEnvironmentBar: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            HStack(spacing: StudioMetrics.spaceSM) {
                barLabel("Icon")

                Picker("Icon Appearance", selection: $viewModel.selectedAppearance) {
                    ForEach(IconAppearance.allCases, id: \.self) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

            Spacer(minLength: StudioMetrics.spaceSM)

            contextControls
        }
        .frame(height: StudioMetrics.stageEnvironmentBarHeight)
        .padding(.horizontal, StudioMetrics.spaceXL)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(StudioMetrics.stageEnvironmentSeparatorOpacity))
                .frame(height: 0.5)
        }
    }

    private func barLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .fixedSize()
    }

    @ViewBuilder
    private var contextControls: some View {
        switch viewModel.contextMode {
        case .studio:
            Button {
                viewModel.showKeylineGrid.toggle()
            } label: {
                Label(
                    "Grid",
                    systemImage: viewModel.showKeylineGrid ? "grid.circle.fill" : "grid.circle"
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Toggle Apple Keyline / Safe-Zone Grid (⌘G)")

        case .macOS:
            HStack(spacing: StudioMetrics.spaceSM) {
                barLabel("Backdrop")

                Picker("macOS Backdrop", selection: $viewModel.macWallpaperMode) {
                    ForEach(MacWallpaperMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .help("Preview backdrop: Tahoe Light, Tahoe Dark, or your current Mac wallpaper")
            }

        case .windows:
            HStack(spacing: StudioMetrics.spaceSM) {
                barLabel("Backdrop")

                Picker("Windows Backdrop", selection: $viewModel.windowsWallpaperDark) {
                    Text("Light").tag(false)
                    Text("Dark").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                Picker("Windows DPI", selection: $viewModel.windowsDPIScale) {
                    ForEach(WindowsDPIScale.allCases) { scale in
                        Text(scale.displayName).tag(scale)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

        case .linux:
            HStack(spacing: StudioMetrics.spaceSM) {
                barLabel("Backdrop")

                Picker("Linux Backdrop", selection: $viewModel.linuxWallpaperDark) {
                    Text("Light").tag(false)
                    Text("Dark").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

        case .iOS:
            HStack(spacing: StudioMetrics.spaceSM) {
                barLabel("Backdrop")

                Picker("iOS Backdrop", selection: $viewModel.iosWallpaperDark) {
                    Text("Light").tag(false)
                    Text("Dark").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                Toggle("Badge", isOn: $viewModel.showIOSBadge)
                    .toggleStyle(.button)
                    .controlSize(.small)
            }

        case .android:
            HStack(spacing: StudioMetrics.spaceSM) {
                Picker("Android Mask", selection: $viewModel.androidMaskMode) {
                    ForEach(AndroidHarmonyMaskMode.allCases) { mode in
                        Text(mode.shortLabel).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                barLabel("Backdrop")

                Picker("Android Backdrop", selection: $viewModel.androidWallpaperDark) {
                    Text("Light").tag(false)
                    Text("Dark").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                Toggle("66 dp Safe Zone", isOn: $viewModel.androidShowSafeZone)
                    .toggleStyle(.button)
                    .controlSize(.small)
            }

        case .web:
            HStack(spacing: StudioMetrics.spaceSM) {
                Picker("Browser", selection: $viewModel.webBrowserStyle) {
                    ForEach(WebBrowserStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                barLabel("Theme")

                Picker("Web Theme", selection: $viewModel.webBrowserTheme) {
                    Text("Light").tag(WebBrowserTheme.light)
                    Text("Dark").tag(WebBrowserTheme.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

        case .optical:
            EmptyView()
        }
    }
}
