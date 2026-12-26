import FaberPluginHostUI
import AppKit
import FaberConformance
import FaberProtocol
import SwiftUI

/// Right Inspector for the Faber Operate Workbench:
/// Hosts all Scenario & Broadcast controls (zero second toolbar row), Hover Measure readout,
/// Inspector-only Contrast row (`Unmeasured` when nil), Measured HIG Findings, Pin loop actions, and Run Ledger.
struct HIGInspectorCard: View {
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                scenarioControlsSection
                hoverMeasureSection
                contrastSection
                measuredFindingsSection
                if let activePin = selectedOrLatestPin {
                    activePinSection(pin: activePin)
                }
                designContractSection
                runLedgerSection
            }
            .padding(.top, WorkbenchMetrics.spaceMD)
            .padding(.horizontal, WorkbenchMetrics.spaceLG)
            .padding(.bottom, WorkbenchMetrics.spaceXL)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
        .transaction { $0.animation = nil }
    }

    // MARK: - Broadcast & Scenario Controls

    private var scenarioControlsSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("Scenario & Broadcast")

            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
                labeledRow("Apply screen") {
                    Picker("Screen to apply", selection: $viewModel.selectedScreenId) {
                        if viewModel.selectedScreenId.isEmpty {
                            Text(viewModel.orderedRouteIDs.isEmpty ? "No shared screen" : "Select a screen").tag("")
                        }
                        ForEach(viewModel.orderedRouteIDs, id: \.self) { routeId in
                            Text(viewModel.screenDisplayTitle(for: routeId)).tag(routeId)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }

                if !viewModel.linuxPreviewScope.isEmpty {
                    linuxPreviewControls
                } else {
                    standardScenarioControls
                }

                Divider()

                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                    Picker("Apply Scope", selection: $viewModel.applyScope) {
                        Text(ApplyScope.thisPlatform.displayName).tag(ApplyScope.thisPlatform)
                        Text(ApplyScope.visiblePeers.displayName).tag(ApplyScope.visiblePeers)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)

                    HStack(spacing: WorkbenchMetrics.spaceSM) {
                        Button {
                            Task { await viewModel.applyScenarioToScope() }
                        } label: {
                            Label(
                                viewModel.isApplyingScenario ? "Applying…" : "Apply Scenario",
                                systemImage: "play.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(viewModel.isApplyingScenario || viewModel.manifest == nil || (!(viewModel.manifest?.routes.isEmpty ?? true)
                            && !viewModel.orderedRouteIDs.contains(viewModel.selectedScreenId)))

                        Menu {
                            Button("Apply to All Targets (\(viewModel.allTargetsApplyEstimateCount))") {
                                let screen = viewModel.selectedScreenId
                                viewModel.applyScope = .allTargets
                                viewModel.selectedScreenId = screen
                                Task { await viewModel.applyScenarioToScope() }
                            }
                            .disabled(viewModel.isApplyingScenario || !viewModel.canBroadcastSelectedScreen)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .accessibilityLabel("More Apply Scope Options")
                    }

                    if let unverified = viewModel.focusedTarget?.unverifiedSettings, !unverified.isEmpty {
                        Text("Sampled only (unverified): \(unverified.joined(separator: ", "))")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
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
    }

    @ViewBuilder
    private var linuxPreviewControls: some View {
        Text("Each client requires its own GNOME Shell or KDE Plasma guest.")
            .font(.caption)
            .foregroundStyle(.secondary)
        if viewModel.orderedRouteIDs.isEmpty {
            Text("No shared screen in this selection.")
                .font(.caption)
        } else if viewModel.linuxPreviewScope.contains(where: \.needsPreviewScene) {
            Text("Apply a screen before placing pins on a reconnected client.")
                .font(.caption)
        }
        labeledRow("Viewport") {
            Picker("Viewport", selection: Binding(
                get: { viewModel.linuxViewport },
                set: { viewModel.selectedLinuxViewport = $0 }
            )) {
                ForEach(viewModel.linuxViewportOptions, id: \.self) { size in
                    Text(size.map(String.init).joined(separator: " × ")).tag(size)
                }
            }
            .labelsHidden()
            .controlSize(.small)
        }
        if viewModel.selectedAppearance == .increaseContrast {
            Text("Choose Light or Dark for this preview.")
                .font(.caption)
        }
        Picker("Appearance", selection: $viewModel.selectedAppearance) {
            Text("Light").tag(ScenarioAppearance.light)
            Text("Dark").tag(ScenarioAppearance.dark)
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
    }

    @ViewBuilder
    private var standardScenarioControls: some View {
        labeledRow("Scenario") {
            Picker("Scenario", selection: $viewModel.selectedScenarioName) {
                ForEach(viewModel.orderedScenarioOptions, id: \.self) { scenario in
                    Text(scenario).tag(scenario)
                }
            }
            .labelsHidden()
            .controlSize(.small)
        }

        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            Text("Appearance")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Picker("Appearance", selection: $viewModel.selectedAppearance) {
                ForEach(ScenarioAppearance.allCases) { appearance in
                    Text(appearance == .increaseContrast ? "Contrast" : appearance.displayName)
                        .accessibilityLabel(appearance.displayName)
                        .tag(appearance)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
        }

        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            Text("Type Scale")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Picker("Type Scale", selection: $viewModel.selectedTypeScale) {
                ForEach(ScenarioTypeScale.allCases) { scale in
                    Text(scale.displayName).tag(scale)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
        }

        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            HStack {
                Text("Locale")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                ForEach(viewModel.availableLocales.filter(\.isPinned)) { pinned in
                    Button(pinned.displayName) {
                        viewModel.selectedLocale = pinned.code
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(viewModel.selectedLocale == pinned.code ? Color.accentColor : .secondary)
                }
            }
            Picker("Locale", selection: $viewModel.selectedLocale) {
                ForEach(viewModel.availableLocales) { locale in
                    Text(locale.displayName).tag(locale.code)
                }
            }
            .labelsHidden()
            .controlSize(.small)
        }

        if viewModel.shouldDisclosePostureControl,
           let postures = viewModel.focusedTarget?.declaredFoldablePostures,
           postures.count >= 2 {
            labeledRow("Posture") {
                Picker("Posture", selection: $viewModel.selectedPosture) {
                    ForEach(postures, id: \.self) { posture in
                        Text(postureDisplayName(posture)).tag(posture)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }
        }
    }

    // MARK: - Hover Measure

    private var hoverMeasureSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("Hover Measure")

            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    if let node = viewModel.hoveredNode {
                        HStack {
                            Text(node.role)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            if !node.name.isEmpty {
                                Text("· \(node.name)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if let ref = node.ref {
                                Text(ref)
                                    .font(.caption2)
                                    .monospaced()
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        Text(String(
                            format: "x %.0f  y %.0f  w %.0f  h %.0f",
                            node.bounds.x, node.bounds.y, node.bounds.width, node.bounds.height
                        ))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                        if let gap = viewModel.hoveredSiblingGapPt {
                            Text(String(format: "Sibling gap: %.1f pt", gap))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Hover any settled frame element to measure bounds and sibling gaps.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: WorkbenchMetrics.hoverMeasureMinHeight)
            .animation(nil, value: viewModel.hoveredNode != nil)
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
    }

    // MARK: - Contrast Row (Inspector Only — Never Fake 21:1)

    private var contrastSection: some View {
        let report = viewModel.focusedTarget?.contrastReport
        let textLabel = viewModel.formattedContrastRatio(report?.minTextRatio, status: report?.contrastStatus)
        let uiLabel = viewModel.formattedContrastRatio(report?.minUIRatio, status: report?.contrastStatus)

        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("Contrast")

            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                HStack {
                    Text("Body Text")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(textLabel)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(report?.minTextRatio == nil ? Color.secondary : Color.primary)
                }
                HStack {
                    Text("UI Controls")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(uiLabel)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(report?.minUIRatio == nil ? Color.secondary : Color.primary)
                }
                if let checked = report?.checkedColorPairs {
                    Text("\(checked) flattened pair(s) sampled")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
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
    }

    // MARK: - Measured Design Findings

    private var measuredFindingsSection: some View {
        let findings = viewModel.focusedTarget?.auditReceipt?.findings ?? []
        let skipReason = viewModel.focusedTarget?.auditReceipt?.skipReason

        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack {
                sectionHeader("Design Findings (\(findings.count))")
                Spacer(minLength: 0)
                if let target = viewModel.focusedTarget, target.sessionId != nil {
                    Button {
                        Task {
                            _ = await viewModel.refreshSessionsFromDaemon(preservingErrors: true)
                            if let refreshed = viewModel.targetState(id: target.id),
                               let sid = refreshed.sessionId {
                                await viewModel.refreshInspectionAndAudit(
                                    targetId: refreshed.id,
                                    sessionId: sid,
                                    epoch: refreshed.epoch
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Re-run Design Audit")
                }
            }

            if let skipReason {
                HStack {
                    Text("Skipped: \(skipReason)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer(minLength: 0)
                }
                .padding(WorkbenchMetrics.spaceSM)
                .background(Color.orange.opacity(WorkbenchMetrics.warningFillOpacity), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
            } else if findings.isEmpty {
                Text("No measured design findings on the focused frame.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in
                    findingCard(finding)
                }
            }
        }
    }

    private func findingCard(_ finding: AuditFinding) -> some View {
        let isMuted = finding.mutedReason != nil
        let badgeColor: Color = isMuted ? .secondary : (finding.isBlocking ? .red : .orange)

        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Circle()
                    .fill(badgeColor)
                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                Text(finding.ruleId)
                    .font(.caption.weight(.semibold))
                    .monospaced()
                    .foregroundStyle(isMuted ? Color.secondary : Color.primary)
                Spacer(minLength: 0)
                Text(finding.confidence.rawValue.capitalized)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text(finding.message)
                .font(.caption)
                .foregroundStyle(isMuted ? Color.secondary : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let muted = finding.mutedReason {
                Text("Suppressed: \(muted)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let fix = finding.nativeFix, !fix.isEmpty {
                Text("Fix: \(fix)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(WorkbenchMetrics.spaceSM)
        .background(
            badgeColor.opacity(WorkbenchMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
        )
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                .strokeBorder(badgeColor.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        }
    }

    // MARK: - Active Smart Pin & Before/After Loop

    private var selectedOrLatestPin: PinRecord? {
        guard let target = viewModel.focusedTarget else { return nil }
        let pins = viewModel.visiblePins(for: target)
        if let id = viewModel.selectedPinId, let matched = pins.first(where: { $0.pinId == id }) {
            return matched
        }
        return pins.first
    }

    private func activePinSection(pin: PinRecord) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("Smart Pin")

            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                HStack {
                    Text(pin.node?.ref ?? "Area / Human Taste")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if let verify = pin.verifyState {
                        Text(PinVerifyBadge.title(verify))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(verify == .cleared ? Color.green : Color.orange)
                            .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                            .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                            .background(
                                (verify == .cleared ? Color.green : Color.orange).opacity(WorkbenchMetrics.badgeFillOpacity),
                                in: Capsule()
                            )
                            .accessibilityLabel("Re-verify \(PinVerifyBadge.title(verify))")
                    }
                }

                HStack(alignment: .top, spacing: WorkbenchMetrics.spaceSM) {
                    pinCropColumn(title: "Before", path: pin.nodeCrop, sha: pin.beforeSha256)
                    pinCropColumn(title: "After", path: Self.resolvedAfterCropPath(for: pin), sha: pin.afterSha256)
                }

                if let note = pin.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Button {
                        _ = viewModel.copyAgentBrief(for: pin)
                    } label: {
                        Label("Copy Brief", systemImage: "doc.on.clipboard")
                    }
                    .controlSize(.small)

                    Button("Re-verify") {
                        Task { await viewModel.reverifyPin(id: pin.pinId) }
                    }
                    .controlSize(.small)

                    Spacer(minLength: 0)

                    if pin.status == .open {
                        Button("Resolve") {
                            viewModel.resolvePin(id: pin.pinId)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else {
                        Text("Resolved")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }

                if let feedback = viewModel.lastPinFeedback {
                    Text(feedback)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
    }

    // MARK: - Design Contract v1 (Read-Only)

    private var designContractSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack {
                sectionHeader("Design Contract v1")
                Spacer(minLength: 0)
                Button {
                    Task { await viewModel.refreshDesignContractStatus() }
                } label: {
                    if viewModel.isLoadingDesignStatus {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isLoadingDesignStatus)
                .help("Refresh read-only Design Contract v1 status and lease state")
                .accessibilityLabel("Refresh Design Contract Status")
            }

            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                if let describe = viewModel.designDescribeReceipt {
                    let enabledOps = describe.operations?.filter(\.enabled).count ?? 0
                    labeledValueRow("Profile", value: describe.profile?.rawValue ?? "default")
                    labeledValueRow("Enabled Ops", value: "\(enabledOps)")
                }
                if let status = viewModel.designStatusReceipt {
                    labeledValueRow("Status", value: status.currentSessionStatus ?? status.status)
                    if let owner = status.ownerId {
                        labeledValueRow("Lease Owner", value: owner)
                    }
                    if let writer = status.writerId {
                        labeledValueRow("Writer", value: writer)
                    }
                    if let epoch = status.epoch, let gen = status.leaseGeneration {
                        labeledValueRow("Epoch / Gen", value: "\(epoch) / \(gen)")
                    }
                    if status.frozen == true {
                        Text("Lease frozen")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    } else if status.expired == true {
                        Text("Lease expired")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    if let job = status.job {
                        labeledValueRow("Active Job", value: "\(job.jobId) (\(job.state.rawValue))")
                    }
                } else if let err = viewModel.designStatusError, !err.isEmpty {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    Text("Click refresh to inspect read-only Design Contract v1 status and active leases.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
    }

    private func labeledValueRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value)
                .font(.caption2.monospaced().weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    // MARK: - Run Ledger

    private var runLedgerSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("Run Ledger (\(viewModel.runLedger.count))")

            if viewModel.runLedger.isEmpty {
                Text("Matrix and design audit runs appear here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.runLedger.prefix(5)) { entry in
                    let current = entry.currentSummary
                    HStack(spacing: WorkbenchMetrics.spaceSM) {
                        Text(current.verdict)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(current.verdict == "PASS" ? Color.green : Color.orange)
                        Text(current.verdict == entry.verdict ? current.detail : "Originally \(entry.verdict) · \(current.detail)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if entry.count > 1 {
                            Text("×\(entry.count)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, WorkbenchMetrics.spaceXS)
                                .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity), in: Capsule())
                        }
                        Spacer(minLength: 0)
                        let rel = Self.relativeTimestamp(for: entry.timestamp)
                        if !rel.isEmpty {
                            Text(rel)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, WorkbenchMetrics.spaceXXS)
                }
            }
        }
    }

    static func relativeTimestamp(for isoString: String, now: Date = Date()) -> String {
        guard !isoString.isEmpty else { return "" }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let parsed = iso.date(from: isoString) ?? ISO8601DateFormatter().date(from: isoString)
        guard let date = parsed else { return "" }
        if abs(now.timeIntervalSince(date)) < 5 {
            return "just now"
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }

    private func labeledRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            content()
        }
    }

    private func postureDisplayName(_ posture: FaberPosture) -> String {
        switch posture {
        case .desktop: "Desktop"
        case .phone: "Phone"
        case .tablet: "Tablet"
        case .folded: "Folded"
        case .halfOpen: "Half-Open"
        case .unfolded: "Unfolded"
        }
    }

    static func resolvedAfterCropPath(for pin: PinRecord) -> String? {
        HostPolicy.afterCrop(pin.nodeCrop, digest: pin.afterSha256)
    }

    private func pinCropColumn(title: String, path: String?, sha: String?) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Group {
                if let path, let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let image = NSImage(data: data) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Text(sha.map { String($0.prefix(WorkbenchMetrics.shaPrefixLength)) } ?? "Pending")
                        .font(.caption2)
                        .monospaced()
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: WorkbenchMetrics.pinCropThumbHeight)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
        }
        .frame(maxWidth: .infinity)
    }
}
