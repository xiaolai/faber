import FaberProtocol
import FaberRuntime
import SwiftUI
import UniformTypeIdentifiers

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
                    if healthModel.allowHostWindow || healthModel.hasPersistedHostWindowMode {
                        HealthStatusBadge(label: "Host Window Active", tone: .warning)
                        Button("Revert to Isolated VM") {
                            healthModel.revertToIsolatedVM()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.mini)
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
                    let shmConsumer = healthModel.shmConsumerStatsProvider()
                    let shmSent = daemon.shmFramesSent ?? 0
                    let shmAvoided = daemon.shmBytesAvoidedOnSocket ?? 0
                    let shmActive = shmSent > 0 || shmConsumer.shmFramesRead > 0
                    let shmMismatches = shmConsumer.shmDigestMismatches
                    let shmHealthyNow = daemon.shmHealthy && daemon.reviewShmOrphans == 0 && shmMismatches == 0
                    metricTile(
                        title: "Shared Memory",
                        value: shmActive ? (shmHealthyNow ? "SHM active" : "Attention") : (daemon.shmHealthy ? "Clean" : "Attention"),
                        detail: shmActive
                            ? "\(shmMismatches) mismatch\(shmMismatches == 1 ? "" : "es") · \(HealthDoctorModel.formatBytes(shmAvoided)) off-socket"
                            : "\(daemon.reviewShmOrphans) orphan region\(daemon.reviewShmOrphans == 1 ? "" : "s")",
                        tone: shmHealthyNow ? .ready : .warning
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
            } else if healthModel.isRefreshing {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning daemon health…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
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

// MARK: - Tab 2: Machines, Local VMs & Provisioning (Layer 2)

struct HealthLocalVMsTabView: View {
    @Bindable var healthModel: HealthDoctorModel
    let projectDir: String?
    @State private var importImagePlatform: FaberPlatform?
    @State private var isShowingImageImporter = false

    private var orderedPlatforms: [FaberPlatform] {
        [.macos, .windows, .linux, .ios, .android, .harmony, .web]
    }

    private func isVMPlatform(_ platform: FaberPlatform) -> Bool {
        platform == .macos || platform == .windows || platform == .linux
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceMD) {
                HStack {
                    VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                        Text("Machines, VMs & Connection Modes")
                            .font(.headline)
                        Text("Switch any platform between Local VM/Native and LAN SSH without editing JSON. All settings persist atomically in machines.json.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                    Button {
                        Task { await healthModel.scanPhysicalDevices() }
                    } label: {
                        Label(
                            healthModel.isScanningPhones ? "Scanning Phones…" : "Scan Phones",
                            systemImage: "iphone.radiowaves.left.and.right"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(healthModel.isScanningPhones)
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
        .fileImporter(
            isPresented: $isShowingImageImporter,
            allowedContentTypes: [.item, .folder],
            allowsMultipleSelection: false
        ) { result in
            guard let platform = importImagePlatform else { return }
            importImagePlatform = nil
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let configuredVMName = healthModel.provisionDraft(for: platform).vmName?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedName = (configuredVMName?.isEmpty == false) ? configuredVMName : nil
                Task {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed {
                            url.stopAccessingSecurityScopedResource()
                        }
                    }
                    await healthModel.importImage(for: platform, path: url.path, name: resolvedName)
                }
            case .failure(let error):
                if (error as? CocoaError)?.code == .userCancelled { return }
                healthModel.errorMessage = FaberErrorCatalog.describe(error, platform: platform).summary
            }
        }
    }

    private func platformRow(_ platform: FaberPlatform) -> some View {
        let report = healthModel.doctorReport?.platforms.first { $0.platform == platform }
        let pCfg = healthModel.machinesDocument.platformConfig(for: platform)
        let effectiveMode: MachineConnectionMode = (platform == .macos && healthModel.allowHostWindow)
            ? .hostWindowOptIn
            : pCfg.activeMode
        let statusRaw = report?.status ?? AttestationStatus.needsSetup.rawValue
        let tone = HealthDoctorModel.statusTone(statusRaw)
        let artifacts = healthModel.cachedArtifacts(for: platform)
        let download = healthModel.activeDownload(for: platform)
        let estimatedBytes = healthModel.estimatedDownloadBytes(for: platform)
        let isVerifying = healthModel.verifyingPlatform == platform
        let isTesting = healthModel.testingMachineTargets.contains(platform.rawValue)
        let testReport = healthModel.machineTestReports[platform.rawValue]
        let lanCandidates = healthModel.lanMachines(for: platform)
        let allowedModes = MachineConnectionMode.allowedModes(for: platform)
        let isExpanded = Binding<Bool>(
            get: { healthModel.expandedProvisionPlatforms.contains(platform) },
            set: { next in
                if next {
                    healthModel.expandedProvisionPlatforms.insert(platform)
                } else {
                    healthModel.expandedProvisionPlatforms.remove(platform)
                }
            }
        )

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
                        if pCfg.activeMode == .lanSSH {
                            HealthStatusBadge(label: "LAN SSH", tone: .remote)
                        } else if pCfg.activeMode == .physicalDevice {
                            HealthStatusBadge(label: "Physical Device", tone: .ready)
                        } else if pCfg.activeMode == .hostWindowOptIn {
                            HealthStatusBadge(label: "Opt-In Override", tone: .warning)
                        }
                    }

                    if pCfg.activeMode == .physicalDevice {
                        let serial = healthModel.machinesDocument.resolvedDeviceSerial(for: platform) ?? "unselected"
                        let tr = healthModel.machinesDocument.resolvedDeviceTransport(for: platform)?.displayTitle ?? "USB"
                        Text("Active device: \(serial) · \(tr)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let selected = healthModel.machinesDocument.selectedMachine(for: platform),
                       pCfg.activeMode == .lanSSH {
                        Text("Active LAN host: \(selected.host ?? selected.name)\(selected.helperVersion.map { " · Helper v\($0)" } ?? "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let report, let remediation = report.remediation, !remediation.isEmpty,
                              !HealthDoctorModel.isHealthyStatus(report.status) {
                        Text(remediation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(HealthDoctorMetrics.compactLineLimit)
                    } else if !artifacts.isEmpty {
                        Text(artifacts.prefix(2).map(\.detail).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(HealthDoctorMetrics.compactLineLimit)
                    } else {
                        Text("Local estimate: \(HealthDoctorModel.formatBytes(estimatedBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)

                Picker(
                    "Mode",
                    selection: Binding<MachineConnectionMode>(
                        get: { effectiveMode },
                        set: { newMode in
                            healthModel.setPlatformMode(platform, mode: newMode)
                        }
                    )
                ) {
                    ForEach(allowedModes, id: \.self) { mode in
                        Text(mode.displayTitle(for: platform)).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: HealthDoctorMetrics.modePickerWidth)

                Button {
                    Task { await healthModel.testMachine(target: platform.rawValue) }
                } label: {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Test")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isTesting)
                .help("Test (Connection): fast reachability and transport check")
                .accessibilityLabel("Test (Connection) for \(platform.displayTitle)")

                Button {
                    Task { await healthModel.verifyPlatform(platform, projectDir: projectDir) }
                } label: {
                    if isVerifying {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Verify")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(healthModel.verifyingPlatform != nil)
                .help("Verify (Full Probe): deep runtime attestation probe")
                .accessibilityLabel("Verify (Full Probe) for \(platform.displayTitle)")
            }

            if (effectiveMode == .hostWindowOptIn || healthModel.hasPersistedHostWindowMode) && platform == .macos {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Safety warning: Host Window mode controls your active macOS desktop windows instead of an isolated VM (this session only; never persisted across launches).")
                        .font(.caption)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Button("Revert to Isolated VM") {
                        healthModel.revertToIsolatedVM()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
                .padding(HealthDoctorMetrics.spaceSM)
                .background(
                    Color.orange.opacity(HealthDoctorMetrics.warningBannerOpacity),
                    in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
                )
            }

            if pCfg.activeMode == .physicalDevice && (platform == .ios || platform == .android || platform == .harmony) {
                let discovered = healthModel.physicalDevices(for: platform)
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Text("Physical Device")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if discovered.isEmpty {
                        Text("No devices scanned yet — connect USB/Wi-Fi and click Scan Phones.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker(
                            "Device Serial",
                            selection: Binding<String>(
                                get: { healthModel.machinesDocument.resolvedDeviceSerial(for: platform) ?? discovered.first?.serial ?? "" },
                                set: { serial in
                                    let picked = discovered.first { $0.serial == serial }
                                    healthModel.setPlatformMode(
                                        platform,
                                        mode: .physicalDevice,
                                        device: serial,
                                        deviceTransport: picked?.transport
                                    )
                                }
                            )
                        ) {
                            ForEach(discovered) { dev in
                                Text("\(dev.name) (\(dev.serial) · \(dev.transport.displayTitle))").tag(dev.serial)
                            }
                        }
                        .labelsHidden()
                        .frame(width: HealthDoctorMetrics.subkindPickerWidth)
                    }
                    Spacer(minLength: 0)
                }
            }

            if pCfg.activeMode == .lanSSH && platform == .linux {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Text("Linux Remote Kind")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker(
                        "Linux Remote Kind",
                        selection: Binding<LinuxRemoteKind>(
                            get: { healthModel.machinesDocument.resolvedLinuxRemoteKind() ?? .remoteLima },
                            set: { kind in
                                healthModel.setPlatformMode(.linux, mode: .lanSSH, linuxRemoteKind: kind)
                            }
                        )
                    ) {
                        ForEach(LinuxRemoteKind.allCases, id: \.self) { kind in
                            Text(kind.displayTitle).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: HealthDoctorMetrics.subkindPickerWidth)
                    Spacer(minLength: 0)
                }
            }

            if pCfg.activeMode == .lanSSH && platform == .web {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Text("Web Remote Kind")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker(
                        "Web Remote Kind",
                        selection: Binding<WebRemoteKind>(
                            get: { healthModel.machinesDocument.resolvedWebRemoteKind() ?? .remoteBrowser },
                            set: { kind in
                                healthModel.setPlatformMode(.web, mode: .lanSSH, webRemoteKind: kind)
                            }
                        )
                    ) {
                        ForEach(WebRemoteKind.allCases, id: \.self) { kind in
                            Text(kind.displayTitle).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: HealthDoctorMetrics.subkindPickerWidth)
                    Spacer(minLength: 0)
                }
            }

            if pCfg.activeMode == .lanSSH && lanCandidates.count > 1 {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Text("Selected LAN Machine")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker(
                        "LAN Machine",
                        selection: Binding<String>(
                            get: { pCfg.selectedMachineId ?? lanCandidates.first?.id ?? "" },
                            set: { newID in
                                healthModel.setPlatformMode(platform, mode: .lanSSH, machineId: newID)
                            }
                        )
                    ) {
                        ForEach(lanCandidates) { machine in
                            Text("\(machine.name) (\(machine.host ?? "ssh"))").tag(machine.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: HealthDoctorMetrics.machinePickerWidth)
                    Spacer(minLength: 0)
                }
            }

            if let testReport {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Image(systemName: testReport.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(testReport.ok ? Color.green : Color.orange)
                    Text(testReport.detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(testReport.checkedAt)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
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

            if pCfg.activeMode == .lanSSH {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Text("Configured via LAN SSH — local VM provisioning is not required.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button {
                        Task { await healthModel.testMachine(target: platform.rawValue) }
                    } label: {
                        Label(isTesting ? "Testing…" : "Test SSH / Reconnect", systemImage: "network")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isTesting)
                }
            } else if isVMPlatform(platform) {
                DisclosureGroup("Provision Settings", isExpanded: isExpanded) {
                    provisionEditor(for: platform)
                        .padding(.top, HealthDoctorMetrics.spaceSM)
                }
                .font(.caption.weight(.medium))
            } else if platform != .web {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    Spacer(minLength: 0)
                    Button {
                        presentImageImporter(for: platform)
                    } label: {
                        Label("Import Image…", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(healthModel.provisioningPlatform != nil)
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

    private func provisionEditor(for platform: FaberPlatform) -> some View {
        let draft = healthModel.provisionDraft(for: platform)
        let isBusy = healthModel.provisioningPlatform == platform

        return VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            Grid(alignment: .leading, horizontalSpacing: HealthDoctorMetrics.spaceSM, verticalSpacing: HealthDoctorMetrics.spaceSM) {
                GridRow {
                    Text("VM Name")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: HealthDoctorMetrics.provisionLabelWidth, alignment: .leading)
                    TextField(
                        "faber-\(platform.rawValue)",
                        text: Binding(
                            get: { draft.vmName ?? "" },
                            set: { val in healthModel.updateProvisionDraft(for: platform) { $0.vmName = val } }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Image Reference")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "OCI image, ISO path, or URL",
                        text: Binding(
                            get: { draft.imageRef ?? "" },
                            set: { val in healthModel.updateProvisionDraft(for: platform) { $0.imageRef = val } }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("LAN Golden Host")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "Optional SSH host alias",
                        text: Binding(
                            get: { draft.goldenCacheHost ?? "" },
                            set: { val in healthModel.updateProvisionDraft(for: platform) { $0.goldenCacheHost = val } }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Golden Cache Path")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "Optional path to golden image",
                        text: Binding(
                            get: { draft.goldenCachePath ?? "" },
                            set: { val in healthModel.updateProvisionDraft(for: platform) { $0.goldenCachePath = val } }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                }
                if platform == .windows {
                    GridRow {
                        Text("VirtIO ARM64 Drivers")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(
                            "Optional local VirtIO ISO or directory",
                            text: Binding(
                                get: { draft.virtioDriversPath ?? "" },
                                set: { val in healthModel.updateProvisionDraft(for: platform) { $0.virtioDriversPath = val } }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                    }
                }
                GridRow {
                    Text("Resources")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: HealthDoctorMetrics.spaceMD) {
                        HStack(spacing: HealthDoctorMetrics.spaceXS) {
                            Text("CPU")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            TextField(
                                "4",
                                value: Binding(
                                    get: { draft.cpuCores ?? 4 },
                                    set: { val in healthModel.updateProvisionDraft(for: platform) { $0.cpuCores = val } }
                                ),
                                format: .number
                            )
                            .textFieldStyle(.roundedBorder)
                            .frame(width: HealthDoctorMetrics.provisionNumberFieldWidth)
                        }
                        HStack(spacing: HealthDoctorMetrics.spaceXS) {
                            Text("RAM GB")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            TextField(
                                "8",
                                value: Binding(
                                    get: { draft.memoryGB ?? 8 },
                                    set: { val in healthModel.updateProvisionDraft(for: platform) { $0.memoryGB = val } }
                                ),
                                format: .number
                            )
                            .textFieldStyle(.roundedBorder)
                            .frame(width: HealthDoctorMetrics.provisionNumberFieldWidth)
                        }
                        HStack(spacing: HealthDoctorMetrics.spaceXS) {
                            Text("Disk GB")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            TextField(
                                "64",
                                value: Binding(
                                    get: { draft.diskGB ?? 64 },
                                    set: { val in healthModel.updateProvisionDraft(for: platform) { $0.diskGB = val } }
                                ),
                                format: .number
                            )
                            .textFieldStyle(.roundedBorder)
                            .frame(width: HealthDoctorMetrics.provisionNumberFieldWidth)
                        }
                    }
                }
            }

            Toggle(
                "Auto-pull golden cache from LAN host",
                isOn: Binding(
                    get: { draft.autoPullFromLAN },
                    set: { val in healthModel.updateProvisionDraft(for: platform) { $0.autoPullFromLAN = val } }
                )
            )
            .font(.caption)

            HStack(spacing: HealthDoctorMetrics.spaceSM) {
                Button("Save Settings") {
                    healthModel.saveProvisionSettings(for: platform)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if platform == .windows {
                    Button("Import Image…") {
                        presentImageImporter(for: platform)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(healthModel.provisioningPlatform != nil)
                }

                Button {
                    Task { await healthModel.runProvision(for: platform, execute: false) }
                } label: {
                    Text("Dry-Run")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)

                Button {
                    Task { await healthModel.runProvision(for: platform, execute: true) }
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Provision Now")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(healthModel.provisioningPlatform != nil)

                Spacer(minLength: 0)
                if let last = draft.lastProvisionedAt, !last.isEmpty {
                    Text("Last provisioned: \(last)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            if let receipt = healthModel.lastProvisionReceipt,
               receipt.platform == platform.rawValue {
                Text("\(receipt.status.capitalized): \(receipt.remediation ?? (receipt.steps.first?.detail ?? "Ready."))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(HealthDoctorMetrics.compactLineLimit)
            }
        }
        .padding(HealthDoctorMetrics.spaceSM)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
        )
    }

    private func presentImageImporter(for platform: FaberPlatform) {
        importImagePlatform = platform
        isShowingImageImporter = true
    }
}

// MARK: - Tab 3: LAN & SSH Machines (Layer 3)

struct HealthLANHelpersTabView: View {
    @Bindable var healthModel: HealthDoctorModel

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceLG) {
                configuredSection
                discoveredSection
                manualAddSection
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
            Text("Add LAN Machine")
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: HealthDoctorMetrics.spaceSM, verticalSpacing: HealthDoctorMetrics.spaceSM) {
                GridRow {
                    Text("ID / Name")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: HealthDoctorMetrics.formFieldLabelWidth, alignment: .leading)
                    HStack(spacing: HealthDoctorMetrics.spaceSM) {
                        TextField("Optional ID (auto from host)", text: $healthModel.newMachineID)
                            .textFieldStyle(.roundedBorder)
                        TextField("Optional friendly label", text: $healthModel.newMachineName)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                GridRow {
                    Text("Host Alias")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("SSH alias or user@host", text: $healthModel.newMachineHost)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Platforms")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: HealthDoctorMetrics.spaceXS, alignment: .leading),
                            count: HealthDoctorMetrics.platformChipColumns
                        ),
                        spacing: HealthDoctorMetrics.spaceXS
                    ) {
                        ForEach(FaberPlatform.allCases, id: \.rawValue) { platform in
                            Toggle(
                                platform.displayTitle,
                                isOn: Binding(
                                    get: { healthModel.newMachinePlatforms.contains(platform) },
                                    set: { selected in
                                        if selected {
                                            healthModel.newMachinePlatforms.insert(platform)
                                        } else {
                                            healthModel.newMachinePlatforms.remove(platform)
                                        }
                                    }
                                )
                            )
                            .toggleStyle(.checkbox)
                            .font(.caption)
                        }
                    }
                }
                if healthModel.newMachinePlatforms.contains(.linux) {
                    GridRow {
                        Text("Linux Remote Mode")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Linux Remote Mode", selection: $healthModel.newMachineLinuxRemoteKind) {
                            ForEach(LinuxRemoteKind.allCases, id: \.self) { kind in
                                Text(kind.displayTitle).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .frame(width: HealthDoctorMetrics.subkindPickerWidth, alignment: .leading)
                    }
                }
                if healthModel.newMachinePlatforms.contains(.web) {
                    GridRow {
                        Text("Web Remote Mode")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Web Remote Mode", selection: $healthModel.newMachineWebRemoteKind) {
                            ForEach(WebRemoteKind.allCases, id: \.self) { kind in
                                Text(kind.displayTitle).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .frame(width: HealthDoctorMetrics.subkindPickerWidth, alignment: .leading)
                    }
                }
                GridRow {
                    Text("Notes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Optional notes", text: $healthModel.newMachineNotes)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack(spacing: HealthDoctorMetrics.spaceLG) {
                Toggle("Set active for selected platforms", isOn: $healthModel.newMachineSetActive)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Toggle("Install warm helper via SSH after saving", isOn: $healthModel.newMachineInstallHelper)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Spacer(minLength: 0)
            }

            HStack(spacing: HealthDoctorMetrics.spaceSM) {
                Button {
                    Task { await healthModel.addLANMachine() }
                } label: {
                    Label("Add Machine", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(healthModel.newMachineHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || healthModel.isPairing)

                Button {
                    healthModel.pairingHostInput = healthModel.newMachineHost
                    let plats = Array(healthModel.newMachinePlatforms).map(\.rawValue)
                    Task {
                        await healthModel.pairHost(
                            host: healthModel.newMachineHost,
                            platforms: plats,
                            installHelpers: healthModel.newMachineInstallHelper
                        )
                    }
                } label: {
                    Label(healthModel.isPairing ? "Pairing…" : "Probe & Pair via SSH", systemImage: "link")
                }
                .buttonStyle(.bordered)
                .disabled(healthModel.newMachineHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || healthModel.isPairing)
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
        let lanMachines = healthModel.allLANMachines
        return VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            Text("Configured LAN Machines (\(lanMachines.count))")
                .font(.headline)

            if lanMachines.isEmpty {
                Text("No remote LAN machines configured. Faber defaults to isolated local VMs on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(lanMachines) { machine in
                    let isTesting = healthModel.testingMachineTargets.contains(machine.id)
                    let activePlatforms = machine.platforms.filter {
                        healthModel.machinesDocument.platformConfig(for: $0).selectedMachineId == machine.id
                            && healthModel.machinesDocument.platformConfig(for: $0).activeMode == .lanSSH
                    }
                    HStack(spacing: HealthDoctorMetrics.spaceMD) {
                        Image(systemName: machine.platforms.contains(.macos) ? "macmini" : "server.rack")
                            .foregroundStyle(Color.blue)
                            .frame(width: HealthDoctorMetrics.smallIconWidth)
                        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                            HStack(spacing: HealthDoctorMetrics.spaceSM) {
                                Text(machine.name)
                                    .font(.callout.weight(.semibold))
                                    .lineLimit(HealthDoctorMetrics.singleLine)
                                if !activePlatforms.isEmpty {
                                    HealthStatusBadge(label: "Active", tone: .ready)
                                }
                                if let status = machine.lastTestStatus, !status.isEmpty {
                                    HealthStatusBadge(
                                        label: Self.humanMachineTestStatus(status),
                                        tone: Self.machineTestStatusTone(status)
                                    )
                                }
                                if let helper = machine.helperVersion {
                                    Text("Helper v\(helper)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(Self.machineSubtitle(machine))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(HealthDoctorMetrics.singleLine)
                        }
                        Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)

                        Button {
                            Task { await healthModel.testMachine(target: machine.id) }
                        } label: {
                            if isTesting {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Test Connection")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isTesting)

                        Menu("Set Active") {
                            ForEach(machine.platforms, id: \.rawValue) { plat in
                                Button("Use for \(plat.displayTitle)") {
                                    healthModel.setPlatformMode(plat, mode: .lanSSH, machineId: machine.id)
                                }
                            }
                            if machine.platforms.contains(.linux) {
                                Divider()
                                ForEach(LinuxRemoteKind.allCases, id: \.self) { kind in
                                    Button("Linux: \(kind.displayTitle)") {
                                        healthModel.setPlatformMode(.linux, mode: .lanSSH, machineId: machine.id, linuxRemoteKind: kind)
                                    }
                                }
                            }
                            if machine.platforms.contains(.web) {
                                Divider()
                                ForEach(WebRemoteKind.allCases, id: \.self) { kind in
                                    Button("Web: \(kind.displayTitle)") {
                                        healthModel.setPlatformMode(.web, mode: .lanSSH, machineId: machine.id, webRemoteKind: kind)
                                    }
                                }
                            }
                        }
                        .controlSize(.small)

                        Button("Remove", role: .destructive) {
                            healthModel.removeMachine(id: machine.id)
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
        .padding(HealthDoctorMetrics.spaceLG)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
    }

    private static func humanMachineTestStatus(_ raw: String) -> String {
        switch raw {
        case "reachable": "Reachable"
        case "ready": "Ready"
        case "connected": "Connected"
        case "bare_metal_ssh_ready": "Bare-Metal SSH Ready"
        case "remote_url_ready": "Remote URL Ready"
        case "tool_ready": "Tool Ready"
        default: raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private static func machineTestStatusTone(_ raw: String) -> QuickCheckTone {
        switch raw {
        case "reachable", "ready", "connected", "bare_metal_ssh_ready", "remote_url_ready", "tool_ready":
            .ready
        default:
            .warning
        }
    }

    private static func machineSubtitle(_ machine: MachineEntry) -> String {
        var parts = [machine.host ?? machine.id, machine.platforms.map(\.displayTitle).joined(separator: ", ")]
        if let linuxKind = machine.linuxRemoteKind, machine.platforms.contains(.linux) {
            parts.append(linuxKind.displayTitle)
        }
        if let webKind = machine.webRemoteKind, machine.platforms.contains(.web) {
            parts.append(webKind.displayTitle)
        }
        return parts.joined(separator: " · ")
    }
}
