#if !FABER_APP_STORE
import FaberProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Primary Operate Workbench Window (`WindowGroup("Faber")`):
/// Pure declarative SwiftUI `NavigationSplitView` + unified `.toolbar` + `.inspector(isPresented:)`
/// with floating Liquid Glass stage controls, zero second toolbar row, and single-path daemon media stream.
struct FaberWorkbenchView: View {
    @Bindable var viewModel: WorkbenchViewModel
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        FaberSplitWorkspaceShell(
            leftSidebarVisible: $leftSidebarVisible,
            isInspectorPresented: $isInspectorPresented,
            sidebarMinWidth: WorkbenchMetrics.sidebarMinWidth,
            sidebarIdealWidth: WorkbenchMetrics.sidebarWidth,
            sidebarMaxWidth: WorkbenchMetrics.sidebarMaxWidth,
            inspectorMinWidth: WorkbenchMetrics.inspectorMinWidth,
            inspectorIdealWidth: WorkbenchMetrics.inspectorWidth,
            inspectorMaxWidth: WorkbenchMetrics.inspectorMaxWidth
        ) {
            workbenchSidebar
        } detail: {
            workbenchCenterStage
        } inspector: {
            HIGInspectorCard(viewModel: viewModel)
        }
        .transaction { $0.animation = nil }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Stage Lens", selection: Binding(
                    get: { viewModel.activeLens },
                    set: { viewModel.selectLens($0) }
                )) {
                    ForEach(WorkbenchLens.allCases) { lens in
                        Label(lens.displayName, systemImage: lens.symbolName)
                            .accessibilityLabel(lens.displayName)
                            .tag(lens)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.regular)
            }

            ToolbarItemGroup(placement: .automatic) {
                Picker("Scale Mode", selection: $viewModel.scaleMode) {
                    ForEach(StageScaleMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)

                Button {
                    openWindow(id: "icon-studio")
                } label: {
                    Label("Icon Studio", systemImage: "app.dashed")
                }
                .help("Open Icon Studio (⇧⌘I)")

                Button {
                    openWindow(id: "hig-atlas")
                } label: {
                    Label("HIG Atlas", systemImage: "book.closed")
                }
                .help("Open HIG Pattern Atlas (⇧⌘H)")
            }
        }
        .fileImporter(
            isPresented: $viewModel.isShowingProjectImporter,
            allowedContentTypes: [.folder, .yaml, .json],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed { url.stopAccessingSecurityScopedResource() }
                }
                viewModel.loadProject(at: url)
            }
        }
        .task {
            await viewModel.connectAndSyncWithDaemon()
        }
        .onKeyPress { press in
            handleStageKeyPress(press)
        }
    }

    // MARK: - Left Sidebar (Project, Device Class, Human Route Titles, Declared Scenarios, Open Pins)

    private var workbenchSidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                projectHeaderSection
                deviceClassFilterSection
                screensSection
                declaredScenariosSection
                openPinsSection
            }
            .padding(.top, WorkbenchMetrics.spaceMD)
            .padding(.horizontal, WorkbenchMetrics.spaceLG)
            .padding(.bottom, WorkbenchMetrics.spaceXL)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
    }

    private var projectHeaderSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                    Text(viewModel.projectDisplayName)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: WorkbenchMetrics.spaceXS) {
                        Circle()
                            .fill(viewModel.daemonConnected ? Color.green : Color.orange)
                            .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                        Text(viewModel.daemonConnected ? "Daemon Connected" : "Daemon Offline")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            Button {
                viewModel.isShowingProjectImporter = true
            } label: {
                Label("Open Project…", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let err = viewModel.projectLoadError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(
            Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
        )
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        }
    }

    private var deviceClassFilterSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            sectionHeader("Device Class")
            Picker("Device Class", selection: Binding(
                get: { viewModel.selectedDeviceClass },
                set: { viewModel.selectDeviceClass($0) }
            )) {
                ForEach(WorkbenchDeviceClass.allCases) { devClass in
                    Text(devClass.displayName).tag(devClass)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
        }
    }

    private var screensSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            sectionHeader("Screens (\(viewModel.orderedRouteIDs.count))")
            ForEach(viewModel.orderedRouteIDs, id: \.self) { routeId in
                let isSelected = viewModel.selectedScreenId == routeId
                Button {
                    viewModel.selectedScreenId = routeId
                    Task { await viewModel.applyScenarioToScope() }
                } label: {
                    HStack(spacing: WorkbenchMetrics.spaceSM) {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.caption)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        Text(viewModel.screenDisplayTitle(for: routeId))
                            .font(.callout.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, WorkbenchMetrics.spaceSM)
                    .padding(.vertical, WorkbenchMetrics.spaceSMTight)
                    .background(
                        isSelected ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.clear,
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var declaredScenariosSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            sectionHeader("Declared Scenarios (\(viewModel.declaredMatrixScenarios.count))")
            if viewModel.declaredMatrixScenarios.isEmpty {
                Text("No matrix scenarios declared in faber.yaml.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.declaredMatrixScenarios, id: \.id) { item in
                    Button {
                        viewModel.focusTarget(item.scenario.target)
                        viewModel.selectedScreenId = item.scenario.route
                        if let fixture = item.scenario.fixture {
                            viewModel.selectedScenarioName = fixture.capitalized
                        }
                        viewModel.selectedAppearance = item.scenario.theme == .dark ? .dark : .light
                        Task { await viewModel.applyScenarioToScope() }
                    } label: {
                        HStack(spacing: WorkbenchMetrics.spaceXS) {
                            Text("\(viewModel.screenDisplayTitle(for: item.scenario.route)) · \(item.scenario.target)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text((item.scenario.theme?.rawValue ?? "light").capitalized)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, WorkbenchMetrics.spaceSM)
                        .padding(.vertical, WorkbenchMetrics.spaceXS)
                        .background(
                            Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var openPinsSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            sectionHeader("Open Pins (\(viewModel.openPins.count))")
            if viewModel.openPins.isEmpty {
                Text("Press P and click any frame to pin a node or area.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.openPins, id: \.pinId) { pin in
                    Button {
                        viewModel.selectedPinId = pin.pinId
                        viewModel.focusTarget(pin.targetId)
                        viewModel.selectedScreenId = pin.screenId
                    } label: {
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                            HStack {
                                Text("\(pin.platform.displayTitle) · \(pin.node?.ref ?? "Area")")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                                if let verify = pin.verifyState {
                                    Text(PinVerifyBadge.title(verify))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(verify == .cleared ? Color.green : Color.orange)
                                }
                            }
                            if let note = pin.note {
                                Text(note)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(WorkbenchMetrics.compactLineLimit)
                            }
                        }
                        .padding(WorkbenchMetrics.spaceSM)
                        .background(
                            viewModel.selectedPinId == pin.pinId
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
    }

    // MARK: - Center Stage & Floating Liquid Glass HUD

    private var workbenchCenterStage: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch viewModel.activeLens {
                case .focus:
                    FocusStageView(viewModel: viewModel)
                case .compare:
                    CompareStageView(viewModel: viewModel)
                case .review:
                    ReviewStageView(viewModel: viewModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))

            if viewModel.activeLens != .review {
                floatingStageHUD
                    .padding(.bottom, WorkbenchMetrics.spaceLG)
            }
        }
    }

    @ViewBuilder
    private var floatingStageHUD: some View {
        let hudContent = HStack(spacing: WorkbenchMetrics.spaceSM) {
            Picker("Overlay", selection: Binding(
                get: { viewModel.inspectionOverlay },
                set: { viewModel.selectOverlay($0) }
            )) {
                ForEach(InspectionOverlayMode.allCases) { mode in
                    Text("\(mode.shortcutDigit) \(mode.displayName)").tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            Button {
                viewModel.toggleHoldLiveFrame()
            } label: {
                Label(
                    viewModel.isLiveFrameHeld ? "Held" : "Hold",
                    systemImage: viewModel.isLiveFrameHeld ? "pause.fill" : "pause"
                )
                .font(.caption.weight(.medium))
            }
            .help("Hold / Freeze live frame (Space)")

            Button {
                viewModel.isPinModeEnabled.toggle()
            } label: {
                Label("Pin", systemImage: "mappin.and.ellipse")
                    .font(.caption.weight(.medium))
            }
            .help("Smart Pin Mode (P)")
        }
        .padding(.horizontal, WorkbenchMetrics.spaceMD)
        .padding(.vertical, WorkbenchMetrics.spaceSMTight)

        if reduceTransparency {
            hudContent
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.separator, lineWidth: WorkbenchMetrics.borderWidth))
        } else if #available(macOS 26, *) {
            GlassEffectContainer(spacing: WorkbenchMetrics.glassContainerSpacing) {
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Picker("Overlay", selection: Binding(
                        get: { viewModel.inspectionOverlay },
                        set: { viewModel.selectOverlay($0) }
                    )) {
                        ForEach(InspectionOverlayMode.allCases) { mode in
                            Text("\(mode.shortcutDigit) \(mode.displayName)").tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .glassEffect(.regular, in: Capsule())

                    if viewModel.isLiveFrameHeld {
                        Button {
                            viewModel.toggleHoldLiveFrame()
                        } label: {
                            Label("Held", systemImage: "pause.fill")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.glassProminent)
                    } else {
                        Button {
                            viewModel.toggleHoldLiveFrame()
                        } label: {
                            Label("Hold", systemImage: "pause")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.glass)
                    }

                    if viewModel.isPinModeEnabled {
                        Button {
                            viewModel.isPinModeEnabled.toggle()
                        } label: {
                            Label("Pin", systemImage: "mappin.and.ellipse")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.glassProminent)
                    } else {
                        Button {
                            viewModel.isPinModeEnabled.toggle()
                        } label: {
                            Label("Pin", systemImage: "mappin.and.ellipse")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        } else {
            hudContent
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.separator.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.hairlineWidth))
        }
    }

    // MARK: - Key Handling (Space / Esc / P / 0..3)

    private func handleStageKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isEmpty else { return .ignored }
        if press.key == .space {
            viewModel.toggleHoldLiveFrame()
            return .handled
        }
        if press.key == .escape {
            viewModel.clearTransientState()
            return .handled
        }
        switch press.characters.lowercased() {
        case "p":
            viewModel.isPinModeEnabled.toggle()
            return .handled
        case "0":
            viewModel.selectOverlay(.off)
            return .handled
        case "1":
            viewModel.selectOverlay(.insets)
            return .handled
        case "2":
            viewModel.selectOverlay(.hitTargets)
            return .handled
        case "3":
            viewModel.selectOverlay(.typography)
            return .handled
        default:
            return .ignored
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}
#endif
