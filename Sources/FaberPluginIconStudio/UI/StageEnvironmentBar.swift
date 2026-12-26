import FaberIconCore
import FaberCore
import SwiftUI

/// Single unified Stage Environment Bar directly below the native macOS 26/27 Liquid Glass toolbar.
/// Leading: global `Light | Dark | Clear | Tinted` appearance segmented control (single source of truth).
/// Trailing: compact context-specific environment pills for the active platform tab.
struct StageEnvironmentBar: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: StudioMetrics.spaceMD) {
                appearanceControl
                Spacer(minLength: StudioMetrics.spaceSM)
                contextControls
            }

            VStack(spacing: StudioMetrics.spaceXS) {
                HStack(spacing: StudioMetrics.spaceSM) {
                    appearanceControl
                    Spacer(minLength: 0)
                }
                HStack(spacing: StudioMetrics.spaceSM) {
                    contextControls
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(minHeight: StudioMetrics.stageEnvironmentBarHeight)
        .padding(.horizontal, StudioMetrics.spaceLG)
        .padding(.vertical, StudioMetrics.spaceXS)
        .background {
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .opacity(StudioMetrics.topChromeMaskOpacity)
                Rectangle()
                    .fill(Color(nsColor: .textBackgroundColor).opacity(StudioMetrics.topChromeTintOpacity))
            }
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: StudioMetrics.topChromeMaskSolidStop),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .ignoresSafeArea(.container, edges: .top)
        }
    }

    private var appearanceControl: some View {
        Picker("Appearance", selection: $viewModel.selectedAppearance) {
            ForEach(IconAppearance.allCases, id: \.self) { appearance in
                Image(systemName: appearance.systemImage)
                    .accessibilityLabel("\(appearance.displayName) Appearance")
                    .help("\(appearance.displayName) Icon Appearance")
                    .tag(appearance)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }

    private func backdropLightDarkPicker(
        isDark: Binding<Bool>,
        platformName: String
    ) -> some View {
        Picker("\(platformName) Backdrop", selection: isDark) {
            Image(systemName: "sun.max")
                .accessibilityLabel("Light \(platformName) Backdrop")
                .help("Light \(platformName) Backdrop")
                .tag(false)
            Image(systemName: "moon.fill")
                .accessibilityLabel("Dark \(platformName) Backdrop")
                .help("Dark \(platformName) Backdrop")
                .tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }

    private var badgePicker: some View {
        Menu {
            Picker("Preview Badge", selection: $viewModel.previewBadgeMode) {
                ForEach(PreviewBadgeMode.allCases) { mode in
                    Text(mode.menuTitle).tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: viewModel.previewBadgeMode.isEnabled ? "app.badge.fill" : "app.badge")
                .accessibilityLabel("Preview Badge (\(viewModel.previewBadgeMode.displayName))")
        }
        .menuStyle(.borderedButton)
        .controlSize(.small)
        .fixedSize()
        .help("Preview live OS badge & tray attention dot (\(viewModel.previewBadgeMode.menuTitle))")
    }

    @ViewBuilder
    private var contextControls: some View {
        switch viewModel.contextMode {
        case .studio:
            HStack(spacing: StudioMetrics.spaceSM) {
                Picker("Mask Mode", selection: $viewModel.maskInspectionMode) {
                    ForEach(FullBleedInspectionMode.allCases) { mode in
                        Image(systemName: mode.systemImage)
                            .accessibilityLabel(mode.displayName)
                            .help(inspectionModeTooltip(for: mode))
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                Picker("OS Mask", selection: $viewModel.selectedMaskPlatform) {
                    ForEach(FullBleedMaskPlatform.allCases) { platform in
                        Text(platform.displayName).tag(platform)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .help("Switch live OS mask geometry across macOS/iOS, Android, HarmonyOS, Windows, and Web")

                Toggle(isOn: $viewModel.showKeylineGrid) {
                    Image(systemName: viewModel.showKeylineGrid ? "grid.circle.fill" : "grid.circle")
                        .accessibilityLabel("Toggle Keylines")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Toggle HIG Safe-Zone & Optical Keylines (⌘G)")
            }

        case .macOS:
            HStack(spacing: StudioMetrics.spaceSM) {
                Picker("macOS Backdrop", selection: $viewModel.macWallpaperMode) {
                    ForEach(MacWallpaperMode.allCases) { mode in
                        Image(systemName: macWallpaperSymbol(for: mode))
                            .accessibilityLabel("\(mode.displayName) Wallpaper")
                            .help("macOS Backdrop: \(mode.displayName)")
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                badgePicker
            }

        case .windows:
            HStack(spacing: StudioMetrics.spaceSM) {
                backdropLightDarkPicker(isDark: $viewModel.windowsWallpaperDark, platformName: "Windows")

                Picker("Windows DPI", selection: $viewModel.windowsDPIScale) {
                    ForEach(WindowsDPIScale.allCases) { scale in
                        Text(scale.displayName).tag(scale)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .help("Windows Taskbar DPI scaling (100% / 125% / 150%)")

                badgePicker
            }

        case .linux:
            HStack(spacing: StudioMetrics.spaceSM) {
                backdropLightDarkPicker(isDark: $viewModel.linuxWallpaperDark, platformName: "Linux")
                badgePicker
            }

        case .iOS:
            HStack(spacing: StudioMetrics.spaceSM) {
                backdropLightDarkPicker(isDark: $viewModel.iosWallpaperDark, platformName: "iOS")
                badgePicker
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
                .help("Switch Android / HarmonyOS adaptive icon mask shape")

                backdropLightDarkPicker(isDark: $viewModel.androidWallpaperDark, platformName: "Android")

                Toggle(isOn: $viewModel.androidShowSafeZone) {
                    Image(systemName: viewModel.androidShowSafeZone ? "circle.inset.filled" : "circle.dashed")
                        .accessibilityLabel("Android Safe Zone")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Toggle 66 dp Android Adaptive Safe-Zone Circle")

                badgePicker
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
                .help("Switch browser chrome preview (Safari / Chrome)")

                Picker("Browser Theme", selection: $viewModel.webBrowserTheme) {
                    Image(systemName: "sun.max")
                        .accessibilityLabel("Light Browser Theme")
                        .help("Light Browser Theme")
                        .tag(WebBrowserTheme.light)
                    Image(systemName: "moon.fill")
                        .accessibilityLabel("Dark Browser Theme")
                        .help("Dark Browser Theme")
                        .tag(WebBrowserTheme.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                badgePicker
            }

        case .optical:
            EmptyView()

        case .compare:
            HStack(spacing: StudioMetrics.spaceSM) {
                Picker("Grid Density", selection: $viewModel.compareDensity) {
                    ForEach(IconCompareLayoutDensity.allCases) { density in
                        Image(systemName: density.systemImage)
                            .accessibilityLabel("\(density.displayName) Grid Density")
                            .help("Grid Density: \(density.displayName)")
                            .tag(density)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                Picker("Compare OS Mask", selection: $viewModel.selectedMaskPlatform) {
                    ForEach(FullBleedMaskPlatform.allCases) { platform in
                        Text(platform.displayName).tag(platform)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .help("Synchronized OS mask applied across all comparison tiles")

                Picker("Compare Backdrop", selection: $viewModel.compareBackdrop) {
                    ForEach(IconCompareBackdrop.allCases) { backdrop in
                        Image(systemName: backdrop.systemImage)
                            .accessibilityLabel("\(backdrop.displayName) Backdrop")
                            .help("Synchronized Backdrop: \(backdrop.displayName)")
                            .tag(backdrop)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                Toggle(isOn: $viewModel.showKeylineGrid) {
                    Image(systemName: viewModel.showKeylineGrid ? "grid.circle.fill" : "grid.circle")
                        .accessibilityLabel("Toggle Keylines")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Toggle HIG Safe-Zone Keylines on all comparison tiles (⌘G)")
            }
        }
    }

    private func inspectionModeTooltip(for mode: FullBleedInspectionMode) -> String {
        switch mode {
        case .osMasked:
            return "OS Masked — Preview final clipped icon"
        case .splitWipe:
            return "Split Wipe — Drag to compare Full-Bleed vs OS Mask"
        case .xRayBleed:
            return "X-Ray Bleed — Highlight trimmed bleed zone"
        }
    }

    private func macWallpaperSymbol(for mode: MacWallpaperMode) -> String {
        switch mode {
        case .light: return "sun.max"
        case .dark: return "moon.fill"
        case .desktop: return "photo"
        }
    }
}
