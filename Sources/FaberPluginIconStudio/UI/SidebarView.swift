import FaberIconCore
import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Left column of the permanent full-height 3-column Studio dashboard — Assets ONLY:
/// Compact Background Fill Studio (Solid | Gradient | Texture), Foreground Layers stack, and Tray Source selector.
struct SidebarView: View {
    @Bindable var viewModel: StudioViewModel
    @Environment(\.undoManager) private var undoManager
    @State private var isDropTargeted = false
    @State private var draggedLayerID: UUID?
    @State private var layerDropInsertionIndex: Int?
    @State private var rowHeights: [UUID: CGFloat] = [:]

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: StudioMetrics.sectionSpacing) {
                if !viewModel.discoveredProjectIcons.isEmpty {
                    projectIconsSection
                }
                backgroundSection
                foregroundLayersSection
                traySourceSection
            }
            .frame(minWidth: StudioMetrics.sidebarColumnFlexibleMinWidth, maxWidth: .infinity, alignment: .leading)
            .padding(.top, StudioMetrics.inspectorTopPadding)
            .padding(.horizontal, StudioMetrics.spaceLG)
            .padding(.bottom, StudioMetrics.spaceLG)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            draggedLayerID = nil
            layerDropInsertionIndex = nil
            return handleDroppedProviders(providers)
        }
        .onAppear {
            viewModel.activeUndoManager = undoManager
        }
        .onChange(of: undoManager) { _, newValue in
            viewModel.activeUndoManager = newValue
        }
        .onDisappear {
            draggedLayerID = nil
            layerDropInsertionIndex = nil
        }
    }

    // MARK: - Section Header

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }

    // MARK: - Discovered Project Icons (Multi-Platform Repo Assets)

    private var projectIconsSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            HStack(spacing: StudioMetrics.spaceXS) {
                sectionHeader("Project Icons (\(viewModel.discoveredProjectIcons.count))")
                Spacer(minLength: 0)
                Button {
                    _ = viewModel.addAllDiscoveredProjectIconsToCompare()
                    viewModel.contextMode = .compare
                } label: {
                    Image(systemName: "square.grid.2x2")
                        .frame(width: StudioMetrics.controlIconWidth)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Compare All Project Icons")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Compare All \(viewModel.discoveredProjectIcons.count) Project Icons Side-by-Side (⌘9)")
                if let repoURL = viewModel.linkedProjectURL {
                    Button {
                        viewModel.importDiscoveredIcons(from: repoURL)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: StudioMetrics.controlIconWidth)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Rescan Project Icons")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Rescan Project Repository for Icon Assets")
                }
            }

            VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                ForEach(viewModel.discoveredProjectIcons) { icon in
                    discoveredProjectIconRow(icon)
                }
            }
        }
    }

    private func discoveredProjectIconRow(_ icon: DiscoveredProjectIcon) -> some View {
        let isActive = icon.isTray
            ? (viewModel.activeTrayProjectIconID == icon.id)
            : (viewModel.activeProjectIconID == icon.id)

        return Button {
            viewModel.selectDiscoveredProjectIcon(icon)
        } label: {
            HStack(spacing: StudioMetrics.spaceSM) {
                Image(systemName: icon.platform.systemImage)
                    .font(.caption)
                    .foregroundStyle(isActive ? Color.accentColor : .secondary)
                    .frame(width: StudioMetrics.controlIconWidth)

                VStack(alignment: .leading, spacing: StudioMetrics.spaceXXS) {
                    Text(icon.displayName)
                        .font(.callout.weight(isActive ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(icon.platform.displayName) · \(icon.detailSubtitle)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: StudioMetrics.spaceXS)

                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, StudioMetrics.spaceSM)
            .padding(.vertical, StudioMetrics.spaceXS)
            .background(
                isActive ? Color.accentColor.opacity(0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(icon.relativePath)
    }

    // MARK: - Composable Background Fill Studio (Solid | Gradient | Image + Orthogonal Texture)

    private var backgroundSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            sectionHeader("Background")

            Picker(
                "Background Fill",
                selection: Binding(
                    get: { viewModel.backgroundFillMode },
                    set: { viewModel.setBackgroundFillMode($0, undoManager: undoManager) }
                )
            ) {
                ForEach(BackgroundFillMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            switch viewModel.backgroundFillMode {
            case .solid:
                solidFillControls
            case .gradient:
                gradientFillControls
            case .image:
                imageFillControls
            }

            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: StudioMetrics.separatorHairlineHeight)

            textureOverlayControls
        }
    }

    private var solidFillControls: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: StudioMetrics.spaceSMTight),
                    count: StudioMetrics.fillSwatchGridColumns
                ),
                spacing: StudioMetrics.spaceSMTight
            ) {
                ForEach(BackgroundFillPalette.solidSwatches) { swatch in
                    let selected = isSolidSwatchSelected(swatch)
                    Button {
                        viewModel.selectSolidSwatch(swatch, undoManager: undoManager)
                    } label: {
                        RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                            .fill(swatch.color)
                            .overlay(
                                RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                                    .strokeBorder(
                                        Color.primary.opacity(StudioMetrics.fillSwatchStrokeOpacity),
                                        lineWidth: StudioMetrics.fillSwatchInnerBorderWidth
                                    )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                                    .inset(by: StudioMetrics.fillSwatchSelectionRingInset)
                                    .stroke(
                                        selected ? Color.accentColor : Color.clear,
                                        lineWidth: StudioMetrics.fillSwatchSelectionRingWidth
                                    )
                            )
                            .frame(height: StudioMetrics.fillSwatchHeight)
                            .contentShape(Rectangle())
                            .accessibilityLabel(swatch.name)
                    }
                    .buttonStyle(.plain)
                    .help(swatch.name)
                }
            }

            ColorPicker(
                "Custom Color",
                selection: Binding(
                    get: { viewModel.customBackgroundColor },
                    set: { viewModel.applyCustomSolidColor($0, undoManager: undoManager) }
                ),
                supportsOpacity: false
            )
            .font(.callout)
        }
    }

    private var gradientFillControls: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: StudioMetrics.spaceSMTight),
                    count: StudioMetrics.fillSwatchGridColumns
                ),
                spacing: StudioMetrics.spaceSMTight
            ) {
                ForEach(BackgroundFillPalette.gradientSwatches) { swatch in
                    let selected = isGradientSwatchSelected(swatch)
                    Button {
                        viewModel.selectGradientSwatch(swatch, undoManager: undoManager)
                    } label: {
                        gradientSwatchFill(for: swatch)
                            .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.radiusSM))
                            .overlay(
                                RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                                    .strokeBorder(
                                        Color.primary.opacity(StudioMetrics.fillSwatchStrokeOpacity),
                                        lineWidth: StudioMetrics.fillSwatchInnerBorderWidth
                                    )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                                    .inset(by: StudioMetrics.fillSwatchSelectionRingInset)
                                    .stroke(
                                        selected ? Color.accentColor : Color.clear,
                                        lineWidth: StudioMetrics.fillSwatchSelectionRingWidth
                                    )
                            )
                            .frame(height: StudioMetrics.fillSwatchHeight)
                            .contentShape(Rectangle())
                            .accessibilityLabel(swatch.name)
                    }
                    .buttonStyle(.plain)
                    .help(swatch.name)
                }
            }

            HStack(spacing: StudioMetrics.spaceSM) {
                ColorPicker(
                    "Start",
                    selection: Binding(
                        get: { viewModel.gradientStartColor },
                        set: { viewModel.applyCustomGradient(startColor: $0, undoManager: undoManager) }
                    ),
                    supportsOpacity: false
                )
                .font(.caption)

                Spacer(minLength: StudioMetrics.spaceXS)

                ColorPicker(
                    "End",
                    selection: Binding(
                        get: { viewModel.gradientEndColor },
                        set: { viewModel.applyCustomGradient(endColor: $0, undoManager: undoManager) }
                    ),
                    supportsOpacity: false
                )
                .font(.caption)
            }

            Picker(
                "Gradient Direction",
                selection: Binding(
                    get: { viewModel.gradientDirection },
                    set: { viewModel.applyCustomGradient(direction: $0, undoManager: undoManager) }
                )
            ) {
                ForEach(GradientDirectionPreset.allCases) { direction in
                    Label(direction.displayName, systemImage: direction.symbolName)
                        .help(direction.tooltip)
                        .tag(direction)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
        }
    }

    private var imageFillControls: some View {
        HStack(spacing: StudioMetrics.spaceSM) {
            if let sampledName = viewModel.sampledTextureName {
                Label(sampledName, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Custom Image")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button {
                viewModel.isSamplingBackground = true
            } label: {
                Image(systemName: "eyedropper.halffull")
                    .frame(width: StudioMetrics.controlIconWidth)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Import or Sample Background Image")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(
                viewModel.sampledTextureName.map { "Sampled Image: \($0) — Click to resample (⇧⌘B)" }
                    ?? "Import / Sample Full-Bleed Background from Image… (⇧⌘B)"
            )
        }
    }

    private var textureOverlayControls: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            HStack(spacing: StudioMetrics.spaceSM) {
                Text("Texture")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)

                Spacer(minLength: 0)

                Toggle(
                    "Texture",
                    isOn: Binding(
                        get: { viewModel.isTextureEnabled },
                        set: { viewModel.setTextureEnabled($0, undoManager: undoManager) }
                    )
                )
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("Enable Background Texture")
            }

            if viewModel.isTextureEnabled {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: StudioMetrics.spaceSMTight),
                        count: StudioMetrics.fillTextureGridColumns
                    ),
                    spacing: StudioMetrics.spaceSMTight
                ) {
                    ForEach(BackgroundFillPalette.textureOverlaySwatches) { texture in
                        let selected = viewModel.activeTextureKind == texture.id
                        Button {
                            viewModel.selectTextureKind(texture.id, undoManager: undoManager)
                        } label: {
                            VStack(spacing: StudioMetrics.spaceXS) {
                                RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                                    .fill(
                                        LinearGradient(
                                            colors: [texture.topColor, texture.bottomColor],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                                            .strokeBorder(
                                                Color.primary.opacity(StudioMetrics.fillSwatchStrokeOpacity),
                                                lineWidth: StudioMetrics.fillSwatchInnerBorderWidth
                                            )
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                                            .inset(by: StudioMetrics.fillSwatchSelectionRingInset)
                                            .stroke(
                                                selected ? Color.accentColor : Color.clear,
                                                lineWidth: StudioMetrics.fillSwatchSelectionRingWidth
                                            )
                                    )
                                    .frame(height: StudioMetrics.fillTextureSwatchHeight)

                                Text(texture.shortLabel)
                                    .font(.caption2.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? .primary : .secondary)
                                    .lineLimit(1)
                            }
                            .contentShape(Rectangle())
                            .accessibilityLabel(texture.id.displayName)
                        }
                        .buttonStyle(.plain)
                        .help(texture.tooltip)
                    }
                }

                HStack(spacing: StudioMetrics.spaceSM) {
                    Text("Intensity")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Slider(
                        value: Binding(
                            get: { viewModel.activeTextureIntensity },
                            set: { viewModel.setTextureIntensity($0, undoManager: undoManager) }
                        ),
                        in: StudioMetrics.opacityRange
                    )
                    .controlSize(.small)
                    .accessibilityLabel("Texture Intensity")

                    Text(viewModel.activeTextureIntensity.formatted(.percent.precision(.fractionLength(0))))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: StudioMetrics.texturePercentageMinWidth, alignment: .trailing)
                }

                HStack(spacing: StudioMetrics.spaceSM) {
                    if let overlayName = viewModel.activeCustomOverlayLabel {
                        Label(overlayName, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("Custom Overlay")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)

                    Button {
                        viewModel.isImportingTextureOverlay = true
                    } label: {
                        Image(systemName: "photo.badge.plus")
                            .frame(width: StudioMetrics.controlIconWidth)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Import Custom Texture Overlay")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Import custom texture overlay image blended with soft-light")
                }
            }
        }
    }

    // MARK: - Foreground Layers

    private var foregroundLayersSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            HStack(spacing: StudioMetrics.spaceXS) {
                sectionHeader("Foreground Layers")
                Spacer(minLength: 0)

                Button {
                    viewModel.isImportingForeground = true
                } label: {
                    Image(systemName: "plus")
                        .frame(width: StudioMetrics.controlIconWidth)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Import Foreground Image")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Import Foreground PNG or JPG… (⌘I)")

                Button {
                    viewModel.addStarterEmblem()
                } label: {
                    Image(systemName: "hexagon.fill")
                        .frame(width: StudioMetrics.controlIconWidth)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Add Starter Faber Emblem")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Add Starter Faber Emblem")
            }

            if viewModel.project.foregroundLayers.isEmpty {
                VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                    Text("No foreground layers")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, StudioMetrics.spaceXS)
            } else {
                let layers = viewModel.project.foregroundLayers
                VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                    ForEach(Array(layers.enumerated()), id: \.element.id) { index, layer in
                        VStack(alignment: .leading, spacing: 0) {
                            if layerDropInsertionIndex == index {
                                layerDropIndicator
                            }
                            layerRow(layer, index: index, totalCount: layers.count)
                        }
                    }
                    if layerDropInsertionIndex == layers.count {
                        layerDropIndicator
                    }
                }
                if layers.count > 1 {
                    Text("Drag grip to reorder (top = frontmost)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Label("Drop PNG or JPG to auto-cutout", systemImage: "arrow.down.doc")
                .font(.caption)
                .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
                .padding(.top, StudioMetrics.spaceXS)
        }
    }

    // MARK: - Tray Source (Zero Thumbnail Previews — Live Previews Live in Right Inspector)

    private var traySourceSection: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            HStack(spacing: StudioMetrics.spaceXS) {
                sectionHeader("Tray Source")
                Spacer(minLength: 0)

                if isCustomTraySource {
                    Button {
                        viewModel.resetTrayToAutoFromForeground()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .frame(width: StudioMetrics.controlIconWidth)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Reset Tray Source to Auto")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Reset Tray Icon to Auto from Foreground")
                }

                Button {
                    viewModel.isImportingCustomTray = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .frame(width: StudioMetrics.controlIconWidth)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Import Custom Tray Glyph")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Import Custom Menu-Bar / Tray Glyph…")
            }

            HStack(spacing: StudioMetrics.spaceSM) {
                Image(systemName: "menubar.rectangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(isCustomTraySource ? (viewModel.customTrayAssetName ?? "Custom Glyph") : "Auto from Foreground")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
            }
        }
    }

    private var isCustomTraySource: Bool {
        if case .customAsset = viewModel.project.trayIcon.source {
            return true
        }
        return false
    }

    private var layerDropIndicator: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(Color.accentColor)
                .frame(
                    width: StudioMetrics.layerDropIndicatorDotSize,
                    height: StudioMetrics.layerDropIndicatorDotSize
                )
            Rectangle()
                .fill(Color.accentColor)
                .frame(height: StudioMetrics.layerDropIndicatorHeight)
        }
        .padding(.vertical, StudioMetrics.spaceXXS)
        .accessibilityHidden(true)
    }

    private func layerRow(_ layer: ForegroundLayer, index: Int, totalCount: Int) -> some View {
        let isSelected = viewModel.selectedLayerID == layer.id
        let isVisible = viewModel.isLayerVisible(layer.id)
        let isDragging = draggedLayerID == layer.id
        let canMoveUp = index > 0
        let canMoveDown = index < totalCount - 1

        return HStack(spacing: StudioMetrics.spaceSM) {
            if totalCount > 1 {
                Image(systemName: "line.3.horizontal")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(width: StudioMetrics.layerDragHandleWidth)
                    .contentShape(Rectangle())
                    .help("Drag to reorder layer (top = frontmost)")
                    .accessibilityLabel("Reorder \(layer.name)")
            }

            Button {
                viewModel.toggleLayerVisibility(layer.id)
            } label: {
                Image(systemName: isVisible ? "eye" : "eye.slash")
                    .foregroundStyle(isVisible ? .secondary : .tertiary)
                    .frame(width: StudioMetrics.controlIconWidth)
                    .contentShape(Rectangle())
                    .accessibilityLabel(isVisible ? "Hide Layer" : "Show Layer")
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

            VStack(alignment: .leading, spacing: StudioMetrics.spaceXXS) {
                Text(layer.name)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isVisible ? .primary : .secondary)
                Text("\(Int((layer.scale * 100).rounded()))% scale")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .layoutPriority(1)

            Spacer(minLength: StudioMetrics.spaceXS)

            if totalCount > 1 && isSelected {
                HStack(spacing: StudioMetrics.spaceXXS) {
                    Button {
                        viewModel.moveLayer(id: layer.id, by: -1, undoManager: undoManager)
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(canMoveUp ? .secondary : .quaternary)
                            .frame(width: StudioMetrics.layerDragHandleWidth)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Move \(layer.name) Up")
                    }
                    .buttonStyle(.plain)
                    .disabled(!canMoveUp)
                    .help("Move Layer Up / Bring Forward (⌥⌘↑)")

                    Button {
                        viewModel.moveLayer(id: layer.id, by: 1, undoManager: undoManager)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(canMoveDown ? .secondary : .quaternary)
                            .frame(width: StudioMetrics.layerDragHandleWidth)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Move \(layer.name) Down")
                    }
                    .buttonStyle(.plain)
                    .disabled(!canMoveDown)
                    .help("Move Layer Down / Send Backward (⌥⌘↓)")
                }
            }

            Button(role: .destructive) {
                viewModel.deleteLayer(layer.id)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
                    .frame(width: StudioMetrics.controlIconWidth)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Remove Layer")
            }
            .buttonStyle(.plain)
            .help("Remove Layer")
        }
        .padding(.vertical, StudioMetrics.spaceSMTight)
        .padding(.horizontal, StudioMetrics.spaceSM)
        .background(
            isSelected
                ? Color.accentColor.opacity(StudioMetrics.stageSelectionFillOpacity)
                : Color.clear,
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
        )
        .opacity(isDragging ? StudioMetrics.layerDragOpacity : 1.0)
        .contentShape(Rectangle())
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { rowHeights[layer.id] = geo.size.height }
                    .onChange(of: geo.size.height) { _, newHeight in
                        rowHeights[layer.id] = newHeight
                    }
            }
        )
        .onTapGesture {
            draggedLayerID = nil
            layerDropInsertionIndex = nil
            viewModel.selectedLayerID = layer.id
        }
        .onHover { hovering in
            if !hovering && layerDropInsertionIndex == nil && draggedLayerID == layer.id {
                draggedLayerID = nil
            }
        }
        .onDrag {
            draggedLayerID = layer.id
            viewModel.selectedLayerID = layer.id
            return NSItemProvider(object: "faber-layer:\(layer.id.uuidString)" as NSString)
        }
        .onDrop(
            of: [.plainText],
            delegate: LayerRowDropDelegate(
                rowIndex: index,
                rowHeight: rowHeights[layer.id] ?? 40,
                draggedLayerID: $draggedLayerID,
                dropInsertionIndex: $layerDropInsertionIndex,
                onPerformMove: { sourceID, destination in
                    viewModel.moveLayer(id: sourceID, toDestination: destination, undoManager: undoManager)
                }
            )
        )
        .contextMenu {
            if totalCount > 1 {
                Button("Move Up (Bring Forward)") {
                    viewModel.moveLayer(id: layer.id, by: -1, undoManager: undoManager)
                }
                .disabled(!canMoveUp)

                Button("Move Down (Send Backward)") {
                    viewModel.moveLayer(id: layer.id, by: 1, undoManager: undoManager)
                }
                .disabled(!canMoveDown)

                Button("Bring to Front") {
                    viewModel.bringLayerToFront(layer.id, undoManager: undoManager)
                }
                .disabled(!canMoveUp)

                Button("Send to Back") {
                    viewModel.sendLayerToBack(layer.id, undoManager: undoManager)
                }
                .disabled(!canMoveDown)

                Divider()
            }

            Button(isVisible ? "Hide Layer" : "Show Layer") {
                viewModel.toggleLayerVisibility(layer.id)
            }

            Button("Remove Layer", role: .destructive) {
                viewModel.deleteLayer(layer.id)
            }
        }
    }

    // MARK: - Helpers

    private func isSolidSwatchSelected(_ swatch: SolidSwatchPreset) -> Bool {
        if case .solid(let current) = viewModel.project.background {
            return BackgroundFillPalette.colorsApproximatelyEqual(current, swatch.srgb)
        }
        return false
    }

    private func isGradientSwatchSelected(_ swatch: GradientSwatchPreset) -> Bool {
        if case .gradient(let current) = viewModel.project.background {
            return BackgroundFillPalette.gradientsApproximatelyEqual(current, swatch.spec)
        }
        return false
    }

    @ViewBuilder
    private func gradientSwatchFill(for swatch: GradientSwatchPreset) -> some View {
        switch swatch.direction {
        case .topToBottom:
            LinearGradient(
                colors: [swatch.startColor, swatch.endColor],
                startPoint: .top,
                endPoint: .bottom
            )
        case .diagonal:
            LinearGradient(
                colors: [swatch.startColor, swatch.endColor],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .radial:
            RadialGradient(
                colors: [swatch.startColor, swatch.endColor],
                center: .center,
                startRadius: 0,
                endRadius: StudioMetrics.fillSwatchHeight
            )
        }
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

/// Drop delegate powering live insertion-bar feedback and deterministic layer reordering in `SidebarView`.
struct LayerRowDropDelegate: DropDelegate {
    let rowIndex: Int
    let rowHeight: CGFloat
    @Binding var draggedLayerID: UUID?
    @Binding var dropInsertionIndex: Int?
    let onPerformMove: @MainActor (UUID, Int) -> Void

    nonisolated static let dragPayloadPrefix = "faber-layer:"

    nonisolated static func parseLayerID(from payload: String) -> UUID? {
        guard payload.hasPrefix(dragPayloadPrefix) else { return nil }
        let raw = String(payload.dropFirst(dragPayloadPrefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return UUID(uuidString: raw)
    }

    nonisolated static func insertionIndex(rowIndex: Int, locationY: CGFloat, rowHeight: CGFloat) -> Int {
        let midpoint = max(rowHeight, 1) * 0.5
        return locationY < midpoint ? rowIndex : rowIndex + 1
    }

    func validateDrop(info: DropInfo) -> Bool {
        draggedLayerID != nil && info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        guard draggedLayerID != nil else { return }
        dropInsertionIndex = Self.insertionIndex(
            rowIndex: rowIndex,
            locationY: info.location.y,
            rowHeight: rowHeight
        )
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard draggedLayerID != nil, info.hasItemsConforming(to: [.plainText]) else {
            return DropProposal(operation: .forbidden)
        }
        dropInsertionIndex = Self.insertionIndex(
            rowIndex: rowIndex,
            locationY: info.location.y,
            rowHeight: rowHeight
        )
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropInsertionIndex == rowIndex || dropInsertionIndex == rowIndex + 1 {
            dropInsertionIndex = nil
        }
    }

    @discardableResult
    @MainActor
    static func dispatchMove(
        payload: String,
        expectedID: UUID?,
        target: Int,
        onPerformMove: @MainActor (UUID, Int) -> Void
    ) -> Bool {
        guard let parsedID = parseLayerID(from: payload),
              expectedID == nil || expectedID == parsedID else {
            return false
        }
        onPerformMove(parsedID, target)
        return true
    }

    func performDrop(info: DropInfo) -> Bool {
        let expectedID = draggedLayerID
        let target = Self.insertionIndex(
            rowIndex: rowIndex,
            locationY: info.location.y,
            rowHeight: rowHeight
        )
        dropInsertionIndex = nil
        draggedLayerID = nil

        let providers = info.itemProviders(for: [.plainText])
        guard let provider = providers.first else {
            return false
        }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let raw = object as? String else { return }
            Task { @MainActor in
                _ = Self.dispatchMove(
                    payload: raw,
                    expectedID: expectedID,
                    target: target,
                    onPerformMove: onPerformMove
                )
            }
        }
        return true
    }
}
