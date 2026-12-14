import IconSmithCore
import SwiftUI
import UniformTypeIdentifiers

/// Left column of the 3-column NavigationSplitView:
/// Appearance switcher, Background Presets + Texture Sampler, and Foreground Layers stack.
struct SidebarView: View {
    @Bindable var viewModel: StudioViewModel
    @State private var isDropTargeted = false

    var body: some View {
        List {
            appearanceSection
            backgroundSection
            foregroundLayersSection
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(
            min: StudioMetrics.sidebarMinWidth,
            ideal: StudioMetrics.sidebarIdealWidth,
            max: StudioMetrics.sidebarMaxWidth
        )
    }

    // MARK: - Appearance Switcher

    private var appearanceSection: some View {
        Section("Appearance") {
            Picker("Appearance", selection: $viewModel.selectedAppearance) {
                ForEach(IconAppearance.allCases, id: \.self) { appearance in
                    Text(appearance.displayName)
                        .tag(appearance)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    // MARK: - Background Presets & Texture Sampler

    private var backgroundSection: some View {
        Section("Background") {
            ForEach(MaterialPresetID.allCases, id: \.self) { preset in
                Button {
                    viewModel.selectPreset(preset)
                } label: {
                    HStack(spacing: StudioMetrics.spaceMD) {
                        presetSwatch(for: preset)
                        Text(preset.displayName)
                            .foregroundStyle(.primary)
                        Spacer()
                        if isPresetSelected(preset) {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            ColorPicker(
                "Custom Solid Color",
                selection: Binding(
                    get: { viewModel.customBackgroundColor },
                    set: { viewModel.applyCustomSolidColor($0) }
                ),
                supportsOpacity: false
            )

            Button {
                viewModel.isSamplingBackground = true
            } label: {
                Label(
                    viewModel.sampledTextureName.map { "Sampled: \($0)" } ?? "Sample Texture from Image…",
                    systemImage: "eyedropper.halffull"
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
        }
    }

    // MARK: - Foreground Layers

    private var foregroundLayersSection: some View {
        Section {
            if viewModel.project.foregroundLayers.isEmpty {
                VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                    Text("No foreground layers")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Add Starter Emblem") {
                        viewModel.addStarterEmblem()
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, StudioMetrics.spaceXS)
            } else {
                ForEach(viewModel.project.foregroundLayers) { layer in
                    layerRow(layer)
                }
                .onMove { source, destination in
                    viewModel.moveLayers(from: source, to: destination)
                }
            }

            HStack(spacing: StudioMetrics.spaceSM) {
                Button {
                    viewModel.isImportingForeground = true
                } label: {
                    Label("Import…", systemImage: "plus")
                }
                .controlSize(.small)

                Button {
                    viewModel.addStarterEmblem()
                } label: {
                    Label("Emblem", systemImage: "hexagon.fill")
                }
                .controlSize(.small)
            }
            .padding(.top, StudioMetrics.spaceXS)

            dropTargetCard
        } header: {
            Text("Foreground Layers")
        }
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
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM))
            .opacity(isVisible ? 1.0 : 0.4)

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
                ? Color.accentColor.opacity(0.14)
                : Color.clear,
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectedLayerID = layer.id
        }
    }

    private var dropTargetCard: some View {
        VStack(spacing: StudioMetrics.spaceXS) {
            Image(systemName: "arrow.down.doc")
                .font(.callout)
                .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
            Text("Drop PNG / JPG for Vision Cutout")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: StudioMetrics.dropZoneMinHeight)
        .padding(StudioMetrics.spaceSM)
        .background(
            RoundedRectangle(cornerRadius: StudioMetrics.radiusMD)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                    style: StrokeStyle(
                        lineWidth: isDropTargeted ? 2 : 1,
                        dash: [StudioMetrics.keylineDashLength, StudioMetrics.keylineDashGap]
                    )
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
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
                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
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
