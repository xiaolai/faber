import FaberCore
import SwiftUI

/// Right column of the permanent full-height 3-column Studio dashboard:
/// Project metadata, Foreground Geometry sliders, Depth & Liquid Glass toggles, and clean Export footer.
struct InspectorView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: StudioMetrics.sectionSpacing) {
                    projectSection
                    layerTransformSection
                    materialSection
                    platformBackgroundSection
                    trayInspectorSection
                    craftAuditSection
                }
                .padding(.top, StudioMetrics.inspectorTopPadding)
                .padding(.horizontal, StudioMetrics.spaceLG)
                .padding(.bottom, StudioMetrics.inspectorScrollBottomPadding)
            }
            .controlSize(.small)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectStyle(.none, for: .bottom)

            exportFooter
        }
    }

    // MARK: - Section Header

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }

    // MARK: - Project Section

    private var projectSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            sectionHeader("Project")

            VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                Text("App Name")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(
                    "App Name",
                    text: Binding(
                        get: { viewModel.project.name },
                        set: {
                            viewModel.project.name = $0
                            viewModel.hasManualProjectNameOverride = true
                            viewModel.scheduleSessionAutosave()
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                Text("Bundle ID")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(
                    "Bundle ID",
                    text: Binding(
                        get: { viewModel.project.bundleIdentifier ?? "" },
                        set: {
                            viewModel.project.bundleIdentifier = $0.isEmpty ? nil : $0
                            viewModel.hasManualBundleIDOverride = true
                            viewModel.scheduleSessionAutosave()
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    // MARK: - Layer Transform Section

    private var layerTransformSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceMD) {
            sectionHeader("Foreground Geometry")

            if let layer = viewModel.selectedLayer {
                VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                    HStack {
                        Text("Scale")
                            .font(.callout)
                        Spacer()
                        Text("\(Int((layer.scale * 100).rounded()))%")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Slider(
                        value: Binding(
                            get: { layer.scale },
                            set: { newValue in
                                viewModel.updateSelectedLayer { $0.scale = newValue }
                            }
                        ),
                        in: StudioMetrics.scaleRange
                    )

                    HStack(spacing: StudioMetrics.spaceXS) {
                        ForEach(StudioMetrics.scalePresets, id: \.self) { preset in
                            Button("\(Int((preset * 100).rounded()))%") {
                                viewModel.updateSelectedLayer { $0.scale = preset }
                            }
                            .buttonStyle(.bordered)
                        }
                        Spacer()
                        Button {
                            viewModel.resetSelectedLayerTransform()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .frame(width: StudioMetrics.controlIconWidth)
                                .contentShape(Rectangle())
                                .accessibilityLabel("Reset Layer Transform")
                        }
                        .buttonStyle(.borderless)
                        .help("Reset Scale, Offset, Rotation & Opacity")
                    }
                }

                sliderRow(
                    title: "Offset X",
                    valueLabel: "\(Int(layer.offsetX.rounded())) pt",
                    value: Binding(
                        get: { layer.offsetX },
                        set: { newValue in
                            viewModel.updateSelectedLayer { $0.offsetX = newValue }
                        }
                    ),
                    range: StudioMetrics.offsetRange
                )

                sliderRow(
                    title: "Offset Y",
                    valueLabel: "\(Int(layer.offsetY.rounded())) pt",
                    value: Binding(
                        get: { layer.offsetY },
                        set: { newValue in
                            viewModel.updateSelectedLayer { $0.offsetY = newValue }
                        }
                    ),
                    range: StudioMetrics.offsetRange
                )

                sliderRow(
                    title: "Rotation",
                    valueLabel: "\(Int(layer.rotationDegrees.rounded()))°",
                    value: Binding(
                        get: { layer.rotationDegrees },
                        set: { newValue in
                            viewModel.updateSelectedLayer { $0.rotationDegrees = newValue }
                        }
                    ),
                    range: StudioMetrics.rotationRange
                )

                sliderRow(
                    title: "Opacity",
                    valueLabel: "\(Int((layer.opacity * 100).rounded()))%",
                    value: Binding(
                        get: { layer.opacity },
                        set: { newValue in
                            viewModel.updateSelectedLayer { $0.opacity = newValue }
                        }
                    ),
                    range: StudioMetrics.opacityRange
                )
            } else {
                Text("Select a foreground layer to edit scale, position, rotation, and opacity.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Material & Shadow Section

    private var materialSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceMD) {
            sectionHeader("Depth & Liquid Glass")

            if let layer = viewModel.selectedLayer {
                toggleRow(
                    title: "Contact Shadow",
                    isOn: Binding(
                        get: { layer.contactShadow.kind != .none },
                        set: { enabled in
                            viewModel.updateSelectedLayer {
                                $0.contactShadow = enabled
                                    ? ShadowSpec(kind: .neutral, opacity: max(0.3, $0.contactShadow.opacity))
                                    : .none
                            }
                        }
                    )
                )

                if layer.contactShadow.kind != .none {
                    sliderRow(
                        title: "Shadow Opacity",
                        valueLabel: "\(Int((layer.contactShadow.opacity * 100).rounded()))%",
                        value: Binding(
                            get: { layer.contactShadow.opacity },
                            set: { newValue in
                                viewModel.updateSelectedLayer {
                                    $0.contactShadow = ShadowSpec(kind: .neutral, opacity: newValue)
                                }
                            }
                        ),
                        range: StudioMetrics.shadowOpacityRange
                    )
                }

                toggleRow(
                    title: "Liquid Glass Layer",
                    isOn: Binding(
                        get: { layer.glass },
                        set: { enabled in
                            viewModel.updateSelectedLayer { $0.glass = enabled }
                        }
                    )
                )

                toggleRow(
                    title: "Specular Rim",
                    isOn: Binding(
                        get: { layer.specular },
                        set: { enabled in
                            viewModel.updateSelectedLayer { $0.specular = enabled }
                        }
                    )
                )
            } else {
                Text("No active layer selected.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Platform Framing Section

    private var platformBackgroundSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            sectionHeader("OS Framing")

            platformBackgroundRow(title: "Windows 11", target: .windows)
            platformBackgroundRow(title: "Linux", target: .linux)
            platformBackgroundRow(title: "Web Favicon", target: .web)

            Text("One subject drives every OS automatically: Bare Subject on Windows, Linux, Web Favicon & Tray; Containerized on Apple, Android, HarmonyOS & PWA Maskable.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func platformBackgroundRow(title: String, target: PlatformTarget) -> some View {
        let currentStyle = viewModel.backgroundStyle(for: target)
        let effectiveLabel = viewModel.usesBackgroundPlate(for: target) ? "Containerized" : "Bare Subject"
        let defaultLabel = target.defaultUsesBackgroundPlate ? "Containerized" : "Bare Subject"
        return HStack(spacing: StudioMetrics.spaceSM) {
            Text(title)
                .font(.callout)
            Spacer(minLength: StudioMetrics.spaceXS)
            Picker(
                title,
                selection: Binding(
                    get: { currentStyle },
                    set: { viewModel.setBackgroundStyle($0, for: target) }
                )
            ) {
                Text("Auto (\(defaultLabel))")
                    .tag(PlatformBackgroundStyle.osDefault)
                Text("Bare Subject")
                    .tag(PlatformBackgroundStyle.freeformTransparent)
                Text("Containerized")
                    .tag(PlatformBackgroundStyle.platedBackground)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .help("\(title): currently \(effectiveLabel)")
        }
    }

    // MARK: - Tray / Menu Bar Section

    private var trayInspectorSection: some View {
        let traySpec = viewModel.project.trayIcon
        return VStack(alignment: .leading, spacing: StudioMetrics.spaceMD) {
            sectionHeader("Tray Tuning")

            HStack(spacing: StudioMetrics.spaceSM) {
                inspectorTraySwatch(
                    image: viewModel.trayPreviewLight,
                    size: StudioMetrics.trayPreview18Size,
                    isDark: false,
                    label: "18 pt"
                )
                inspectorTraySwatch(
                    image: viewModel.trayPreviewDark,
                    size: StudioMetrics.trayPreview22Size,
                    isDark: true,
                    label: "22 px"
                )
                Spacer()
            }

            HStack(spacing: StudioMetrics.spaceXS) {
                Text("Optical Ink")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(viewModel.trayOpticalSummary)
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, StudioMetrics.spaceSM)
            .padding(.vertical, StudioMetrics.spaceSMTight)
            .background(
                .quaternary.opacity(StudioMetrics.stageTileBackgroundOpacity),
                in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
            )

            toggleRow(
                title: "Trimmed Ink",
                isOn: Binding(
                    get: { traySpec.opticalFit == .trimmedInk },
                    set: { enabled in
                        viewModel.updateTraySpec {
                            $0.opticalFit = enabled ? .trimmedInk : .canvasBounds
                        }
                    }
                )
            )

            if traySpec.opticalFit == .trimmedInk {
                toggleRow(
                    title: "Weight Compensation",
                    isOn: Binding(
                        get: { traySpec.opticalWeightCompensation },
                        set: { enabled in
                            viewModel.updateTraySpec { $0.opticalWeightCompensation = enabled }
                        }
                    )
                )

                toggleRow(
                    title: "Optical Centering",
                    isOn: Binding(
                        get: { traySpec.opticalCentering },
                        set: { enabled in
                            viewModel.updateTraySpec { $0.opticalCentering = enabled }
                        }
                    )
                )
            }

            Picker(
                "Tray Mode",
                selection: Binding(
                    get: { traySpec.renderingMode },
                    set: { mode in
                        viewModel.updateTraySpec { $0.renderingMode = mode }
                    }
                )
            ) {
                ForEach(TrayRenderingMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            sliderRow(
                title: "Tray Scale",
                valueLabel: "\(Int((traySpec.scale * 100).rounded()))%",
                value: Binding(
                    get: { traySpec.scale },
                    set: { newValue in
                        viewModel.updateTraySpec { $0.scale = newValue }
                    }
                ),
                range: StudioMetrics.trayScaleRange
            )

            if traySpec.renderingMode == .templateMonochrome {
                HStack(spacing: StudioMetrics.spaceSM) {
                    Text("Template Style")
                        .font(.callout)
                    Spacer(minLength: StudioMetrics.spaceXS)
                    Picker(
                        "Template Style",
                        selection: Binding(
                            get: { traySpec.templateStyle },
                            set: { style in
                                viewModel.updateTraySpec { $0.templateStyle = style }
                            }
                        )
                    ) {
                        ForEach(TrayTemplateStyle.allCases, id: \.self) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                sliderRow(
                    title: "Alpha Threshold",
                    valueLabel: "\(Int((traySpec.alphaThreshold * 100).rounded()))%",
                    value: Binding(
                        get: { traySpec.alphaThreshold },
                        set: { newValue in
                            viewModel.updateTraySpec { $0.alphaThreshold = newValue }
                        }
                    ),
                    range: StudioMetrics.trayAlphaThresholdRange
                )
            }
        }
    }

    // MARK: - Optical Craft Audit Section

    private var craftAuditSection: some View {
        let warnings = viewModel.craftAuditWarnings
        return VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            HStack {
                sectionHeader("Optical Craft")
                Spacer()
                if warnings.isEmpty {
                    Label("Pass", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, StudioMetrics.spaceSM)
                        .padding(.vertical, StudioMetrics.spaceXXS)
                        .background(Color.green.opacity(0.12), in: Capsule())
                } else {
                    Label("\(warnings.count)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                        .padding(.horizontal, StudioMetrics.spaceSM)
                        .padding(.vertical, StudioMetrics.spaceXXS)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
            }

            if warnings.isEmpty {
                Text("16px legibility, 18pt stroke survival, safe zones, and contrast look crisp.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                    ForEach(warnings) { warning in
                        HStack(alignment: .top, spacing: StudioMetrics.spaceXS) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .padding(.top, StudioMetrics.spaceXXS)
                            Text(warning.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(StudioMetrics.spaceSM)
                        .background(
                            Color.orange.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func inspectorTraySwatch(
        image: CGImage?,
        size: CGFloat,
        isDark: Bool,
        label: String
    ) -> some View {
        VStack(spacing: StudioMetrics.spaceXS) {
            Group {
                if let image {
                    Image(decorative: image, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size, height: size)
                } else {
                    Image(systemName: "menubar.rectangle")
                        .foregroundStyle(isDark ? Color.white : Color.primary)
                }
            }
            .frame(width: StudioMetrics.trayLoupeSize, height: StudioMetrics.trayLoupeSize)
            .background(
                isDark ? Color.black.opacity(StudioMetrics.stageSwatchDarkOpacity) : Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 0.5)
            )

            Text(label)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Control Helpers

    private func sliderRow(
        title: String,
        valueLabel: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title)
                    .font(.callout)
                Spacer()
                Text(valueLabel)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }

    private func toggleRow(title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.callout)
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }

    // MARK: - Export CTA Footer

    private var exportFooter: some View {
        VStack(spacing: StudioMetrics.spaceSM) {
            Button {
                viewModel.isShowingExportSheet = true
            } label: {
                Label("Export All Platforms…", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)

            if let summary = viewModel.lastExportSummary {
                Button {
                    viewModel.revealInFinder(summary.outputDirectory)
                } label: {
                    Label(
                        "Last export: \(summary.totalFiles) files — Show in Finder",
                        systemImage: "folder"
                    )
                    .font(.caption)
                    .lineLimit(1)
                }
                .buttonStyle(.link)
            }
        }
        .padding(.horizontal, StudioMetrics.spaceLG)
        .padding(.vertical, StudioMetrics.spaceMD)
        .frame(minHeight: StudioMetrics.footerHeight)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(StudioMetrics.stageEnvironmentSeparatorOpacity))
                .frame(height: 0.5)
        }
    }
}
