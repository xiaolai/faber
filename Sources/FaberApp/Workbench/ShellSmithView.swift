import FaberSpecRegistry
import FaberUICompiler
import SwiftUI
import UniformTypeIdentifiers

/// Shell Smith 3-column workbench mode:
/// Left: 4-archetype `faber.ui.json` IR tree & sparse fixture selector
/// Center: Compiled spike viewer + optional macOS-only `PREVIEW ONLY — NOT CERTIFIED` live layout preview
/// Right: Typed IR form with zero raw numeric fields + 7-platform target picker + `Export Spike` action
struct ShellSmithView: View {
    @Bindable var workbench: WorkbenchViewModel
    @State private var isChoosingExportFolder = false

    var body: some View {
        HStack(spacing: 0) {
            irTreeSidebar
                .frame(width: WorkbenchMetrics.sidebarWidth)
                .frame(maxHeight: .infinity)
                .clipped()

            columnSeparator

            compiledSpikeStage
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            columnSeparator

            typedIRInspector
                .frame(width: WorkbenchMetrics.inspectorWidth)
                .frame(maxHeight: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .scrollEdgeEffectStyle(.none, for: .top)
        .fileImporter(
            isPresented: $isChoosingExportFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let folder = urls.first {
                let accessed = folder.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        folder.stopAccessingSecurityScopedResource()
                    }
                }
                workbench.exportCurrentSpike(to: folder)
            }
        }
    }

    // MARK: - Left Column: 4-Archetype IR Tree & Sparse Fixture Selector

    private var irTreeSidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                archetypeSection
                irStructureSection
                sparseFixturesSection
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.top, WorkbenchMetrics.topClearance)
            .padding(.horizontal, WorkbenchMetrics.spaceLG)
            .padding(.bottom, WorkbenchMetrics.spaceLG)
        }
        .scrollEdgeEffectStyle(.none, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var archetypeSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            sectionHeader("Archetype")

            ForEach(UIArchetype.allCases) { archetype in
                let selected = workbench.selectedArchetype == archetype
                Button {
                    workbench.selectArchetype(archetype)
                } label: {
                    HStack(spacing: WorkbenchMetrics.spaceSM) {
                        Image(systemName: archetypeSymbol(archetype))
                            .font(.caption)
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                            .frame(width: WorkbenchMetrics.iconColumnWidth)
                        Text(archetype.displayName)
                            .font(.callout.weight(selected ? .medium : .regular))
                            .foregroundStyle(.primary)
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.vertical, WorkbenchMetrics.spaceXS)
                    .padding(.horizontal, WorkbenchMetrics.spaceSM)
                    .background(
                        selected ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.clear,
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var irStructureSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("IR Regions & Panes")

            ForEach(workbench.uiDocument.regions) { region in
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Image(systemName: "rectangle.split.3x1")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: WorkbenchMetrics.iconColumnWidth)
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text(region.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(WorkbenchViewModel.displayName(for: region.role))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, WorkbenchMetrics.spaceXXS)
            }
        }
    }

    private var sparseFixturesSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            sectionHeader("Sparse Fixtures (\(workbench.uiDocument.fixtures.count))")

            ForEach(workbench.uiDocument.fixtures) { cell in
                let selected = workbench.selectedFixtureID == cell.id
                Button {
                    workbench.selectedFixtureID = cell.id
                } label: {
                    HStack(spacing: WorkbenchMetrics.spaceSM) {
                        Circle()
                            .fill(cell.appearance == .dark ? Color.primary : Color.secondary)
                            .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                            Text(cell.label)
                                .font(.caption.weight(selected ? .semibold : .regular))
                                .foregroundStyle(.primary)
                            Text("\(cell.state.displayTitle) · \(cell.locale)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, WorkbenchMetrics.spaceXS)
                    .padding(.horizontal, WorkbenchMetrics.spaceSM)
                    .background(
                        selected ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.clear,
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Center Column: Compiled Spike Viewer & Optional Preview

    private var compiledSpikeStage: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceLG) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                        Text(workbench.uiDocument.app.name)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(workbench.selectedArchetype.displayName) · \(workbench.activeTargetPlatform.displayName)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    if workbench.activeTargetPlatform == .macos {
                        Toggle(isOn: $workbench.showMacOSPreview) {
                            Image(systemName: workbench.showMacOSPreview ? "eye.fill" : "eye")
                                .accessibilityLabel("Toggle Live macOS Preview")
                        }
                        .toggleStyle(.button)
                        .controlSize(.small)
                        .help("Toggle Live macOS Layout Preview (Preview Only — Not Certified)")
                    }
                }

                if workbench.activeTargetPlatform == .macos && workbench.showMacOSPreview {
                    macOSPreviewCard
                }

                compiledOutputBody
            }
            .padding(.top, WorkbenchMetrics.topClearance)
            .padding(.horizontal, WorkbenchMetrics.spaceXXL)
            .padding(.bottom, WorkbenchMetrics.spaceXXL)
        }
        .scrollEdgeEffectStyle(.none, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var macOSPreviewCard: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text("PREVIEW ONLY — NOT CERTIFIED")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Spacer()
                if let cell = workbench.selectedFixtureCell {
                    Text(cell.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.vertical, WorkbenchMetrics.spaceSM)
            .background(
                Color.orange.opacity(WorkbenchMetrics.previewBannerOpacity),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
            )

            HStack(spacing: WorkbenchMetrics.spaceSM) {
                ForEach(workbench.uiDocument.regions) { region in
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                        Text(region.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(WorkbenchViewModel.displayName(for: region.role))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: WorkbenchMetrics.spaceLG)
                        HStack(spacing: 0) {
                            Text(region.surfaceToken)
                                .font(.caption2)
                                .monospaced()
                                .foregroundStyle(.tertiary)
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(WorkbenchMetrics.spaceMD)
                    .frame(minHeight: WorkbenchMetrics.previewFrameMinHeight, alignment: .topLeading)
                    .background(
                        Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                            .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.hairlineWidth)
                    )
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
    }

    @ViewBuilder
    private var compiledOutputBody: some View {
        switch workbench.compiledResult {
        case .emitted(let spike):
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
                HStack {
                    sectionHeader("Emitted Spike Files (\(spike.files.count))")
                    Spacer()
                    Text("SHA \(String(spike.lockfile.uiIRSHA256.prefix(WorkbenchMetrics.shaPrefixLength)))")
                        .font(.caption2)
                        .monospaced()
                        .foregroundStyle(.secondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: WorkbenchMetrics.spaceXS) {
                        ForEach(spike.files, id: \.relativePath) { file in
                            let selected = workbench.selectedCompiledFile?.relativePath == file.relativePath
                            Button {
                                workbench.selectedCompiledFilePath = file.relativePath
                            } label: {
                                Text(file.relativePath)
                                    .font(.caption2.weight(selected ? .semibold : .regular))
                                    .monospaced()
                                    .foregroundStyle(selected ? Color.accentColor : .primary)
                                    .padding(.horizontal, WorkbenchMetrics.spaceSM)
                                    .padding(.vertical, WorkbenchMetrics.spaceXS)
                                    .background(
                                        selected
                                            ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity)
                                            : Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let file = workbench.selectedCompiledFile {
                    ScrollView([.vertical, .horizontal], showsIndicators: true) {
                        Text(file.content)
                            .font(.caption)
                            .monospaced()
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(WorkbenchMetrics.spaceMD)
                    }
                    .defaultScrollAnchor(.topLeading)
                    .frame(minHeight: WorkbenchMetrics.codeViewerMinHeight)
                    .background(
                        Color.primary.opacity(WorkbenchMetrics.codeBlockFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                            .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.hairlineWidth)
                    )
                }
            }

        case .unsupported(_, _, let reason):
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                    Label("Unsupported Platform Combination", systemImage: "nosign")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(WorkbenchMetrics.spaceLG)
            .background(
                Color.orange.opacity(WorkbenchMetrics.warningFillOpacity),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
            )

        case nil:
            Text(workbench.shellError ?? "Select a platform target to compile the native spike.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Right Column: Typed IR Form (Zero Raw Numerics) + 7-Platform Target Picker

    private var typedIRInspector: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                    appIdentitySection
                    targetPlatformSection
                    foldablePolicySection
                }
                .padding(.top, WorkbenchMetrics.inspectorTopPadding)
                .padding(.horizontal, WorkbenchMetrics.spaceLG)
                .padding(.bottom, WorkbenchMetrics.spaceLG)
            }
            .controlSize(.small)
            .scrollEdgeEffectStyle(.none, for: .top)
            .scrollEdgeEffectStyle(.none, for: .bottom)

            exportFooter
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var appIdentitySection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("Spike Metadata")

            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                Text("App Name")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("App Name", text: Binding(
                    get: { workbench.appName },
                    set: { workbench.updateAppMetadata(name: $0) }
                ))
                .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                Text("Bundle Identifier")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Bundle Identifier", text: Binding(
                    get: { workbench.bundleId },
                    set: { workbench.updateAppMetadata(bundleId: $0) }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    private var targetPlatformSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("Active Target (7 Platforms)")

            Picker("Active Target", selection: Binding(
                get: { workbench.activeTargetPlatform },
                set: { workbench.selectActiveTarget($0) }
            )) {
                ForEach(PlatformID.allCases) { platform in
                    Text(platform.displayName).tag(platform)
                }
            }
            .labelsHidden()

            sectionHeader("Declared IR Targets")
            ForEach(PlatformID.allCases) { platform in
                let isEnabled = workbench.selectedTargets.contains(platform)
                Toggle(platform.displayName, isOn: Binding(
                    get: { isEnabled },
                    set: { _ in workbench.toggleTarget(platform) }
                ))
                .disabled(workbench.selectedArchetype == .utilityMenuBar && platform != .macos)
            }
        }
    }

    private var foldablePolicySection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("Foldable Posture Policy")

            posturePicker("Cover Screen", selection: Binding(
                get: { workbench.coverPosture },
                set: { workbench.updateFoldablePolicy(cover: $0) }
            ))
            posturePicker("Unfolded", selection: Binding(
                get: { workbench.unfoldedPosture },
                set: { workbench.updateFoldablePolicy(unfolded: $0) }
            ))
            posturePicker("Tabletop", selection: Binding(
                get: { workbench.tabletopPosture },
                set: { workbench.updateFoldablePolicy(tabletop: $0) }
            ))
            posturePicker("Dual Screen", selection: Binding(
                get: { workbench.dualScreenPosture },
                set: { workbench.updateFoldablePolicy(dualScreen: $0) }
            ))
        }
    }

    private func posturePicker(_ label: String, selection: Binding<FoldablePaneStrategy>) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker(label, selection: selection) {
                ForEach(FoldablePaneStrategy.allCases, id: \.self) { strategy in
                    Text(WorkbenchViewModel.displayName(for: strategy)).tag(strategy)
                }
            }
            .labelsHidden()
        }
    }

    private var exportFooter: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            if let message = workbench.lastSpikeExportMessage {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(WorkbenchMetrics.compactLineLimit)
            }

            Button {
                isChoosingExportFolder = true
            } label: {
                Label("Export Spike…", systemImage: "shippingbox")
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(workbench.compiledResult?.emittedSpike == nil)
        }
        .padding(WorkbenchMetrics.spaceLG)
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }

    private func archetypeSymbol(_ archetype: UIArchetype) -> String {
        switch archetype {
        case .studioThreePane: "sidebar.squares.left"
        case .listDetail: "rectangle.split.2x1"
        case .settingsGrouped: "gearshape"
        case .utilityMenuBar: "menubar.rectangle"
        }
    }

    private var columnSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(WorkbenchMetrics.columnSeparatorOpacity))
            .frame(width: 1)
            .ignoresSafeArea(.container, edges: .top)
    }
}
