#if !FABER_APP_STORE
import AppKit
import FaberRuntime
import SwiftUI
import UniformTypeIdentifiers
#if canImport(Virtualization)
import Virtualization
#endif

struct LiveWallSidebarView: View {
    @Bindable var viewModel: LiveWallViewModel
    var body: some View { LiveWallView(viewModel: viewModel, pane: .sidebar) }
}

struct LiveWallStageView: View {
    @Bindable var viewModel: LiveWallViewModel
    var body: some View { LiveWallView(viewModel: viewModel, pane: .stage) }
}

struct LiveWallInspectorView: View {
    @Bindable var viewModel: LiveWallViewModel
    var body: some View { LiveWallView(viewModel: viewModel, pane: .inspector) }
}

/// Faber Studio Live Wall 3-column workspace (`#if !FABER_APP_STORE`):
/// - Left column: Repo & Route Flow Map (Open Repo, Appearance, Fixture, Posture, Grouped Routes, Flows stepper)
/// - Center stage: Cross-Platform Live Wall Matrix (`WKWebView`, `VZVirtualMachineView`, capture frames + Click-to-Pin Issue)
/// - Right inspector: Live `faber live status` capability badges, active Route/Fixture JSON preview, and Export Pinned Issues.
struct LiveWallView: View {
    @Bindable var viewModel: LiveWallViewModel
    var pane: FaberSplitPane?
    @AppStorage("faber.liveWall.layoutMode") private var layoutModeRaw: String = LiveWallLayoutMode.tab.rawValue
    @AppStorage("faber.liveWall.gridColumns") private var gridColumnsRaw: Int = LiveWallGridColumns.two.rawValue
    @AppStorage("faber.liveWall.activeTabPlatform") private var activeTabPlatformRaw: String = LivePlatform.web.rawValue
    @State private var keyboardPopoverPlatform: LivePlatform?
    @State private var draftInputText: String = ""

    private var layoutMode: LiveWallLayoutMode {
        LiveWallLayoutMode(rawValue: layoutModeRaw) ?? .tab
    }

    private var gridColumns: LiveWallGridColumns {
        LiveWallGridColumns(rawValue: gridColumnsRaw) ?? .two
    }

    private var activeTabPlatform: LivePlatform {
        LivePlatform(rawValue: activeTabPlatformRaw) ?? viewModel.orderedSelectedPlatforms.first ?? .web
    }

    @ViewBuilder
    var body: some View {
        switch pane {
        case .sidebar:
            routeFlowSidebar
        case .stage:
            liveWallStage
        case .inspector:
            telemetryInspector
        case .none:
            routeFlowSidebar
        }
    }

    // MARK: - Left Column: Repo & Route Flow Map

    private var routeFlowSidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: LiveWallMetrics.sectionSpacing) {
                repoHeaderSection
                environmentControlsSection
                groupedRoutesSection
                flowsStepperSection
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.top, LiveWallMetrics.spaceMD)
            .padding(.horizontal, LiveWallMetrics.spaceLG)
            .padding(.bottom, LiveWallMetrics.spaceXL)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
    }

    private var repoHeaderSection: some View {
        VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSM) {
            sectionHeader("Repository")

            VStack(alignment: .leading, spacing: LiveWallMetrics.spaceMD) {
                HStack(alignment: .center, spacing: LiveWallMetrics.spaceSM) {
                    Image(systemName: "folder.fill")
                        .font(.callout)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: LiveWallMetrics.spaceXXS) {
                        Text(viewModel.repoDisplayName)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text("\(viewModel.manifest.routes.count) routes · \(viewModel.manifest.flows.count) flows")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: LiveWallMetrics.spaceSM) {
                    Button {
                        viewModel.isShowingRepoImporter = true
                    } label: {
                        Label("Open Repo", systemImage: "folder.badge.plus")
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        viewModel.loadSample()
                    } label: {
                        Label("Sample", systemImage: "sparkles")
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Load Sample App")
                }

                if let error = viewModel.repoLoadError {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !viewModel.validationResult.valid {
                    Text("Route contract has \(viewModel.validationResult.errorCount) validation error(s).")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(LiveWallMetrics.spaceMD)
            .background(
                Color.primary.opacity(LiveWallMetrics.cardFillOpacity),
                in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusMD)
            )
            .overlay {
                RoundedRectangle(cornerRadius: LiveWallMetrics.radiusMD)
                    .strokeBorder(Color.primary.opacity(LiveWallMetrics.cardBorderOpacity), lineWidth: 1)
            }
        }
    }

    private var environmentControlsSection: some View {
        VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSM) {
            sectionHeader("Environment")

            VStack(alignment: .leading, spacing: LiveWallMetrics.spaceMD) {
                HStack(alignment: .center, spacing: LiveWallMetrics.spaceSM) {
                    Text("Appearance")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Picker("Appearance", selection: $viewModel.appearance) {
                        Text("Light").tag(LiveTheme.light)
                        Text("Dark").tag(LiveTheme.dark)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }

                HStack(alignment: .center, spacing: LiveWallMetrics.spaceSM) {
                    Text("Posture")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Picker("Foldable Posture", selection: $viewModel.posture) {
                        ForEach(LiveWallPostureOption.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }

                VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSMTight) {
                    Text("Fixture State")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: LiveWallMetrics.spaceSMTight),
                            count: LiveWallMetrics.fixtureGridColumns
                        ),
                        spacing: LiveWallMetrics.spaceSMTight
                    ) {
                        ForEach(LiveWallFixtureOption.allCases) { option in
                            let isSelected = viewModel.fixture == option
                            Button {
                                viewModel.fixture = option
                            } label: {
                                HStack(spacing: LiveWallMetrics.spaceXS) {
                                    Image(systemName: option.symbolName)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                    Text(option.displayName)
                                        .font(.caption.weight(isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, LiveWallMetrics.spaceSM)
                                .frame(minHeight: LiveWallMetrics.fixtureOptionMinHeight)
                                .background(
                                    isSelected
                                        ? Color.accentColor.opacity(LiveWallMetrics.selectionFillOpacity)
                                        : Color(nsColor: .textBackgroundColor),
                                    in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                                        .strokeBorder(
                                            isSelected
                                                ? Color.accentColor.opacity(LiveWallMetrics.selectionBorderOpacity)
                                                : Color.primary.opacity(LiveWallMetrics.cardBorderOpacity),
                                            lineWidth: 1
                                        )
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(LiveWallMetrics.spaceMD)
            .background(
                Color.primary.opacity(LiveWallMetrics.cardFillOpacity),
                in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusMD)
            )
            .overlay {
                RoundedRectangle(cornerRadius: LiveWallMetrics.radiusMD)
                    .strokeBorder(Color.primary.opacity(LiveWallMetrics.cardBorderOpacity), lineWidth: 1)
            }
        }
    }

    private var groupedRoutesSection: some View {
        VStack(alignment: .leading, spacing: LiveWallMetrics.spaceMD) {
            HStack(alignment: .center) {
                sectionHeader("Routes")
                Spacer(minLength: 0)
                countPill(viewModel.manifest.routes.count)
            }

            ForEach(viewModel.groupedRoutes, id: \.group) { groupBucket in
                VStack(alignment: .leading, spacing: LiveWallMetrics.spaceXS) {
                    Text(groupBucket.group)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .textCase(.uppercase)
                        .padding(.horizontal, LiveWallMetrics.spaceXS)
                        .padding(.top, LiveWallMetrics.spaceXXS)

                    ForEach(groupBucket.routes) { route in
                        let isSelected = viewModel.selectedRouteId == route.id
                        Button {
                            viewModel.selectRoute(route.id)
                        } label: {
                            HStack(spacing: LiveWallMetrics.spaceSM) {
                                RoundedRectangle(cornerRadius: LiveWallMetrics.radiusXS)
                                    .fill(isSelected ? Color.accentColor : Color.clear)
                                    .frame(
                                        width: LiveWallMetrics.routeAccentBarWidth,
                                        height: LiveWallMetrics.routeAccentBarHeight
                                    )

                                VStack(alignment: .leading, spacing: LiveWallMetrics.spaceXXS) {
                                    Text(route.title)
                                        .font(.caption.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(route.deepLink)
                                        .font(.caption2)
                                        .monospaced()
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                                Text("\(route.platforms.count)")
                                    .font(.caption2.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                    .padding(.horizontal, LiveWallMetrics.countPillPaddingH)
                                    .padding(.vertical, LiveWallMetrics.countPillPaddingV)
                                    .background(
                                        isSelected
                                            ? Color.accentColor.opacity(LiveWallMetrics.badgeFillOpacity)
                                            : Color.primary.opacity(LiveWallMetrics.codeBlockFillOpacity),
                                        in: Capsule()
                                    )
                            }
                            .padding(.vertical, LiveWallMetrics.routeRowPaddingV)
                            .padding(.horizontal, LiveWallMetrics.spaceSM)
                            .background(
                                isSelected ? Color.accentColor.opacity(LiveWallMetrics.selectionFillOpacity) : Color.clear,
                                in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                            )
                            .overlay {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                                        .strokeBorder(
                                            Color.accentColor.opacity(LiveWallMetrics.selectionBorderOpacity),
                                            lineWidth: 1
                                        )
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var flowsStepperSection: some View {
        VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSM) {
            HStack(alignment: .center) {
                sectionHeader("Flows")
                Spacer(minLength: 0)
                countPill(viewModel.manifest.flows.count)
            }

            if viewModel.manifest.flows.isEmpty {
                Text("No declarative flows defined in route manifest.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.manifest.flows) { flow in
                    let isSelected = viewModel.selectedFlowId == flow.id
                    Button {
                        viewModel.selectFlow(flow.id)
                    } label: {
                        HStack(spacing: LiveWallMetrics.spaceSM) {
                            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                                .font(.caption)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: LiveWallMetrics.spaceXXS) {
                                Text(flow.title)
                                    .font(.caption.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text("\(flow.steps.count) step(s)")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, LiveWallMetrics.routeRowPaddingV)
                        .padding(.horizontal, LiveWallMetrics.spaceSM)
                        .background(
                            isSelected ? Color.accentColor.opacity(LiveWallMetrics.selectionFillOpacity) : Color.clear,
                            in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                        )
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                                    .strokeBorder(
                                        Color.accentColor.opacity(LiveWallMetrics.selectionBorderOpacity),
                                        lineWidth: 1
                                    )
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if let step = viewModel.currentFlowStep, let flow = viewModel.selectedFlow {
                    flowStepCard(flow: flow, step: step)
                }
            }
        }
    }

    private func countPill(_ count: Int) -> some View {
        Text("\(count)")
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.horizontal, LiveWallMetrics.countPillPaddingH)
            .padding(.vertical, LiveWallMetrics.countPillPaddingV)
            .background(
                Color.primary.opacity(LiveWallMetrics.codeBlockFillOpacity),
                in: Capsule()
            )
    }

    private func flowStepCard(flow: RouteFlow, step: RouteFlowStep) -> some View {
        VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSM) {
            HStack {
                Text("Step \(viewModel.activeFlowStepIndex + 1)/\(flow.steps.count)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(viewModel.isShowingFlowAfterState ? "After" : "Before")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(viewModel.isShowingFlowAfterState ? Color.green : Color.accentColor)
            }

            HStack(spacing: LiveWallMetrics.spaceXS) {
                flowPill(step.fromRoute, active: !viewModel.isShowingFlowAfterState)
                Image(systemName: "arrow.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                flowPill(step.action.kind.rawValue, active: false)
                Image(systemName: "arrow.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                flowPill(step.toRoute, active: viewModel.isShowingFlowAfterState)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if !step.assertions.isEmpty {
                Text(step.assertions.joined(separator: " · "))
                    .font(.caption2)
                    .monospaced()
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: LiveWallMetrics.spaceSM) {
                Button {
                    viewModel.stepFlowBackward()
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .controlSize(.small)
                .disabled(!viewModel.canStepFlowBackward)

                Spacer(minLength: 0)

                let platformsToRun = viewModel.orderedSelectedPlatforms
                if !platformsToRun.isEmpty {
                    Button {
                        Task {
                            await viewModel.runFlowAcrossSelectedPlatforms(flowId: flow.id)
                        }
                    } label: {
                        Label("Run Flow", systemImage: "play.circle")
                    }
                    .controlSize(.small)
                    .disabled(platformsToRun.allSatisfy { viewModel.isPlatformBusy($0) })
                    .help("Execute '\(flow.title)' across \(platformsToRun.map(\.shortTitle).joined(separator: ", "))")
                }

                Button {
                    viewModel.stepFlowForward()
                } label: {
                    Label("Next", systemImage: "chevron.right")
                }
                .controlSize(.small)
                .disabled(!viewModel.canStepFlowForward)
            }
        }
        .padding(LiveWallMetrics.spaceMD)
        .background(
            Color.primary.opacity(LiveWallMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusMD)
        )
        .overlay {
            RoundedRectangle(cornerRadius: LiveWallMetrics.radiusMD)
                .strokeBorder(Color.primary.opacity(LiveWallMetrics.cardBorderOpacity), lineWidth: 1)
        }
    }

    private func flowPill(_ label: String, active: Bool) -> some View {
        Text(label)
            .font(.caption2)
            .monospaced()
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, LiveWallMetrics.flowBadgePaddingH)
            .padding(.vertical, LiveWallMetrics.flowBadgePaddingV)
            .background(
                active ? Color.accentColor.opacity(LiveWallMetrics.badgeFillOpacity) : Color.primary.opacity(LiveWallMetrics.codeBlockFillOpacity),
                in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusXS)
            )
    }

    // MARK: - Center Stage: Cross-Platform Live Wall Matrix

    private var liveWallStage: some View {
        VStack(spacing: 0) {
            stageControlBar
                .padding(.top, LiveWallMetrics.spaceSM)
                .padding(.horizontal, LiveWallMetrics.spaceLG)
                .padding(.bottom, LiveWallMetrics.spaceMD)

            if layoutMode == .tab {
                liveSurfaceCard(for: activeTabPlatform, frameHeight: nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, LiveWallMetrics.spaceLG)
                    .padding(.bottom, LiveWallMetrics.spaceLG)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    let columns = Array(
                        repeating: GridItem(.flexible(), spacing: LiveWallMetrics.gridSpacing),
                        count: gridColumns.rawValue
                    )
                    let cardHeight = (gridColumns == .one)
                        ? LiveWallMetrics.surfaceFrameHeightOneCol
                        : LiveWallMetrics.surfaceFrameHeight
                    LazyVGrid(columns: columns, spacing: LiveWallMetrics.gridSpacing) {
                        ForEach(viewModel.orderedSelectedPlatforms) { platform in
                            liveSurfaceCard(for: platform, frameHeight: cardHeight)
                        }
                    }
                    .padding(.horizontal, LiveWallMetrics.spaceLG)
                    .padding(.bottom, LiveWallMetrics.spaceLG)
                }
                .scrollEdgeEffectStyle(.none, for: .top)
                .scrollEdgeEffectStyle(.none, for: .bottom)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var stageControlBar: some View {
        VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSM) {
            HStack(spacing: LiveWallMetrics.spaceSM) {
                Picker("Layout", selection: $layoutModeRaw) {
                    ForEach(LiveWallLayoutMode.allCases) { mode in
                        Label(mode.displayName, systemImage: mode.symbolName).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                if layoutMode == .grid {
                    Picker("Columns", selection: $gridColumnsRaw) {
                        ForEach(LiveWallGridColumns.allCases) { col in
                            Text(col.displayName).tag(col.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }

                Spacer()

                Toggle(isOn: $viewModel.isPinModeEnabled) {
                    Label("Pin Issue", systemImage: "mappin.and.ellipse")
                        .font(.caption.weight(.medium))
                }
                .toggleStyle(.button)
                .controlSize(.small)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LiveWallMetrics.spaceSM) {
                    ForEach(LivePlatform.allCases) { platform in
                        let isSelected = (layoutMode == .tab)
                            ? (activeTabPlatform == platform)
                            : viewModel.selectedPlatforms.contains(platform)
                        let cap = viewModel.capability(for: platform)
                        let isNotConfigured = viewModel.isPlatformNotConfigured(platform)
                        let hasError = !isNotConfigured && (viewModel.platformErrors[platform] != nil)
                        Button {
                            if layoutMode == .tab {
                                activeTabPlatformRaw = platform.rawValue
                                if !viewModel.selectedPlatforms.contains(platform) {
                                    viewModel.togglePlatform(platform)
                                }
                            } else {
                                viewModel.togglePlatform(platform)
                            }
                        } label: {
                            HStack(spacing: LiveWallMetrics.spaceXS) {
                                Circle()
                                    .fill(hasError ? Color.red : capabilityDotColor(for: cap))
                                    .frame(width: LiveWallMetrics.tabDotSize, height: LiveWallMetrics.tabDotSize)
                                Label(platform.shortTitle, systemImage: platform.symbolName)
                                    .font(.caption.weight(isSelected ? .semibold : .regular))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, LiveWallMetrics.spaceSM)
                            .padding(.vertical, LiveWallMetrics.spaceXS)
                            .background(
                                isSelected
                                    ? Color.accentColor.opacity(LiveWallMetrics.selectionFillOpacity)
                                    : Color.primary.opacity(LiveWallMetrics.cardFillOpacity),
                                in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                            )
                            .overlay {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                                        .strokeBorder(
                                            Color.accentColor.opacity(LiveWallMetrics.selectionBorderOpacity),
                                            lineWidth: 1
                                        )
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: LiveWallMetrics.spaceSM) {
                TextField("Web Base URL (e.g. http://127.0.0.1:5173)", text: $viewModel.webBaseURL)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)

                TextField("macOS Bundle ID (isolated VM / optional host)", text: $viewModel.targetBundleId)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)

                Toggle(isOn: $viewModel.allowHostWindow) {
                    Label("Host Window", systemImage: "macwindow")
                        .font(.caption.weight(.medium))
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Explicit opt-in: capture/open bundle on host macOS desktop instead of isolated VM (--allow-host-window)")
                .onChange(of: viewModel.allowHostWindow) { _, _ in
                    viewModel.handleRunnerConfigChanged()
                }

                if viewModel.isPinModeEnabled {
                    TextField("Pin note (applied on click)", text: $viewModel.draftPinNote)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            }

            if let error = viewModel.lastSessionError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if let feedback = viewModel.lastSessionFeedback {
                Text(feedback)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func liveSurfaceCard(for platform: LivePlatform, frameHeight: CGFloat?) -> some View {
        let cap = viewModel.capability(for: platform)
        let pins = viewModel.pinnedIssues(for: platform)
        let deepLink = viewModel.resolvedDeepLink(for: platform)
        let activeSession = viewModel.activeSession(for: platform)
        let isBusy = viewModel.isPlatformBusy(platform)
        let isNotConfigured = viewModel.isPlatformNotConfigured(platform)
        let hasFrameOrSession = (viewModel.capturedFramePaths[platform] != nil || activeSession != nil)

        return VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSM) {
            HStack(spacing: LiveWallMetrics.spaceSM) {
                Image(systemName: platform.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(platform.shortTitle)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                if let session = activeSession {
                    Text(session.metadata["vmName"] ?? session.sessionId)
                        .font(.caption2)
                        .monospaced()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                capabilityPill(for: cap, platform: platform)
            }

            HStack(spacing: LiveWallMetrics.spaceXS) {
                Button {
                    Task {
                        if activeSession != nil {
                            await viewModel.stopSession(for: platform)
                        } else {
                            await viewModel.startSession(for: platform)
                        }
                    }
                } label: {
                    Label(
                        activeSession != nil ? "Stop" : "Start",
                        systemImage: activeSession != nil ? "stop.fill" : "play.fill"
                    )
                    .font(.caption2.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(isBusy || isNotConfigured)

                Button {
                    Task {
                        await viewModel.navigate(platform: platform)
                    }
                } label: {
                    Label("Navigate", systemImage: "arrow.triangle.turn.up.right.diamond")
                        .font(.caption2.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(isBusy || isNotConfigured || viewModel.selectedRoute == nil)

                Button {
                    Task {
                        await viewModel.captureSnapshot(for: platform)
                    }
                } label: {
                    Label("Capture", systemImage: "camera.fill")
                        .font(.caption2.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(isBusy || isNotConfigured)

                if platform != .web && hasFrameOrSession {
                    Button {
                        keyboardPopoverPlatform = platform
                    } label: {
                        Image(systemName: "keyboard")
                            .font(.caption2.weight(.medium))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isBusy)
                    .help("Send text or key input to \(platform.shortTitle)")
                    .accessibilityLabel("Send Keyboard Input to \(platform.shortTitle)")
                    .popover(isPresented: keyboardPopoverBinding(for: platform), arrowEdge: .bottom) {
                        surfaceKeyboardPopover(for: platform)
                            .frame(width: LiveWallMetrics.inputPopoverWidth, height: LiveWallMetrics.inputPopoverHeight)
                    }
                }

                if platform == .web && viewModel.hasHTTPWebURL && viewModel.capturedFramePaths[.web] != nil {
                    Picker("Web Surface Source", selection: $viewModel.webShowCapturedPNG) {
                        Text("Live").tag(false)
                        Text("PNG").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .fixedSize()
                }

                Spacer(minLength: 0)

                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                }
            }

            ZStack {
                surfaceContent(for: platform, deepLink: deepLink, capability: cap)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM))

                pinOverlay(for: platform, pins: pins)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(
                minHeight: frameHeight ?? LiveWallMetrics.surfaceFrameMinHeightTab,
                maxHeight: frameHeight ?? .infinity
            )
            .overlay {
                RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                    .strokeBorder(
                        viewModel.isPinModeEnabled ? Color.accentColor : Color.primary.opacity(LiveWallMetrics.cardBorderOpacity),
                        lineWidth: 1
                    )
            }

            HStack(spacing: LiveWallMetrics.spaceXS) {
                Text(deepLink)
                    .font(.caption2)
                    .monospaced()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if !pins.isEmpty {
                    Text("\(pins.count) pin(s)")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .padding(LiveWallMetrics.spaceMD)
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusMD)
        )
        .overlay {
            RoundedRectangle(cornerRadius: LiveWallMetrics.radiusMD)
                .strokeBorder(Color.primary.opacity(LiveWallMetrics.cardBorderOpacity), lineWidth: 1)
        }
    }

    private func keyboardPopoverBinding(for platform: LivePlatform) -> Binding<Bool> {
        Binding(
            get: { keyboardPopoverPlatform == platform },
            set: { isPresented in
                if !isPresented && keyboardPopoverPlatform == platform {
                    keyboardPopoverPlatform = nil
                }
            }
        )
    }

    private func surfaceKeyboardPopover(for platform: LivePlatform) -> some View {
        let trimmedText = draftInputText.trimmingCharacters(in: .newlines)
        return VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSM) {
            HStack(spacing: LiveWallMetrics.spaceXS) {
                TextField("Type text to send…", text: $draftInputText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit {
                        guard !trimmedText.isEmpty, !viewModel.isPlatformBusy(platform) else { return }
                        let payload = trimmedText
                        draftInputText = ""
                        keyboardPopoverPlatform = nil
                        Task {
                            await viewModel.sendText(platform: platform, text: payload)
                        }
                    }

                Button("Send") {
                    guard !trimmedText.isEmpty else { return }
                    let payload = trimmedText
                    draftInputText = ""
                    keyboardPopoverPlatform = nil
                    Task {
                        await viewModel.sendText(platform: platform, text: payload)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(trimmedText.isEmpty || viewModel.isPlatformBusy(platform))
            }

            HStack(spacing: LiveWallMetrics.spaceXS) {
                ForEach(LiveQuickKey.allCases) { key in
                    Button(key.displayName) {
                        keyboardPopoverPlatform = nil
                        Task {
                            await viewModel.sendKey(platform: platform, key: key)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(viewModel.isPlatformBusy(platform))
                }
            }
        }
        .padding(LiveWallMetrics.spaceMD)
    }

    @ViewBuilder
    private func surfaceContent(
        for platform: LivePlatform,
        deepLink: String,
        capability: LiveCapabilityStatus?
    ) -> some View {
        let platformError = viewModel.platformErrors[platform]
        let frameImage = loadedFrameImage(for: platform)
        let frameKey = "\(viewModel.capturedFramePaths[platform] ?? "")-\(viewModel.capturedFrameTimestamps[platform]?.timeIntervalSince1970 ?? 0)"

        if platform == .web {
            if viewModel.hasHTTPWebURL {
                if viewModel.webShowCapturedPNG, let image = frameImage {
                    frameSurfaceImage(platform: platform, image: image, frameKey: frameKey, error: platformError)
                } else {
                    ZStack(alignment: .topTrailing) {
                        LiveWebSurfaceView(
                            urlString: deepLink,
                            routeTitle: viewModel.selectedRoute?.title ?? "Route",
                            fixtureName: viewModel.fixture.rawValue,
                            theme: viewModel.appearance,
                            reloadNonce: viewModel.webReloadNonce,
                            onNavigationStateChange: { isLoading, navError in
                                viewModel.updateWebNavigationState(isLoading: isLoading, error: navError)
                            }
                        )

                        if viewModel.webIsLoading {
                            ProgressView()
                                .controlSize(.small)
                                .padding(LiveWallMetrics.spaceSM)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let err = platformError ?? viewModel.webNavigationError {
                            platformErrorBanner(err)
                        }
                    }
                }
            } else if let image = frameImage {
                frameSurfaceImage(platform: platform, image: image, frameKey: frameKey, error: platformError)
            } else if let platformError {
                platformErrorCard(platform: platform, message: platformError)
            } else {
                LiveWebSurfaceView(
                    urlString: deepLink,
                    routeTitle: viewModel.selectedRoute?.title ?? "Route",
                    fixtureName: viewModel.fixture.rawValue,
                    theme: viewModel.appearance,
                    reloadNonce: viewModel.webReloadNonce,
                    onNavigationStateChange: { isLoading, navError in
                        viewModel.updateWebNavigationState(isLoading: isLoading, error: navError)
                    }
                )
            }
        } else if (platform == .macos || platform == .linux),
                  let attachedVM = attachedVirtualMachine(for: platform) {
            #if canImport(Virtualization)
            LiveVMSurfaceView(virtualMachine: attachedVM)
                .overlay(alignment: .bottom) {
                    if let platformError {
                        platformErrorBanner(platformError)
                    }
                }
            #else
            EmptyView()
            #endif
        } else if let image = frameImage {
            frameSurfaceImage(platform: platform, image: image, frameKey: frameKey, error: platformError)
        } else if let cap = capability, LiveWallViewModel.isNotConfigured(capability: cap) {
            notConfiguredCard(platform: platform, capability: cap)
        } else if let platformError {
            platformErrorCard(platform: platform, message: platformError)
        } else {
            VStack(spacing: LiveWallMetrics.spaceSM) {
                Image(systemName: platform.symbolName)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text(viewModel.selectedRoute?.title ?? "No Route Selected")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                Text("\(viewModel.fixture.rawValue) · \(viewModel.appearance.rawValue) · \(viewModel.posture.displayName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let notes = capability?.notes {
                    Text(notes)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, LiveWallMetrics.spaceMD)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }

    private func loadedFrameImage(for platform: LivePlatform) -> NSImage? {
        guard let path = viewModel.capturedFramePaths[platform],
              !path.isEmpty,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return NSImage(data: data)
    }

    private func frameSurfaceImage(
        platform: LivePlatform,
        image: NSImage,
        frameKey: String,
        error: String?
    ) -> some View {
        let isInteractiveTapEnabled = (platform != .web && !viewModel.isPinModeEnabled)
        return GeometryReader { proxy in
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .id(frameKey)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .background(Color(nsColor: .controlBackgroundColor))
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            guard isInteractiveTapEnabled,
                                  let pixelSize = LiveSurfaceCoordinateMapper.nativePixelSize(of: image) else {
                                return
                            }
                            let tapPoint = value.location
                            let containerSize = proxy.size
                            let displayAspect = image.size
                            Task {
                                await viewModel.handleSurfaceTap(
                                    platform: platform,
                                    containerPoint: tapPoint,
                                    containerSize: containerSize,
                                    imagePixelSize: pixelSize,
                                    displayAspectSize: displayAspect
                                )
                            }
                        },
                    including: isInteractiveTapEnabled ? .gesture : .subviews
                )
                .overlay(alignment: .topLeading) {
                    if let feedback = viewModel.tapFeedbacks[platform] {
                        let fx = CGFloat(feedback.normalizedContainerPoint.x) * proxy.size.width
                        let fy = CGFloat(feedback.normalizedContainerPoint.y) * proxy.size.height
                        tapRippleDot
                            .position(x: fx, y: fy)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let error {
                        platformErrorBanner(error)
                    }
                }
        }
    }

    private var tapRippleDot: some View {
        ZStack {
            Circle()
                .fill(Color.accentColor.opacity(LiveWallMetrics.tapRippleFillOpacity))
                .frame(width: LiveWallMetrics.tapRippleRingSize, height: LiveWallMetrics.tapRippleRingSize)
                .overlay {
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: LiveWallMetrics.tapRippleBorderWidth)
                }
            Circle()
                .fill(Color.accentColor)
                .frame(width: LiveWallMetrics.tapRippleDotSize, height: LiveWallMetrics.tapRippleDotSize)
        }
    }

    private func notConfiguredCard(platform: LivePlatform, capability: LiveCapabilityStatus) -> some View {
        VStack(spacing: LiveWallMetrics.spaceSM) {
            Image(systemName: platform.symbolName)
                .font(.system(size: LiveWallMetrics.errorIconSize))
                .foregroundStyle(.secondary)
            Text("\(platform.shortTitle) Not Configured")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
            Text(capability.notes ?? "Configure a \(platform.shortTitle) runner in ~/.config/faber/runners.json to enable live capture.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(.horizontal, LiveWallMetrics.spaceMD)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func platformErrorCard(platform: LivePlatform, message: String) -> some View {
        VStack(spacing: LiveWallMetrics.spaceSM) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: LiveWallMetrics.errorIconSize))
                .foregroundStyle(.red)
            Text("\(platform.shortTitle) Capture Failed")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
                .lineLimit(5)
                .textSelection(.enabled)
                .padding(.horizontal, LiveWallMetrics.spaceMD)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.red.opacity(LiveWallMetrics.errorFillOpacity))
        .overlay {
            RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                .strokeBorder(Color.red.opacity(LiveWallMetrics.errorBorderOpacity), lineWidth: 1)
        }
    }

    private func platformErrorBanner(_ message: String) -> some View {
        HStack(spacing: LiveWallMetrics.spaceXS) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(.red)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LiveWallMetrics.spaceSM)
        .padding(.vertical, LiveWallMetrics.spaceXS)
        .background(
            Color(nsColor: .windowBackgroundColor).opacity(LiveWallMetrics.errorBannerBackdropOpacity)
        )
    }

    #if canImport(Virtualization)
    private func attachedVirtualMachine(for platform: LivePlatform) -> VZVirtualMachine? {
        viewModel.attachedVirtualMachines[platform]
    }
    #else
    private func attachedVirtualMachine(for platform: LivePlatform) -> AnyObject? {
        nil
    }
    #endif

    private func pinOverlay(for platform: LivePlatform, pins: [PinnedIssue]) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if viewModel.isPinModeEnabled {
                    Color.accentColor.opacity(LiveWallMetrics.pinOverlayTintOpacity)
                        .contentShape(Rectangle())
                        .gesture(
                            SpatialTapGesture()
                                .onEnded { value in
                                    let w = max(proxy.size.width, 1)
                                    let h = max(proxy.size.height, 1)
                                    let nx = Double(value.location.x / w)
                                    let ny = Double(value.location.y / h)
                                    viewModel.addPinnedIssue(
                                        platform: platform,
                                        normalizedX: nx,
                                        normalizedY: ny
                                    )
                                }
                        )
                }

                ForEach(Array(pins.enumerated()), id: \.element.id) { index, pin in
                    let px = CGFloat(pin.normalizedPoint.x) * proxy.size.width
                    let py = CGFloat(pin.normalizedPoint.y) * proxy.size.height
                    ZStack {
                        Circle()
                            .fill(Color.red)
                            .frame(width: LiveWallMetrics.pinMarkerSize, height: LiveWallMetrics.pinMarkerSize)
                            .overlay {
                                Circle()
                                    .strokeBorder(Color(nsColor: .textBackgroundColor), lineWidth: LiveWallMetrics.pinBorderWidth)
                            }
                            .shadow(
                                color: Color.black.opacity(LiveWallMetrics.pinShadowOpacity),
                                radius: LiveWallMetrics.pinShadowRadius
                            )
                        Text("\(index + 1)")
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }
                    .position(x: px, y: py)
                    .help("\(pin.note) \(pin.normalizedPoint.formattedLabel)")
                }
            }
        }
    }

    private func capabilityDotColor(for cap: LiveCapabilityStatus?) -> Color {
        guard let cap else { return .secondary }
        if cap.implemented && cap.available {
            if cap.platform == .harmony && cap.devices.isEmpty {
                return .orange
            }
            return .green
        }
        if cap.implemented {
            return .orange
        }
        return .secondary
    }

    private func capabilityPill(for cap: LiveCapabilityStatus?, platform: LivePlatform) -> some View {
        let label = viewModel.capabilityPillLabel(for: cap, platform: platform)
        let tint = capabilityDotColor(for: cap)

        return HStack(spacing: LiveWallMetrics.spaceXS) {
            Circle()
                .fill(tint)
                .frame(width: LiveWallMetrics.statusDotSize, height: LiveWallMetrics.statusDotSize)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, LiveWallMetrics.spaceSM)
        .padding(.vertical, LiveWallMetrics.spaceXXS)
        .background(
            tint.opacity(LiveWallMetrics.badgeFillOpacity),
            in: Capsule()
        )
    }

    // MARK: - Right Inspector: Session Telemetry & Pinned Issues

    private var telemetryInspector: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: LiveWallMetrics.sectionSpacing) {
                capabilitiesSection
                activeContextJSONSection
                pinnedIssuesSection
            }
            .padding(.top, LiveWallMetrics.spaceMD)
            .padding(.horizontal, LiveWallMetrics.spaceLG)
            .padding(.bottom, LiveWallMetrics.spaceLG)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
    }

    private var capabilitiesSection: some View {
        VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSM) {
            HStack {
                sectionHeader("Live Capabilities")
                Spacer()
                Button {
                    viewModel.refreshCapabilities()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh Live Capabilities")
                .disabled(viewModel.isRefreshingStatus)
            }

            TextField("SSH Host (empty = runners.json)", text: $viewModel.remoteHost)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .onSubmit {
                    viewModel.handleRunnerConfigChanged()
                    viewModel.refreshCapabilities()
                }

            if let error = viewModel.statusError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            if let report = viewModel.statusReport {
                ForEach(report.capabilities, id: \.platform) { cap in
                    HStack(spacing: LiveWallMetrics.spaceSM) {
                        Circle()
                            .fill(capabilityDotColor(for: cap))
                            .frame(width: LiveWallMetrics.statusDotSize, height: LiveWallMetrics.statusDotSize)
                        Text(cap.platform.shortTitle)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(viewModel.capabilityStatusLabel(for: cap))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.vertical, LiveWallMetrics.spaceXXS)
                }
            } else {
                Text(viewModel.isRefreshingStatus ? "Probing runtime adapters…" : "Click Refresh to probe adapters.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var activeContextJSONSection: some View {
        VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSM) {
            sectionHeader("Active Route & Fixture JSON")

            ScrollView([.vertical, .horizontal], showsIndicators: true) {
                Text(viewModel.activeContextJSONPreview)
                    .font(.caption2)
                    .monospaced()
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(LiveWallMetrics.spaceSM)
            }
            .frame(maxHeight: LiveWallMetrics.jsonPreviewMaxHeight)
            .background(
                Color.primary.opacity(LiveWallMetrics.codeBlockFillOpacity),
                in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
            )
        }
    }

    private var pinnedIssuesSection: some View {
        VStack(alignment: .leading, spacing: LiveWallMetrics.spaceSM) {
            HStack {
                sectionHeader("Pinned Issues (\(viewModel.pinnedIssues.count))")
                Spacer()
                if !viewModel.pinnedIssues.isEmpty {
                    Button("Clear") {
                        viewModel.clearPinnedIssues()
                    }
                    .font(.caption2)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }

            Picker("Export Format", selection: $viewModel.exportFormat) {
                ForEach(PinnedIssueExportFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            Button {
                viewModel.copyPinnedIssuesToPasteboard()
            } label: {
                Label("Export Pinned Issues", systemImage: "doc.on.clipboard")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.regular)
            .disabled(viewModel.pinnedIssues.isEmpty)

            if let feedback = viewModel.lastExportFeedback {
                Text(feedback)
                    .font(.caption2)
                    .foregroundStyle(.green)
            }

            if viewModel.pinnedIssues.isEmpty {
                Text("Toggle \"Pin Issue\" and click any live surface frame to record coordinates and notes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.pinnedIssues) { issue in
                    VStack(alignment: .leading, spacing: LiveWallMetrics.spaceXS) {
                        HStack {
                            Text("\(issue.platform.shortTitle) · \(issue.routeId)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(issue.normalizedPoint.formattedLabel)
                                .font(.caption2)
                                .monospaced()
                                .foregroundStyle(.secondary)
                            Button {
                                viewModel.removePinnedIssue(id: issue.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove Pinned Issue")
                        }

                        Text("\(issue.fixture) · \(issue.theme.rawValue) · \(issue.posture.rawValue)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        Text(issue.note)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(LiveWallMetrics.spaceSM)
                    .background(
                        Color.primary.opacity(LiveWallMetrics.cardFillOpacity),
                        in: RoundedRectangle(cornerRadius: LiveWallMetrics.radiusSM)
                    )
                }
            }
        }
    }

    // MARK: - Shared Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}
#endif
