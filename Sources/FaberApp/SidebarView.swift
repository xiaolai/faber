import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Left column of the permanent full-height 3-column Studio dashboard — Assets ONLY:
/// Background Presets + Texture Sampler, Foreground Layers stack, and Tray Source selector.
struct SidebarView: View {
    @Bindable var viewModel: StudioViewModel
    @State private var isDropTargeted = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: StudioMetrics.sectionSpacing) {
                backgroundSection
                foregroundLayersSection
                traySourceSection
            }
            .padding(.top, StudioMetrics.trafficLightClearance)
            .padding(.horizontal, StudioMetrics.spaceLG)
            .padding(.bottom, StudioMetrics.spaceLG)
        }
        .scrollEdgeEffectStyle(.none, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
        .background(Color(nsColor: .textBackgroundColor))
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
    }

    // MARK: - Section Header

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }

    // MARK: - Background Presets & Texture Sampler

    private var backgroundSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            sectionHeader("Background")

            VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                ForEach(MaterialPresetID.allCases, id: \.self) { preset in
                    let selected = isPresetSelected(preset)
                    Button {
                        viewModel.selectPreset(preset)
                    } label: {
                        HStack(spacing: StudioMetrics.spaceSM) {
                            presetSwatch(for: preset)
                            Text(preset.displayName)
                                .font(.callout.weight(selected ? .medium : .regular))
                                .foregroundStyle(.primary)
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.vertical, StudioMetrics.spaceXS)
                        .padding(.horizontal, StudioMetrics.spaceXS)
                        .background(
                            selected ? Color.accentColor.opacity(StudioMetrics.stagePresetSelectionOpacity) : Color.clear,
                            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            ColorPicker(
                "Custom Solid Color",
                selection: Binding(
                    get: { viewModel.customBackgroundColor },
                    set: { viewModel.applyCustomSolidColor($0) }
                ),
                supportsOpacity: false
            )
            .font(.callout)
            .padding(.top, StudioMetrics.spaceXS)

            Button {
                viewModel.isSamplingBackground = true
            } label: {
                Label(
                    viewModel.sampledTextureName.map { "Sampled: \($0)" } ?? "Sample Texture…",
                    systemImage: "eyedropper.halffull"
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.top, StudioMetrics.spaceXS)
        }
    }

    // MARK: - Foreground Layers

    private var foregroundLayersSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            sectionHeader("Foreground Layers")

            if viewModel.project.foregroundLayers.isEmpty {
                VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                    Text("No foreground layers")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Add Starter Emblem") {
                        viewModel.addStarterEmblem()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.vertical, StudioMetrics.spaceXS)
            } else {
                VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                    ForEach(viewModel.project.foregroundLayers) { layer in
                        layerRow(layer)
                    }
                }
            }

            HStack(spacing: StudioMetrics.spaceSM) {
                Button {
                    viewModel.isImportingForeground = true
                } label: {
                    Label("Import…", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    viewModel.addStarterEmblem()
                } label: {
                    Label("Emblem", systemImage: "hexagon.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.top, StudioMetrics.spaceXS)

            Label("Drop PNG or JPG to auto-cutout", systemImage: "arrow.down.doc")
                .font(.caption)
                .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
                .padding(.top, StudioMetrics.spaceXS)
        }
    }

    // MARK: - Tray Source (Zero Thumbnail Previews — Live Previews Live in Right Inspector)

    private var traySourceSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            sectionHeader("Tray Source")

            HStack(spacing: StudioMetrics.spaceSM) {
                Image(systemName: "menubar.rectangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(isCustomTraySource ? (viewModel.customTrayAssetName ?? "Custom Glyph") : "Auto from Foreground")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
            }

            HStack(spacing: StudioMetrics.spaceSM) {
                Button {
                    viewModel.isImportingCustomTray = true
                } label: {
                    Label("Custom Glyph…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if isCustomTraySource {
                    Button("Auto") {
                        viewModel.resetTrayToAutoFromForeground()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
            }
        }
    }

    private var isCustomTraySource: Bool {
        if case .customAsset = viewModel.project.trayIcon.source {
            return true
        }
        return false
    }

    private func layerRow(_ layer: ForegroundLayer) -> some View {
        let isSelected = viewModel.selectedLayerID == layer.id
        let isVisible = viewModel.isLayerVisible(layer.id)

        return HStack(spacing: StudioMetrics.spaceSM) {
            Button {
                viewModel.toggleLayerVisibility(layer.id)
            } label: {
                Image(systemName: isVisible ? "eye" : "eye.slash")
                    .foregroundStyle(isVisible ? .secondary : .tertiary)
                    .frame(width: StudioMetrics.controlIconWidth)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isVisible ? "Hide Layer" : "Show Layer")

            Group {
                if let thumb = viewModel.thumbnailImage(for: layer) {
                    Image(decorative: thumb, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: StudioMetrics.layerThumbSize, height: StudioMetrics.layerThumbSize)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM))
            .opacity(isVisible ? 1.0 : StudioMetrics.stageHiddenLayerOpacity)

            VStack(alignment: .leading, spacing: 0) {
                Text(layer.name)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .foregroundStyle(isVisible ? .primary : .secondary)
                Text("\(Int((layer.scale * 100).rounded()))% scale")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(role: .destructive) {
                viewModel.deleteLayer(layer.id)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
                    .frame(width: StudioMetrics.controlIconWidth)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove Layer")
        }
        .padding(.vertical, StudioMetrics.spaceXS)
        .padding(.horizontal, StudioMetrics.spaceXS)
        .background(
            isSelected
                ? Color.accentColor.opacity(StudioMetrics.stageSelectionFillOpacity)
                : Color.clear,
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectedLayerID = layer.id
        }
    }

    // MARK: - Helpers

    private func isPresetSelected(_ preset: MaterialPresetID) -> Bool {
        if case .proceduralMaterial(let current) = viewModel.project.background {
            return current == preset
        }
        return false
    }

    private func presetSwatch(for preset: MaterialPresetID) -> some View {
        let fallback = preset.fallbackFillColor
        let baseColor = Color(red: fallback.red, green: fallback.green, blue: fallback.blue)
        return RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
            .fill(baseColor.gradient)
            .overlay(
                RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                    .strokeBorder(.separator, lineWidth: 0.5)
            )
            .frame(width: StudioMetrics.presetSwatchSize, height: StudioMetrics.presetSwatchSize)
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        viewModel.importForeground(from: url)
                    }
                }
            }
        }
        return accepted
    }
}
