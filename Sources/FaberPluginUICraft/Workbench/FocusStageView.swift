import FaberPluginHostUI
import AppKit
import FaberProtocol
import SwiftUI

/// `⌘1` Focus Stage Lens:
/// One large interactive tile + quiet filmstrip of same-device-class peers showing settled stills.
/// Supports `Space` frame hold, inline `Wake` over last good frame, Fit vs `1:1`, radio overlays (`0..3`),
/// and frozen Review Diff mode (`Split Wipe` + `Onion-Skin` + `Heatmap` + `Structural Bounds`).
struct FocusStageView: View {
    @Bindable var viewModel: WorkbenchViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewportReadouts: [String: String] = [:]

    var body: some View {
        VStack(spacing: WorkbenchMetrics.spaceMD) {
            if let guidance = viewModel.liveRuntimeGuidanceBanner {
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(guidance)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        viewModel.liveRuntimeGuidanceBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .help("Dismiss runtime guidance")
                    .accessibilityLabel("Dismiss runtime guidance")
                }
                .padding(.horizontal, WorkbenchMetrics.spaceMD)
                .padding(.vertical, WorkbenchMetrics.spaceSM)
                .background(
                    Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                )
            }

            if viewModel.activeDiffState != nil {
                ReviewDiffOverlay(viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let target = viewModel.focusedTarget {
                focusedTileCard(target: target)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.manifest == nil {
                GetStartedView(
                    healthModel: viewModel.healthModel,
                    onOpenProject: { viewModel.isShowingProjectImporter = true },
                    onOpenHealthDoctor: {
                        viewModel.healthModel.open(tab: .daemon, projectDir: viewModel.projectURL?.path)
                    }
                )
            } else {
                ContentUnavailableView(
                    "Not configured in faber.yaml",
                    systemImage: "macwindow",
                    description: Text("Add a target entry in faber.yaml to inspect this platform.")
                )
            }

            if !viewModel.focusPeerTargets.isEmpty {
                peerFilmstrip
            }
        }
        .padding(.horizontal, WorkbenchMetrics.spaceLG)
        .padding(.top, WorkbenchMetrics.spaceLG)
        .padding(.bottom, bottomHUDClearance)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transaction { $0.animation = nil }
    }

    private var bottomHUDClearance: CGFloat {
        WorkbenchMetrics.spaceLG + WorkbenchMetrics.stageHUDReservedHeight
    }

    // MARK: - Focused Interactive Tile

    private func focusedTileCard(target: WorkbenchTargetState) -> some View {
        let targetPins = viewModel.visiblePins(for: target)
        let pinPopoverBinding = Binding(
            get: { viewModel.pendingPinDraft?.targetId == target.id },
            set: { presented in
                if !presented && viewModel.pendingPinDraft?.targetId == target.id {
                    viewModel.pendingPinDraft = nil
                }
            }
        )

        return VStack(spacing: 0) {
            let statusWord = viewModel.effectiveStatusWord(for: target)
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Circle()
                    .fill(statusWord.badgeColor)
                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                Text(viewModel.quietTileHeader(for: target.id))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let readout = viewportReadouts[target.id] {
                    Text(readout)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if viewModel.isLiveFrameHeld {
                    Text("Frozen (Space)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
                StageScaleModeToggle(scaleMode: $viewModel.scaleMode)
                TargetHeaderLifecycleControls(target: target, viewModel: viewModel)
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .frame(height: WorkbenchMetrics.headerHeight)
            .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity))

            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: WorkbenchMetrics.hairlineWidth)

            let hasFrame = target.lastGoodFrame != nil || loadFallbackImage(path: target.fallbackImagePath) != nil
            MediaSocketFrameView(
                platform: target.platform,
                targetTitle: target.displayTitle,
                frame: target.lastGoodFrame,
                fallbackImage: loadFallbackImage(path: target.fallbackImagePath),
                statusWord: statusWord,
                scaleMode: viewModel.scaleMode,
                overlayMode: viewModel.inspectionOverlay,
                isApplying: target.isApplying,
                isAsleep: target.isAsleep,
                isBusy: target.isBusy || target.waitingForFirstFrame,
                busyLabel: target.busyLabel,
                needsProvisioning: target.needsProvisioning && !viewModel.isRemoteTarget(target),
                isRemote: viewModel.isRemoteTarget(target),
                remediationMessage: target.runtimeRemediation,
                errorMessage: target.lastError,
                isHeld: viewModel.isLiveFrameHeld,
                isPinModeEnabled: viewModel.isPinModeEnabled,
                observation: target.latestObservation,
                hoveredNode: viewModel.hoveredNode,
                pins: targetPins,
                emptyMessage: "Start a live \(target.displayTitle) session via faberd.",
                onWake: {
                    Task { await viewModel.startTarget(target.id) }
                },
                onStart: {
                    Task { await viewModel.startTarget(target.id) }
                },
                onProvision: viewModel.isRemoteTarget(target) ? nil : {
                    Task { await viewModel.provisionTarget(target.id) }
                },
                onHoverNormalized: { point in
                    viewModel.updateHover(normalizedX: point?.0, normalizedY: point?.1, for: target.id)
                },
                onPinTap: { nx, ny in
                    Task { await viewModel.placePin(targetId: target.id, normalizedX: nx, normalizedY: ny) }
                },
                inputSource: viewModel.previewInputSource(for: target.id),
                onGuestKeyFocus: viewModel.guestKeyFocus,
                onPreviewInput: { action, source in viewModel.enqueuePreviewInput(action, from: source) },
                onViewportReadoutChange: { readout in
                    if let readout {
                        if viewportReadouts[target.id] != readout {
                            viewportReadouts[target.id] = readout
                        }
                    } else if viewportReadouts[target.id] != nil {
                        viewportReadouts.removeValue(forKey: target.id)
                    }
                }
            )
            .consoleSurface(target: target, viewModel: viewModel)
            .frame(minHeight: WorkbenchMetrics.focusStageMinHeight)

            if target.lastError != nil && (hasFrame || target.appMismatchMessage != nil) {
                TargetErrorBannerView(target: target, viewModel: viewModel)
            } else if target.lastError == nil && !hasFrame && !target.isRunning {
                let readiness = viewModel.targetReadinessKind(for: target)
                if !readiness.canStartWithoutSetup && readiness != .offline {
                    TargetReadinessActionBar(target: target, readiness: readiness, viewModel: viewModel)
                }
            }
        }
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
        )
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                .strokeBorder(
                    viewModel.isPinModeEnabled
                        ? Color.accentColor
                        : Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                    lineWidth: WorkbenchMetrics.borderWidth
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
        .popover(
            isPresented: pinPopoverBinding,
            attachmentAnchor: .point(
                UnitPoint(
                    x: min(
                        max(viewModel.pendingPinDraft?.nx ?? WorkbenchMetrics.pinPopoverAnchorDefaultX, WorkbenchMetrics.pinPopoverAnchorMinX),
                        WorkbenchMetrics.pinPopoverAnchorMaxX
                    ),
                    y: min(
                        max(viewModel.pendingPinDraft?.ny ?? WorkbenchMetrics.pinPopoverAnchorDefaultY, WorkbenchMetrics.pinPopoverAnchorMinY),
                        WorkbenchMetrics.pinPopoverAnchorMaxY
                    )
                )
            ),
            arrowEdge: .bottom
        ) {
            PinConfirmPopover(viewModel: viewModel)
                .frame(width: WorkbenchMetrics.pinPopoverWidth, height: WorkbenchMetrics.pinPopoverHeight)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("faber.workbench.pin-confirm-popover")
        }
    }

    // MARK: - Quiet Same-Class Peer Filmstrip

    private var peerFilmstrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: WorkbenchMetrics.spaceMD) {
                ForEach(viewModel.focusPeerTargets) { peer in
                    Button {
                        if reduceMotion {
                            viewModel.focusTarget(peer.id)
                        } else {
                            withAnimation(.snappy) {
                                viewModel.focusTarget(peer.id)
                            }
                        }
                    } label: {
                        let peerStatus = viewModel.effectiveStatusWord(for: peer)
                        let peerImage = peer.lastGoodFrame?.image ?? loadFallbackImage(path: peer.fallbackImagePath)
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                            ZStack {
                                if let peerImage {
                                    Image(nsImage: peerImage)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                } else {
                                    Image(systemName: peer.platform.symbolName)
                                        .font(.title3)
                                        .foregroundStyle(.secondary)
                                }

                                if peer.isAsleep {
                                    Color(nsColor: .windowBackgroundColor).opacity(WorkbenchMetrics.asleepScrimOpacity)
                                    Label("Wake", systemImage: "power")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, WorkbenchMetrics.spaceSM)
                                        .padding(.vertical, WorkbenchMetrics.spaceXXS)
                                        .background(.regularMaterial, in: Capsule())
                                }
                            }
                            .frame(
                                width: WorkbenchMetrics.filmstripTileWidth,
                                height: WorkbenchMetrics.filmstripTileHeight
                            )
                            .background(
                                Color(nsColor: .controlBackgroundColor),
                                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))

                            HStack(spacing: WorkbenchMetrics.spaceXS) {
                                Circle()
                                    .fill(peerStatus.badgeColor)
                                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                                Text(viewModel.filmstripCaption(for: peer.id))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .frame(width: WorkbenchMetrics.filmstripTileWidth, alignment: .leading)
                        }
                        .frame(width: WorkbenchMetrics.filmstripTileWidth)
                        .padding(WorkbenchMetrics.spaceSM)
                        .background(
                            Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Promote \(peer.displayTitle) to Focus")
                }
            }
        }
        .frame(height: WorkbenchMetrics.filmstripHeight)
    }

    private func loadFallbackImage(path: String?) -> NSImage? {
        guard let path, !path.isEmpty, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return NSImage(data: data)
    }
}

/// Shared compact `.controlSize(.mini)` Fit / 1:1 Scale toggle positioned in stage canvas headers.
struct StageScaleModeToggle: View {
    @Binding var scaleMode: StageScaleMode

    var body: some View {
        Picker("Scale", selection: $scaleMode) {
            Text("Fit").tag(StageScaleMode.fit)
            Text("1:1").tag(StageScaleMode.oneToOne)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.mini)
        .frame(width: WorkbenchMetrics.scalePickerWidth)
        .help(scaleMode == .oneToOne ? "Showing 1:1 pixel scale" : "Scaling frame to fit canvas")
        .accessibilityLabel("Stage Scale Mode")
    }
}

/// Shared compact `.controlSize(.mini)` lifecycle controls for stage card headers.
struct TargetHeaderLifecycleControls: View {
    let target: WorkbenchTargetState
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        HStack(spacing: WorkbenchMetrics.spaceXS) {
            if target.isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .help(target.busyLabel ?? "Working on \(target.displayTitle)…")
                    .accessibilityLabel(target.busyLabel ?? "Working on \(target.displayTitle)")
            } else if target.sessionId == nil {
                if target.needsProvisioning && !viewModel.isRemoteTarget(target) {
                    Button {
                        Task { await viewModel.provisionTarget(target.id) }
                    } label: {
                        Label("Provision", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Provision \(target.displayTitle) Runtime")
                    .accessibilityLabel("Provision \(target.displayTitle)")
                } else {
                    Button {
                        Task { await viewModel.startTarget(target.id) }
                    } label: {
                        Label("Start", systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Start \(target.displayTitle)")
                    .accessibilityLabel("Start \(target.displayTitle)")
                }
            } else {
                Button {
                    Task { await viewModel.restartTarget(target.id) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .help("Restart \(target.displayTitle)")
                .accessibilityLabel("Restart \(target.displayTitle)")

                Button {
                    Task { await viewModel.stopTarget(target.id) }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.caption2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .help("Stop \(target.displayTitle)")
                .accessibilityLabel("Stop \(target.displayTitle)")
            }
        }
    }
}

/// Shared collapsible, copyable technical detail disclosure for raw error diagnostics.
struct TechnicalDetailsDisclosure: View {
    let details: String
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup("Technical Details", isExpanded: $isExpanded) {
            HStack(alignment: .top, spacing: WorkbenchMetrics.spaceXS) {
                Text(details)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(details, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
                .help("Copy technical details")
                .accessibilityLabel("Copy technical details")
            }
            .padding(.top, WorkbenchMetrics.spaceXXS)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

/// Renders `viewModel.daemonError` exactly once above the stage lens switcher.
struct DaemonErrorBannerView: View {
    let rawError: String
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        let presentation = FaberErrorCatalog.describe(rawError)
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                    Text(presentation.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(presentation.summary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(WorkbenchMetrics.compactLineLimit)
                }
                Spacer(minLength: 0)
                Button("Reconnect") {
                    Task { await viewModel.connectAndSyncWithDaemon() }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                Button("Onboarding & Health") {
                    viewModel.healthModel.open(tab: .daemon, projectDir: viewModel.projectURL?.path)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                Button {
                    viewModel.daemonError = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .help("Dismiss daemon error")
                .accessibilityLabel("Dismiss daemon error")
            }
            if let details = presentation.technicalDetails, !details.isEmpty {
                TechnicalDetailsDisclosure(details: details)
            }
        }
        .padding(.horizontal, WorkbenchMetrics.spaceMD)
        .padding(.vertical, WorkbenchMetrics.spaceSM)
        .background(
            Color.orange.opacity(WorkbenchMetrics.badgeFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
        )
    }
}

/// Subtle banner surfaced when `faberd` has live sessions belonging to a different project manifest.
struct ForeignProjectSessionsBannerView: View {
    @Bindable var viewModel: WorkbenchViewModel
    var onSwitchProject: ((URL) -> Void)? = nil

    var body: some View {
        if let text = viewModel.foreignProjectSessionsBannerText() {
            let distinctPaths = Array(Set(viewModel.foreignProjectSessions.compactMap(\.manifestPath).filter { !$0.isEmpty }))
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(WorkbenchMetrics.compactLineLimit)
                Spacer(minLength: 0)
                if distinctPaths.count == 1,
                   let targetPath = distinctPaths.first,
                   let onSwitchProject,
                   viewModel.canReplaceReview {
                    Button("Switch") {
                        onSwitchProject(URL(fileURLWithPath: targetPath))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                Button(viewModel.foreignProjectSessions.count == 1 ? "Stop" : "Stop All") {
                    Task { await viewModel.stopAllForeignSessions() }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.vertical, WorkbenchMetrics.spaceXS)
            .background(
                Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
            )
            .overlay {
                RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
            }
        }
    }
}

/// Calm pre-click readiness bar shown beneath an unconfigured or unready target tile
/// so users get actionable guidance instead of firing doomed `-32003` RPCs.
struct TargetReadinessActionBar: View {
    let target: WorkbenchTargetState
    let readiness: TargetReadinessKind
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            TargetReadinessBadge(kind: readiness, compact: false)
            Text(target.runtimeRemediation ?? defaultHint)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(WorkbenchMetrics.compactLineLimit)
            Spacer(minLength: 0)
            Button("Onboarding & Health") {
                let tab: HealthDoctorTab = readiness == .configWarning ? .projectErrors : .localVMs
                viewModel.healthModel.open(tab: tab, projectDir: viewModel.projectURL?.path)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, WorkbenchMetrics.spaceMD)
        .padding(.vertical, WorkbenchMetrics.spaceSM)
        .background(readiness.tone.swiftUIColor.opacity(WorkbenchMetrics.cardFillOpacity))
    }

    private var defaultHint: String {
        switch readiness {
        case .needsSetup: "\(target.displayTitle) isn't set up on this Mac yet."
        case .configWarning: "Check \(target.displayTitle) configuration in faber.yaml."
        case .degraded: "\(target.displayTitle) needs attention before running checks."
        case .incompatible: "\(target.displayTitle) runtime version is incompatible."
        case .live, .ready, .remoteReady, .offline: ""
        }
    }
}

/// Shared inline error banner with plain-English copy, Retry / Provision actions, and collapsible details.
struct TargetErrorBannerView: View {
    let target: WorkbenchTargetState
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        if let error = target.lastError {
            let presentation = FaberErrorCatalog.describe(error, platform: target.platform)
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                HStack(spacing: WorkbenchMetrics.spaceXS) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(presentation.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(presentation.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(WorkbenchMetrics.compactLineLimit)
                    }
                    Spacer(minLength: 0)
                    if target.needsProvisioning && !viewModel.isRemoteTarget(target) {
                        Button("Provision") {
                            Task { await viewModel.provisionTarget(target.id) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(target.isBusy)
                    }
                    Button("Retry") {
                        Task { await viewModel.startTarget(target.id) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(target.isBusy)
                }
                if let details = presentation.technicalDetails, !details.isEmpty {
                    TechnicalDetailsDisclosure(details: details)
                }
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.vertical, WorkbenchMetrics.spaceXS)
            .background(Color.red.opacity(WorkbenchMetrics.errorFillOpacity))
        }
    }
}
