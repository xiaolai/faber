import FaberPluginHostUI
import FaberProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Left sidebar for the Operate Workbench mode inside the unified single-window shell.
struct FaberWorkbenchSidebarView: View {
    @Bindable var viewModel: WorkbenchViewModel
    var iconPlugin: (any FaberPluginUI)? = nil
    @State private var hoveredTargetId: String?

    var body: some View {
        Group {
            if viewModel.isBrowserCompareActive {
                BrowserParitySidebar(model: viewModel.browserParity)
            } else {
                deviceSidebar
            }
        }
        .sheet(item: $viewModel.sharingDestination) { destination in
            ScreenSharingSheet(
                destination: destination,
                viewModel: viewModel,
                machinesDocument: viewModel.healthModel.machinesDocument
            )
        }
    }

    private var deviceSidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                projectHeaderSection
                targetsSection
                screensSection
                declaredScenariosSection
                ConsoleNotesSidebar(viewModel: viewModel)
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
                Button {
                    viewModel.selectLens(.icon)
                } label: {
                    projectIconThumbnail
                }
                .buttonStyle(.plain)
                .help("Open App Icon Lens (⌘4)")
                .accessibilityLabel("Edit App Icon")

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
                Label("Open Project or PNG…", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!viewModel.canReplaceReview)
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                viewModel.sharingDestination = .machine
            } label: {
                Label("Connect to Machine…", systemImage: "display.2")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                Task { _ = await viewModel.runInProcessStaticAndAssetAudit() }
            } label: {
                Label(
                    viewModel.isRunningStaticAudit ? "Auditing…" : "Run Static & Asset Audit",
                    systemImage: "checkmark.shield"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(viewModel.projectURL == nil || viewModel.isRunningStaticAudit)

            if let summary = viewModel.lastStaticAuditSummary {
                Text(summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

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

    @ViewBuilder
    private var projectIconThumbnail: some View {
        let thumbShape = RoundedRectangle(
            cornerRadius: WorkbenchMetrics.projectIconCornerRadius,
            style: .continuous
        )
        if let cgImage = iconPlugin?.previewImage {
            let image = Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(
                    width: WorkbenchMetrics.projectIconThumbSize,
                    height: WorkbenchMetrics.projectIconThumbSize
                )
            Group {
                if iconPlugin?.usedNativePreview == true {
                    image
                } else {
                    image.clipShape(thumbShape)
                }
            }
            .overlay {
                thumbShape
                    .strokeBorder(
                        Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                        lineWidth: WorkbenchMetrics.hairlineWidth
                    )
            }
        } else {
            ZStack {
                thumbShape
                    .fill(Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity))
                Image(systemName: "app.dashed")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(
                width: WorkbenchMetrics.projectIconThumbSize,
                height: WorkbenchMetrics.projectIconThumbSize
            )
        }
    }

    private var targetsSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                sectionHeader("Targets (\(viewModel.targets.count))")
                Spacer(minLength: 0)
                Menu {
                    Button("Start Ready Targets") {
                        Task { await viewModel.startAllReadyTargets() }
                    }
                    Button("Refresh Sessions") {
                        Task { await viewModel.connectAndSyncWithDaemon() }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Target Actions")
                .accessibilityLabel("Target Actions")
            }

            if !viewModel.desktopTargets.isEmpty {
                targetGroup(title: "Desktop", targets: viewModel.desktopTargets)
            }

            if !viewModel.mobileTargets.isEmpty {
                targetGroup(title: "Mobile", targets: viewModel.mobileTargets)
            }
        }
    }

    private func targetGroup(title: String, targets: [WorkbenchTargetState]) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, WorkbenchMetrics.spaceSM)
                .padding(.top, WorkbenchMetrics.spaceXXS)

            ForEach(targets) { target in
                let isSelected = viewModel.focusedTargetId == target.id
                let isHovered = hoveredTargetId == target.id
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Button {
                        viewModel.focusTarget(target.id)
                    } label: {
                        HStack(spacing: WorkbenchMetrics.spaceSM) {
                            Image(systemName: target.platform.symbolName)
                                .font(.caption)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                .frame(width: WorkbenchMetrics.targetIconWidth)
                            Text(viewModel.targetDisplayTitle(for: target))
                                .font(.callout.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if target.isBusy {
                        ProgressView()
                            .controlSize(.mini)
                    } else if isHovered {
                        if target.isRunning {
                            Button {
                                Task { await viewModel.stopTarget(target.id) }
                            } label: {
                                Image(systemName: "stop.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .help("Stop \(target.displayTitle)")
                            .accessibilityLabel("Stop \(target.displayTitle)")
                        } else {
                            Button {
                                Task { await viewModel.startTarget(target.id) }
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .help("Start \(target.displayTitle)")
                            .accessibilityLabel("Start \(target.displayTitle)")
                        }
                    }

                    TargetReadinessBadge(
                        kind: viewModel.targetReadinessKind(for: target),
                        compact: true,
                        isRemote: viewModel.isRemoteTarget(target),
                        statusWord: viewModel.effectiveStatusWord(for: target)
                    )
                }
                .padding(.horizontal, WorkbenchMetrics.spaceSM)
                .padding(.vertical, WorkbenchMetrics.spaceSMTight)
                .background(
                    isSelected ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.clear,
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                )
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering {
                        hoveredTargetId = target.id
                    } else if hoveredTargetId == target.id {
                        hoveredTargetId = nil
                    }
                }
                .contextMenu {
                    let sharingTarget = SharingDestination(
                        target,
                        project: viewModel.projectContext,
                        machines: viewModel.healthModel.machinesDocument
                    )
                    if sharingTarget != nil || target.platform == .windows || target.platform == .linux || target.desktop != nil {
                        Button("Open in Screen Sharing…") {
                            viewModel.sharingDestination = sharingTarget
                        }
                        .disabled(sharingTarget == nil || viewModel.console(for: target)?.blocksInput == true)
                        Divider()
                    }
                    Button("Start \(target.displayTitle)") {
                        Task { await viewModel.startTarget(target.id) }
                    }
                    .disabled(target.isRunning || target.isBusy)

                    Button("Stop \(target.displayTitle)") {
                        Task { await viewModel.stopTarget(target.id) }
                    }
                    .disabled(target.sessionId == nil || target.isBusy)

                    Button("Restart \(target.displayTitle)") {
                        Task { await viewModel.restartTarget(target.id) }
                    }
                    .disabled(target.sessionId == nil || target.isBusy)

                    Divider()

                    Button("Snapshot") {
                        Task { await viewModel.snapshotTarget(target.id) }
                    }
                    .disabled(target.sessionId == nil || target.isBusy)

                    Button("Restore Snapshot") {
                        Task { await viewModel.restoreTarget(target.id) }
                    }
                    .disabled(target.sessionId == nil || target.isBusy)

                    Button("Suspend") {
                        Task { await viewModel.suspendTarget(target.id) }
                    }
                    .disabled(target.sessionId == nil || target.isAsleep || target.isBusy)

                    Button("Resume") {
                        Task { await viewModel.resumeTarget(target.id) }
                    }
                    .disabled(target.sessionId == nil || !target.isAsleep || target.isBusy)

                    Divider()

                    if viewModel.isRemoteTarget(target) {
                        Button("Test SSH / Reconnect") {
                            viewModel.healthModel.open(tab: .localVMs, projectDir: viewModel.projectURL?.path)
                            Task { await viewModel.healthModel.testMachine(target: target.platform.rawValue) }
                        }
                        .disabled(target.isBusy)
                    } else {
                        Button("Provision \(target.displayTitle) Runtime…") {
                            Task { await viewModel.provisionTarget(target.id) }
                        }
                        .disabled(target.isBusy)
                    }
                }
                .help("Focus \(viewModel.targetDisplayTitle(for: target)) (\(target.statusWord.rawValue))")
            }
        }
    }

    private var screensSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            sectionHeader("Apply screen (\(viewModel.orderedRouteIDs.count))")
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
                            let targetTitle = viewModel.targetState(id: item.scenario.target)
                                .map { viewModel.targetDisplayTitle(for: $0) }
                                ?? item.scenario.target
                            Text("\(viewModel.screenDisplayTitle(for: item.scenario.route)) · \(targetTitle)")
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
                                Text("\(viewModel.targetState(id: pin.targetId)?.displayTitle ?? pin.platform.displayTitle) · \(pin.node?.ref ?? "Area")")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                                if let verify = pin.verifyState {
                                    Text(PinVerifyBadge.title(verify))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(verify == .cleared ? Color.green : Color.orange)
                                }
                            }
                            if viewModel.unsyncedPinIDs.contains(pin.pinId) {
                                Label("Not synced", systemImage: "exclamationmark.triangle")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .help("The daemon has not confirmed this pin. It may only be available in this window.")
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

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}

/// Center stage for the Operate Workbench mode with floating Liquid Glass HUD.
struct FaberWorkbenchStageView: View {
    @Bindable var viewModel: WorkbenchViewModel
    var makeArtifactsLens: ((URL?) -> AnyView)? = nil
    var onSwitchProject: ((URL) -> Void)? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                if let daemonError = viewModel.daemonError, !daemonError.isEmpty {
                    DaemonErrorBannerView(rawError: daemonError, viewModel: viewModel)
                        .padding(.horizontal, WorkbenchMetrics.spaceLG)
                        .padding(.top, WorkbenchMetrics.spaceMD)
                }
                if !viewModel.foreignProjectSessions.isEmpty {
                    ForeignProjectSessionsBannerView(viewModel: viewModel, onSwitchProject: onSwitchProject)
                        .padding(.horizontal, WorkbenchMetrics.spaceLG)
                        .padding(.top, WorkbenchMetrics.spaceSM)
                }
                if viewModel.healthModel.shouldShowChecklistBanner {
                    OnboardingChecklistBanner(healthModel: viewModel.healthModel) {
                        let targetTab: HealthDoctorTab = viewModel.quarantinedPlatforms.isEmpty ? .localVMs : .projectErrors
                        viewModel.healthModel.open(tab: targetTab, projectDir: viewModel.projectURL?.path)
                    }
                    .padding(.horizontal, WorkbenchMetrics.spaceLG)
                    .padding(.top, WorkbenchMetrics.spaceSM)
                }
                if !viewModel.quarantinedPlatforms.isEmpty {
                    quarantinedPlatformsBanner
                        .padding(.horizontal, WorkbenchMetrics.spaceLG)
                        .padding(.top, WorkbenchMetrics.spaceSM)
                }
                Group {
                    switch viewModel.activeLens {
                    case .focus:
                        FocusStageView(viewModel: viewModel)
                    case .compare:
                        compareStage
                    case .review:
                        ReviewStageView(viewModel: viewModel)
                    case .icon:
                        if let iconPlugin = FaberPluginUIRegistry.shared.plugin(forLensID: WorkbenchLens.icon.rawValue) {
                            iconPlugin.makeStageView()
                        } else {
                            EmptyView()
                        }
                    case .artifacts:
                        if let makeArtifactsLens {
                            makeArtifactsLens(viewModel.projectURL)
                        } else {
                            ContentUnavailableView("Artifacts", systemImage: "doc.viewfinder")
                        }
                    case .stage:
                        if let stagePlugin = FaberPluginUIRegistry.shared.plugin(forLensID: WorkbenchLens.stage.rawValue) {
                            stagePlugin.makeStageView()
                        } else {
                            ContentUnavailableView("Stage Mocks", systemImage: "wand.and.stars")
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))

            if viewModel.activeLens != .review && viewModel.activeLens != .icon && viewModel.activeLens != .artifacts && viewModel.activeLens != .stage && !viewModel.isBrowserCompareActive {
                floatingStageHUD
                    .padding(.bottom, WorkbenchMetrics.spaceLG)
            }
        }
    }

    private var quarantinedPlatformsBanner: some View {
        let items = viewModel.quarantinedPlatforms.keys.sorted { $0.rawValue < $1.rawValue }
        return HStack(spacing: WorkbenchMetrics.spaceSM) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                Text("Partial project loaded (\(items.map(\.displayTitle).joined(separator: ", ")) quarantined)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(items.compactMap { viewModel.quarantinedPlatforms[$0]?.message }.joined(separator: " "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Review Fix…") {
                viewModel.healthModel.open(tab: .projectErrors, projectDir: viewModel.projectURL?.path)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, WorkbenchMetrics.spaceMD)
        .padding(.vertical, WorkbenchMetrics.spaceSM)
        .background(
            Color.orange.opacity(WorkbenchMetrics.badgeFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
        )
    }

    @ViewBuilder
    private var compareStage: some View {
        compareWorkspace
    }

    private var compareWorkspace: some View {
        VStack(spacing: WorkbenchMetrics.spaceMD) {
            Picker("Compare", selection: $viewModel.compareKind) {
                ForEach(WorkbenchCompareKind.allCases, id: \.self) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: WorkbenchMetrics.browserComparePickerWidth)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, WorkbenchMetrics.spaceLG)
            .padding(.top, WorkbenchMetrics.spaceLG)

            if viewModel.isBrowserCompareActive {
                BrowserParityStageView(model: viewModel.browserParity, suggestedURL: viewModel.suggestedBrowserURL)
            } else {
                CompareStageView(viewModel: viewModel)
            }
        }
    }

    @ViewBuilder
    private var inputModePicker: some View {
        ConsoleOverlayButton(viewModel: viewModel)
        Picker("Preview mode", selection: $viewModel.isPinModeEnabled) {
            Text("Interact").tag(false)
            Text("Pin").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .disabled(viewModel.focusedConsole?.blocksInput == true)
        .help("Interact directly or use Pin for an inspected node. Annotate a frozen frame with ⇧⌘A.")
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

            inputModePicker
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

                    inputModePicker
                        .glassEffect(.regular, in: Capsule())
                }
            }
        } else {
            hudContent
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.separator.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.hairlineWidth))
        }
    }

    static func handleStageKeyPress(_ press: KeyPress, viewModel: WorkbenchViewModel) -> KeyPress.Result {
        guard !viewModel.stageInputSuspended, !viewModel.isBrowserCompareActive else { return .ignored }
        // Keep shortcut handling local to the popover or focused frozen surface.
        if viewModel.focusedConsole?.blocksInput == true { return .ignored }
        if let source = viewModel.focusedGuestKeys, source.targetID == viewModel.focusedTargetId,
           viewModel.previewInputSource(for: source.targetID) == source {
            guard let action = PreviewInputSource.keyboard(press.key, characters: press.characters,
                                                          modifiers: press.modifiers) else { return .ignored }
            viewModel.enqueuePreviewInput(action, from: source)
            return .handled
        }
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
}

/// Standalone Workbench view wrapper kept for compatibility with tests and previews.
struct FaberWorkbenchView: View {
    @Bindable var viewModel: WorkbenchViewModel
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool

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
            FaberWorkbenchSidebarView(viewModel: viewModel)
        } detail: {
            FaberWorkbenchStageView(viewModel: viewModel)
        } inspector: {
            if viewModel.isBrowserCompareActive {
                BrowserParityInspector(model: viewModel.browserParity)
            } else {
                HIGInspectorCard(viewModel: viewModel)
            }
        }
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
                if viewModel.isBrowserCompareActive {
                    Button {
                        isInspectorPresented.toggle()
                    } label: {
                        Label("Browser Notes", systemImage: "text.bubble")
                    }
                } else {
                    Picker("Scale Mode", selection: $viewModel.scaleMode) {
                        ForEach(StageScaleMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                }
            }
        }
        .fileImporter(
            isPresented: $viewModel.isShowingProjectImporter,
            allowedContentTypes: [.folder, .yaml, .json],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.loadProject(at: url)
                Task { await viewModel.connectAndSyncWithDaemon() }
            }
        }
        .onKeyPress { press in
            FaberWorkbenchStageView.handleStageKeyPress(press, viewModel: viewModel)
        }
    }
}
