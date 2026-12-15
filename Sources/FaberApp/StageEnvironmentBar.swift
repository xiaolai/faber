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
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(StudioMetrics.stageEnvironmentSeparatorOpacity))
                .frame(height: 0.5)
        }
    }

    private var appearanceControl: some View {
        HStack(spacing: StudioMetrics.spaceXXS) {
            ForEach(IconAppearance.allCases, id: \.self) { appearance in
                stageIconButton(
                    systemImage: appearance.systemImage,
                    title: "\(appearance.displayName) Appearance",
                    help: "\(appearance.displayName) Icon Appearance",
                    isActive: viewModel.selectedAppearance == appearance
                ) {
                    viewModel.selectedAppearance = appearance
                }
            }
        }
    }

    @ViewBuilder
    private func stageIconButton(
        systemImage: String,
        title: String,
        help: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let button = Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: StudioMetrics.controlIconWidth)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .controlSize(.small)
        .help(help)

        if isActive {
            button
                .buttonStyle(.borderedProminent)
        } else {
            button
                .buttonStyle(.borderless)
        }
    }

    private func backdropLightDarkButtons(
        isDark: Binding<Bool>,
        platformName: String
    ) -> some View {
        HStack(spacing: StudioMetrics.spaceXXS) {
            stageIconButton(
                systemImage: "sun.max",
                title: "Light \(platformName) Backdrop",
                help: "Light \(platformName) Backdrop",
                isActive: !isDark.wrappedValue
            ) {
                isDark.wrappedValue = false
            }

            stageIconButton(
                systemImage: "moon.fill",
                title: "Dark \(platformName) Backdrop",
                help: "Dark \(platformName) Backdrop",
                isActive: isDark.wrappedValue
            ) {
                isDark.wrappedValue = true
            }
        }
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
                HStack(spacing: StudioMetrics.spaceXXS) {
                    ForEach(FullBleedInspectionMode.allCases) { mode in
                        stageIconButton(
                            systemImage: mode.systemImage,
                            title: mode.displayName,
                            help: inspectionModeTooltip(for: mode),
                            isActive: viewModel.maskInspectionMode == mode
                        ) {
                            viewModel.maskInspectionMode = mode
                        }
                    }
                }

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

                stageIconButton(
                    systemImage: viewModel.showKeylineGrid ? "grid.circle.fill" : "grid.circle",
                    title: "Toggle Keylines",
                    help: "Toggle HIG Safe-Zone & Optical Keylines (⌘G)",
                    isActive: viewModel.showKeylineGrid
                ) {
                    viewModel.showKeylineGrid.toggle()
                }
            }

        case .macOS:
            HStack(spacing: StudioMetrics.spaceSM) {
                HStack(spacing: StudioMetrics.spaceXXS) {
                    ForEach(MacWallpaperMode.allCases) { mode in
                        stageIconButton(
                            systemImage: macWallpaperSymbol(for: mode),
                            title: "\(mode.displayName) Wallpaper",
                            help: "macOS Backdrop: \(mode.displayName)",
                            isActive: viewModel.macWallpaperMode == mode
                        ) {
                            viewModel.macWallpaperMode = mode
                        }
                    }
                }

                badgePicker
            }

        case .windows:
            HStack(spacing: StudioMetrics.spaceSM) {
                backdropLightDarkButtons(isDark: $viewModel.windowsWallpaperDark, platformName: "Windows")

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
                backdropLightDarkButtons(isDark: $viewModel.linuxWallpaperDark, platformName: "Linux")
                badgePicker
            }

        case .iOS:
            HStack(spacing: StudioMetrics.spaceSM) {
                backdropLightDarkButtons(isDark: $viewModel.iosWallpaperDark, platformName: "iOS")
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

                backdropLightDarkButtons(isDark: $viewModel.androidWallpaperDark, platformName: "Android")

                stageIconButton(
                    systemImage: viewModel.androidShowSafeZone ? "circle.inset.filled" : "circle.dashed",
                    title: "Android Safe Zone",
                    help: "Toggle 66 dp Android Adaptive Safe-Zone Circle",
                    isActive: viewModel.androidShowSafeZone
                ) {
                    viewModel.androidShowSafeZone.toggle()
                }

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

                HStack(spacing: StudioMetrics.spaceXXS) {
                    stageIconButton(
                        systemImage: "sun.max",
                        title: "Light Browser Theme",
                        help: "Light Browser Theme",
                        isActive: viewModel.webBrowserTheme == .light
                    ) {
                        viewModel.webBrowserTheme = .light
                    }

                    stageIconButton(
                        systemImage: "moon.fill",
                        title: "Dark Browser Theme",
                        help: "Dark Browser Theme",
                        isActive: viewModel.webBrowserTheme == .dark
                    ) {
                        viewModel.webBrowserTheme = .dark
                    }
                }

                badgePicker
            }

        case .optical:
            EmptyView()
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
