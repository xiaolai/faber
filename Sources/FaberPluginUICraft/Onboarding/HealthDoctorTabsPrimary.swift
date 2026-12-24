import FaberProtocol
import FaberRuntime
import SwiftUI

// MARK: - Tab 1: Health & Daemon (Layer 1)

struct HealthDaemonTabView: View {
    @Bindable var healthModel: HealthDoctorModel
    let projectDir: String?

    private var daemon: DoctorDaemonLayer? {
        healthModel.doctorReport?.layers?.daemonIpcShm
    }

    private var vms: DoctorLocalVMsLayer? {
        healthModel.doctorReport?.layers?.localVmsAndEmulators
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceLG) {
                summaryHeaderCard
                daemonDetailsCard
                if let vms {
                    hostCapacityCard(vms)
                }
                if let fixes = healthModel.doctorReport?.fixesApplied, !fixes.isEmpty {
                    fixesAppliedCard(fixes)
                }
                actionsBar
                if let findings = healthModel.doctorReport?.findings, !findings.isEmpty {
                    findingsCard(findings)
                }
            }
            .padding(HealthDoctorMetrics.spaceXL)
        }
    }

    private var summaryHeaderCard: some View {
        HStack(spacing: HealthDoctorMetrics.spaceMD) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Text(HealthDoctorModel.tierDisplayTitle(healthModel.readinessTier))
                        .font(.title3.weight(.semibold))
                    if healthModel.allowHostWindow {
                        HealthStatusBadge(label: "Host Window Active", tone: .warning)
                    } else {
                        HealthStatusBadge(label: "Isolated VM Mode", tone: .ready)
                    }
                }
                Text(healthModel.checklistSummaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
            let counts = healthModel.readinessCounts
            VStack(alignment: .trailing, spacing: HealthDoctorMetrics.spaceXXS) {
                Text("\(counts.ready)/\(counts.total)")
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(counts.ready == counts.total ? Color.green : Color.primary)
                Text("Platforms Ready")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(HealthDoctorMetrics.spaceLG)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(HealthDoctorMetrics.cardBorderOpacity),
                    lineWidth: HealthDoctorMetrics.hairlineWidth
                )
        }
    }

    private var daemonDetailsCard: some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceMD) {
            Text("Daemon, IPC & State Hygiene")
                .font(.headline)

            if let daemon {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: HealthDoctorMetrics.spaceSM),
                        count: HealthDoctorMetrics.daemonGridColumns
                    ),
                    spacing: HealthDoctorMetrics.spaceSM
                ) {
                    metricTile(
                        title: "Companion Daemon",
                        value: daemon.running ? "Running" : "Offline",
                        detail: daemon.mode.capitalized,
                        tone: daemon.running ? .ready : .warning
                    )
                    metricTile(
                        title: "Version Drift",
                        value: daemon.versionDrift ? "Drift Detected" : "Aligned",
                        detail: "CLI \(daemon.cliVersion) · Daemon \(daemon.daemonVersion ?? "n/a")",
                        tone: daemon.versionDrift ? .warning : .ready
                    )
                    metricTile(
                        title: "IPC Sockets",
                        value: (daemon.socketHealthy && daemon.mediaSocketHealthy) ? "Healthy" : "Check",
                        detail: "Control \(daemon.socketHealthy ? "OK" : "down") · Media \(daemon.mediaSocketHealthy ? "OK" : "down")",
                        tone: (daemon.socketHealthy && daemon.mediaSocketHealthy) ? .ready : .warning
                    )
                    metricTile(
                        title: "Shared Memory",
                        value: daemon.shmHealthy ? "Clean" : "Attention",
                        detail: "\(daemon.reviewShmOrphans) orphan region\(daemon.reviewShmOrphans == 1 ? "" : "s")",
                        tone: (daemon.shmHealthy && daemon.reviewShmOrphans == 0) ? .ready : .warning
                    )
                    metricTile(
                        title: "Writer Lease",
                        value: daemon.writerLeaseOwner == "faberd" ? "faberd" : daemon.writerLeaseOwner,
                        detail: "\(daemon.staleLocks) stale lock\(daemon.staleLocks == 1 ? "" : "s")",
                        tone: daemon.staleLocks == 0 ? .ready : .warning
                    )
                    metricTile(
                        title: "State Hygiene",
                        value: daemon.workbenchStatePolluted ? "Temp Path Found" : "Clean",
                        detail: daemon.workbenchStatePolluted ? "Run Safe Fixes to clean" : "No temp test pollution",
                        tone: daemon.workbenchStatePolluted ? .warning : .ready
                    )
                }

                if let warning = daemon.warning, !warning.isEmpty {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("Click Refresh to inspect daemon health, sockets, and state hygiene.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(HealthDoctorMetrics.spaceLG)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(HealthDoctorMetrics.cardBorderOpacity),
                    lineWidth: HealthDoctorMetrics.hairlineWidth
                )
        }
    }

    private func hostCapacityCard(_ vms: DoctorLocalVMsLayer) -> some View {
        HStack(spacing: HealthDoctorMetrics.spaceLG) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                Text("Host Capacity")
                    .font(.subheadline.weight(.semibold))
                Text("Architecture: \(vms.hostArch) · \(vms.activeVMs) active VM\(vms.activeVMs == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
            VStack(alignment: .trailing, spacing: HealthDoctorMetrics.spaceXXS) {
                Text(HealthDoctorModel.formatBytes(vms.diskFreeBytes) + " free")
                    .font(.callout.weight(.semibold).monospacedDigit())
                Text("Memory ceiling: \(HealthDoctorModel.formatBytes(vms.memoryCeilingBytes))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(HealthDoctorMetrics.spaceMD)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
    }

    private func fixesAppliedCard(_ fixes: [DoctorFixAction]) -> some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXS) {
            Text("Recent Safe Fixes")
                .font(.subheadline.weight(.semibold))
            ForEach(fixes, id: \.id) { fix in
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Image(systemName: fix.applied ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(fix.applied ? Color.green : Color.secondary)
                    Text(fix.description)
                        .font(.caption)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if let backup = fix.backupPath, !backup.isEmpty {
                        Text("Backed up")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(HealthDoctorMetrics.spaceMD)
        .background(
            Color.green.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
    }

    private var actionsBar: some View {
        HStack(spacing: HealthDoctorMetrics.spaceSM) {
            Button {
                Task { await healthModel.runSafeFixes(projectDir: projectDir) }
            } label: {
                Label(
                    healthModel.isApplyingSafeFixes ? "Fixing…" : "Run Safe Fixes",
                    systemImage: "wrench.and.screwdriver"
                )
            }
            .buttonStyle(.borderedProminent)
            .disabled(healthModel.isApplyingSafeFixes)

            Button {
                Task { await healthModel.runDeepProbe(projectDir: projectDir) }
            } label: {
                Label(
                    healthModel.isRunningDeepProbe ? "Probing…" : "Deep Probe",
                    systemImage: "waveform.path.ecg"
                )
            }
            .buttonStyle(.bordered)
            .disabled(healthModel.isRunningDeepProbe)

            Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)

            Toggle("Show Technical Details", isOn: $healthModel.showTechnicalDetails)
                .toggleStyle(.checkbox)
                .font(.caption)

            Button {
                healthModel.copyDiagnosticReport()
            } label: {
                Label(
                    healthModel.copiedDiagnostics ? "Copied" : "Copy Diagnostic Report",
                    systemImage: healthModel.copiedDiagnostics ? "checkmark" : "doc.on.doc"
                )
            }
            .buttonStyle(.bordered)
            .disabled(healthModel.doctorReport == nil)
        }
    }

    private func findingsCard(_ findings: [String]) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXS) {
                Text("Summary Findings (\(findings.count))")
                    .font(.subheadline.weight(.semibold))
                ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in
                    let described = FaberErrorCatalog.describe(finding)
                    VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                        Text(described.title)
                            .font(.caption.weight(.medium))
                        Text(described.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if healthModel.showTechnicalDetails {
                            Text(finding)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, HealthDoctorMetrics.spaceXXS)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(HealthDoctorMetrics.spaceMD)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(HealthDoctorMetrics.cardBorderOpacity),
                    lineWidth: HealthDoctorMetrics.hairlineWidth
                )
        }
    }

    private func metricTile(title: String, value: String, detail: String, tone: QuickCheckTone) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                HStack(spacing: HealthDoctorMetrics.spaceXS) {
                    Circle()
                        .fill(tone.swiftUIColor)
                        .frame(width: HealthDoctorMetrics.statusDotSize, height: HealthDoctorMetrics.statusDotSize)
                    Text(title)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text(value)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(HealthDoctorMetrics.singleLine)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(HealthDoctorMetrics.compactLineLimit)
            }
            Spacer(minLength: 0)
        }
        .padding(HealthDoctorMetrics.spaceSM)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
        )
    }
}

// MARK: - Tab 2: Local VMs & Emulators (Layer 2)

struct HealthLocalVMsTabView: View {
    @Bindable var healthModel: HealthDoctorModel
    let projectDir: String?

    private var orderedPlatforms: [FaberPlatform] {
        [.web, .macos, .ios, .android, .windows, .linux, .harmony]
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceMD) {
                HStack {
                    VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                        Text("Local VMs & Emulators")
                            .font(.headline)
                        Text("Existing local tools and caches are detected before any download. Remote SSH runners are labeled separately and never claim local VM teardown.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                    if let free = healthModel.doctorReport?.layers?.localVmsAndEmulators?.diskFreeBytes {
                        Text("Disk Free: \(HealthDoctorModel.formatBytes(free))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(orderedPlatforms, id: \.rawValue) { platform in
                    platformRow(platform)
                }
            }
            .padding(HealthDoctorMetrics.spaceXL)
        }
    }

    private func platformRow(_ platform: FaberPlatform) -> some View {
        let report = healthModel.doctorReport?.platforms.first { $0.platform == platform }
        let statusRaw = report?.status ?? AttestationStatus.needsSetup.rawValue
        let tone = HealthDoctorModel.statusTone(statusRaw)
        let artifacts = healthModel.cachedArtifacts(for: platform)
        let download = healthModel.activeDownload(for: platform)
        let estimatedBytes = healthModel.estimatedDownloadBytes(for: platform)
        let isVerifying = healthModel.verifyingPlatform == platform

        return VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            HStack(spacing: HealthDoctorMetrics.spaceMD) {
                ZStack {
                    RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
                        .fill(tone.swiftUIColor.opacity(HealthDoctorMetrics.pillFillOpacity))
                    Image(systemName: platform.symbolName)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tone.swiftUIColor)
                }
                .frame(width: HealthDoctorMetrics.platformIconSize, height: HealthDoctorMetrics.platformIconSize)

                VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                    HStack(spacing: HealthDoctorMetrics.spaceSM) {
                        Text(platform.displayTitle)
                            .font(.callout.weight(.semibold))
                        HealthStatusBadge(label: HealthDoctorModel.humanStatusLabel(statusRaw), tone: tone)
                        if report?.transport == "ssh" {
                            HealthStatusBadge(label: "Remote Runner", tone: .remote)
                        }
                    }

                    if let report, let remediation = report.remediation, !remediation.isEmpty,
                       !HealthDoctorModel.isHealthyStatus(report.status) {
                        Text(remediation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(HealthDoctorMetrics.compactLineLimit)
                    } else if let host = report?.hostRef, !host.isEmpty {
                        Text("Paired SSH runner: \(host)\(report?.helperVersion.map { " · Helper v\($0)" } ?? "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !artifacts.isEmpty {
                        Text(artifacts.prefix(2).map(\.detail).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(HealthDoctorMetrics.compactLineLimit)
                    } else {
                        Text("Estimated download if setting up locally: \(HealthDoctorModel.formatBytes(estimatedBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)

                if estimatedBytes > 0 && !HealthDoctorModel.isHealthyStatus(statusRaw) && report?.transport != "ssh" {
                    Text(HealthDoctorModel.formatBytes(estimatedBytes))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button {
                    Task { await healthModel.verifyPlatform(platform, projectDir: projectDir) }
                } label: {
                    if isVerifying {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Verify")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(healthModel.verifyingPlatform != nil)
            }

            if let download {
                let total = max(download.totalBytes ?? 1, 1)
                let fraction = min(1.0, Double(download.bytesDownloaded) / Double(total))
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    ProgressView(value: fraction)
                        .frame(maxWidth: .infinity)
                    Text("\(HealthDoctorModel.formatBytes(download.bytesDownloaded)) / \(HealthDoctorModel.formatBytes(download.totalBytes ?? 0))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if healthModel.showTechnicalDetails, let report {
                HStack(spacing: HealthDoctorMetrics.spaceMD) {
                    Text("scope: \(report.attestationScope)")
                    Text("localTeardown: \(report.verifiedLocalTeardown ? "true" : "false")")
                    if !report.checksPassed.isEmpty {
                        Text("passed: \(report.checksPassed.joined(separator: ", "))")
                    }
                    if !report.checksPending.isEmpty {
                        Text("pending: \(report.checksPending.joined(separator: ", "))")
                    }
                }
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
            }
        }
        .padding(HealthDoctorMetrics.spaceMD)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(HealthDoctorMetrics.cardBorderOpacity),
                    lineWidth: HealthDoctorMetrics.hairlineWidth
                )
        }
    }
}

// MARK: - Tab 3: LAN & Helpers (Layer 3)

struct HealthLANHelpersTabView: View {
    @Bindable var healthModel: HealthDoctorModel

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceLG) {
                discoveredSection
                manualAddSection
                configuredSection
            }
            .padding(HealthDoctorMetrics.spaceXL)
        }
    }

    private var discoveredSection: some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            HStack {
                VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                    Text("Discovered LAN & SSH Peers")
                        .font(.headline)
                    Text("Bonjour, SSH config, and Tailscale peers are listed read-only and never auto-connected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                Button {
                    Task { await healthModel.scanLANPeers() }
                } label: {
                    Label(
                        healthModel.isScanningLAN ? "Scanning…" : "Scan Network",
                        systemImage: "arrow.clockwise"
                    )
                }
                .buttonStyle(.bordered)
                .disabled(healthModel.isScanningLAN)
            }

            if healthModel.discoveredPeers.isEmpty {
                Text("No peers scanned yet. Click Scan Network to discover Bonjour, SSH config, or Tailscale hosts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, HealthDoctorMetrics.spaceSM)
            } else {
                ForEach(healthModel.discoveredPeers, id: \.id) { peer in
                    HStack(spacing: HealthDoctorMetrics.spaceMD) {
                        Image(systemName: peer.online ? "desktopcomputer" : "desktopcomputer.trianglebadge.exclamationmark")
                            .foregroundStyle(peer.online ? Color.accentColor : Color.secondary)
                            .frame(width: HealthDoctorMetrics.smallIconWidth)
                        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                            HStack(spacing: HealthDoctorMetrics.spaceSM) {
                                Text(peer.displayName)
                                    .font(.callout.weight(.medium))
                                HealthStatusBadge(label: HealthDoctorModel.peerSourceLabel(peer.source), tone: peer.online ? .remote : .pending)
                            }
                            Text(peer.host + (peer.osHint.map { " · \($0)" } ?? ""))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                        Button("Test & Pair") {
                            healthModel.pairingHostInput = peer.host
                            Task {
                                await healthModel.pairHost(host: peer.host, platforms: [], installHelpers: false)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(healthModel.isPairing)

                        Button("Install Warm Helper") {
                            Task {
                                await healthModel.pairHost(host: peer.host, platforms: [], installHelpers: true)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(healthModel.isPairing)
                    }
                    .padding(HealthDoctorMetrics.spaceSM)
                    .background(
                        Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
                    )
                }
            }
        }
        .padding(HealthDoctorMetrics.spaceLG)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
    }

    private var manualAddSection: some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            Text("Add Host Manually")
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: HealthDoctorMetrics.spaceSM, verticalSpacing: HealthDoctorMetrics.spaceSM) {
                GridRow {
                    Text("Host Alias")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: HealthDoctorMetrics.formFieldLabelWidth, alignment: .leading)
                    TextField("macmini-runner or user@host", text: $healthModel.pairingHostInput)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("SSH Port")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Optional (default 22)", text: $healthModel.pairingPortInput)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("ProxyJump")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Optional bastion alias", text: $healthModel.pairingProxyJumpInput)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Platforms")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Optional CSV (e.g. macos,ios,windows)", text: $healthModel.pairingPlatformsInput)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack(spacing: HealthDoctorMetrics.spaceSM) {
                Button {
                    let plats = healthModel.pairingPlatformsInput
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    Task {
                        await healthModel.pairHost(
                            host: healthModel.pairingHostInput,
                            platforms: plats,
                            installHelpers: false
                        )
                    }
                } label: {
                    Label(healthModel.isPairing ? "Pairing…" : "Test & Pair", systemImage: "link")
                }
                .buttonStyle(.borderedProminent)
                .disabled(healthModel.pairingHostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || healthModel.isPairing)

                Button {
                    let plats = healthModel.pairingPlatformsInput
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    Task {
                        await healthModel.pairHost(
                            host: healthModel.pairingHostInput,
                            platforms: plats,
                            installHelpers: true
                        )
                    }
                } label: {
                    Label("Pair & Install Helper", systemImage: "arrow.down.app")
                }
                .buttonStyle(.bordered)
                .disabled(healthModel.pairingHostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || healthModel.isPairing)
            }

            if let report = healthModel.pairingReport {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Image(systemName: report.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(report.ok ? Color.green : Color.orange)
                    Text(report.ok
                        ? "Paired \(report.host): \(report.pairedPlatforms.joined(separator: ", ")) (\(HealthDoctorModel.humanStatusLabel(report.attestationStatus)))"
                        : (report.remediation ?? "Pairing failed."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(HealthDoctorMetrics.spaceLG)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
    }

    private var configuredSection: some View {
        let sorted = healthModel.configuredRunners.keys.sorted { $0.rawValue < $1.rawValue }
        return VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            Text("Paired SSH Runners (\(sorted.count))")
                .font(.headline)

            if sorted.isEmpty {
                Text("No remote SSH runners paired. Faber defaults to isolated local VMs on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sorted, id: \.rawValue) { platform in
                    if let profile = healthModel.configuredRunners[platform] {
                        HStack(spacing: HealthDoctorMetrics.spaceMD) {
                            Image(systemName: platform.rawValue == "macos" ? "macmini" : "server.rack")
                                .foregroundStyle(Color.blue)
                                .frame(width: HealthDoctorMetrics.smallIconWidth)
                            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                                    Text(HealthDoctorModel.platformDisplayTitle(platform.rawValue))
                                        .font(.callout.weight(.semibold))
                                    HealthStatusBadge(label: "Remote Runner", tone: .remote)
                                    if let helper = profile.helperVersion {
                                        Text("Helper v\(helper)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(profile.host ?? "Unknown host")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                            if let host = profile.host {
                                Button("Install Warm Helper") {
                                    Task {
                                        await healthModel.pairHost(
                                            host: host,
                                            platforms: [platform.rawValue],
                                            installHelpers: true
                                        )
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(healthModel.isPairing)
                            }
                            Button("Remove", role: .destructive) {
                                healthModel.removeRunner(platform: platform)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(HealthDoctorMetrics.spaceSM)
                        .background(
                            Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
                        )
                    }
                }
            }
        }
        .padding(HealthDoctorMetrics.spaceLG)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
    }
}
