import IconSmithCore
import SwiftUI

/// Trailing `.inspector` column with calibrated layer geometry, material toggles,
/// project metadata, and universal all-platform export CTA.
struct InspectorView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                projectSection
                layerTransformSection
                materialSection
            }
            .formStyle(.grouped)

            Divider()

            exportFooter
        }
        .inspectorColumnWidth(
            min: StudioMetrics.inspectorMinWidth,
            ideal: StudioMetrics.inspectorIdealWidth,
            max: StudioMetrics.inspectorMaxWidth
        )
    }

    // MARK: - Project Section

    private var projectSection: some View {
        Section("Project") {
            TextField(
                "App Name",
                text: Binding(
                    get: { viewModel.project.name },
                    set: { viewModel.project.name = $0 }
                )
            )

            TextField(
                "Bundle ID",
                text: Binding(
                    get: { viewModel.project.bundleIdentifier ?? "" },
                    set: { viewModel.project.bundleIdentifier = $0.isEmpty ? nil : $0 }
                )
            )
        }
    }

    // MARK: - Layer Transform Section

    private var layerTransformSection: some View {
        Section("Foreground Geometry") {
            if let layer = viewModel.selectedLayer {
                VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                    HStack {
                        Text("Scale")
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

                    HStack(spacing: StudioMetrics.spaceSM) {
                        ForEach(StudioMetrics.scalePresets, id: \.self) { preset in
                            Button("\(Int((preset * 100).rounded()))%") {
                                viewModel.updateSelectedLayer { $0.scale = preset }
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                        Spacer()
                        Button("Reset") {
                            viewModel.resetSelectedLayerTransform()
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderless)
                    }
                }

                VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                    HStack {
                        Text("Offset X")
                        Spacer()
                        Text("\(Int(layer.offsetX.rounded())) pt")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { layer.offsetX },
                            set: { newValue in
                                viewModel.updateSelectedLayer { $0.offsetX = newValue }
                            }
                        ),
                        in: StudioMetrics.offsetRange
                    )
                }

                VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                    HStack {
                        Text("Offset Y")
                        Spacer()
                        Text("\(Int(layer.offsetY.rounded())) pt")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { layer.offsetY },
                            set: { newValue in
                                viewModel.updateSelectedLayer { $0.offsetY = newValue }
                            }
                        ),
                        in: StudioMetrics.offsetRange
                    )
                }

                VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                    HStack {
                        Text("Rotation")
                        Spacer()
                        Text("\(Int(layer.rotationDegrees.rounded()))°")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { layer.rotationDegrees },
                            set: { newValue in
                                viewModel.updateSelectedLayer { $0.rotationDegrees = newValue }
                            }
                        ),
                        in: StudioMetrics.rotationRange
                    )
                }

                VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                    HStack {
                        Text("Opacity")
                        Spacer()
                        Text("\(Int((layer.opacity * 100).rounded()))%")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { layer.opacity },
                            set: { newValue in
                                viewModel.updateSelectedLayer { $0.opacity = newValue }
                            }
                        ),
                        in: StudioMetrics.opacityRange
                    )
                }
            } else {
                Text("Select a foreground layer to edit scale, position, rotation, and opacity.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Material & Shadow Section

    private var materialSection: some View {
        Section("Depth & Liquid Glass") {
            if let layer = viewModel.selectedLayer {
                Toggle(
                    "Contact Shadow",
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
                    VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                        HStack {
                            Text("Shadow Opacity")
                            Spacer()
                            Text("\(Int((layer.contactShadow.opacity * 100).rounded()))%")
                                .font(.callout)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { layer.contactShadow.opacity },
                                set: { newValue in
                                    viewModel.updateSelectedLayer {
                                        $0.contactShadow = ShadowSpec(kind: .neutral, opacity: newValue)
                                    }
                                }
                            ),
                            in: StudioMetrics.shadowOpacityRange
                        )
                    }
                }

                Toggle(
                    "Liquid Glass Layer",
                    isOn: Binding(
                        get: { layer.glass },
                        set: { enabled in
                            viewModel.updateSelectedLayer { $0.glass = enabled }
                        }
                    )
                )

                Toggle(
                    "Specular Rim",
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
            .controlSize(.large)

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
        .padding(StudioMetrics.spaceLG)
    }
}
