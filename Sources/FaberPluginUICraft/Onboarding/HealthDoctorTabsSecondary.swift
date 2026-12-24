import FaberProtocol
import FaberRuntime
import SwiftUI

// MARK: - Tab 4: AI Providers — Optional (Layer 4)

struct HealthAIProvidersTabView: View {
    @Bindable var healthModel: HealthDoctorModel

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceLG) {
                optionalHeaderBanner
                detectedLocalSection
                configuredSection
                cloudOptInSection
            }
            .padding(HealthDoctorMetrics.spaceXL)
        }
    }

    private var optionalHeaderBanner: some View {
        HStack(spacing: HealthDoctorMetrics.spaceMD) {
            Image(systemName: "checkmark.shield.fill")
                .font(.title3)
                .foregroundStyle(Color.green)
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                Text("Optional — core audits run offline without AI")
                    .font(.headline)
                Text("Static HIG audits, icon builds, DOM/AX checks, SSIM diffs, and doctor diagnostics require zero LLM. Configure local or cloud AI only if you want optional vision review triage.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
            Button("Skip") {
                healthModel.skipAIProviders()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(HealthDoctorMetrics.spaceMD)
        .background(
            Color.green.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
                .strokeBorder(
                    Color.green.opacity(HealthDoctorMetrics.pillBorderOpacity),
                    lineWidth: HealthDoctorMetrics.hairlineWidth
                )
        }
    }

    private var detectedLocalSection: some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            HStack {
                Text("Detected Local AI Servers (Loopback Only)")
                    .font(.headline)
                Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                Button {
                    Task { await healthModel.scanLocalAI() }
                } label: {
                    Label(healthModel.isScanningAI ? "Scanning…" : "Scan Local", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(healthModel.isScanningAI)
            }

            if healthModel.aiDetectedLocal.isEmpty {
                Text("No local Ollama, LM Studio, or MLX servers detected yet. Click Scan Local to check loopback endpoints.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(healthModel.aiDetectedLocal, id: \.id) { candidate in
                    HStack(spacing: HealthDoctorMetrics.spaceMD) {
                        Image(systemName: candidate.kind == .cli ? "terminal" : "cpu")
                            .foregroundStyle(Color.accentColor)
                            .frame(width: HealthDoctorMetrics.smallIconWidth)
                        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                            HStack(spacing: HealthDoctorMetrics.spaceSM) {
                                Text(HealthDoctorModel.aiKindDisplayName(candidate.kind))
                                    .font(.callout.weight(.semibold))
                                HealthStatusBadge(label: "Local Only", tone: .ready)
                                if candidate.billing == .freeLocal {
                                    HealthStatusBadge(label: "Free", tone: .ready)
                                }
                            }
                            Text((candidate.baseURL ?? candidate.cliBinary ?? "Local") + " · \(candidate.models.count) model\(candidate.models.count == 1 ? "" : "s")")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                        Button("Use") {
                            Task { await healthModel.useLocalCandidate(candidate) }
                        }
                        .buttonStyle(.borderedProminent)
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

    private var configuredSection: some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            Text("Configured Providers (\(healthModel.aiConfigured.count))")
                .font(.headline)

            if healthModel.aiConfigured.isEmpty {
                Text("None configured. Faber stays 100% offline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(healthModel.aiConfigured, id: \.id) { provider in
                    VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXS) {
                        HStack(spacing: HealthDoctorMetrics.spaceMD) {
                            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                                    Text(HealthDoctorModel.aiKindDisplayName(provider.kind))
                                        .font(.callout.weight(.semibold))
                                    HealthStatusBadge(
                                        label: provider.retention == .localOnly ? "Local Only" : "Vendor API",
                                        tone: provider.retention == .localOnly ? .ready : .warning
                                    )
                                    if provider.keychainRef != nil {
                                        HealthStatusBadge(label: "Keychain", tone: .remote)
                                    }
                                }
                                Text(provider.defaultModel ?? provider.baseURL ?? provider.cliBinary ?? "Configured")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                            Button("Probe Vision & JSON") {
                                Task { await healthModel.probeAIProvider(id: provider.id) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(healthModel.isProbingAI)

                            Button("Remove", role: .destructive) {
                                Task { await healthModel.removeAIProvider(id: provider.id) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if let caps = provider.capabilities {
                            HStack(spacing: HealthDoctorMetrics.spaceMD) {
                                Text("Reachable: \(caps.reachable ? "Yes" : "No")")
                                Text("Vision: \(caps.supportsVision.map { $0 ? "Yes" : "No" } ?? "Unknown")")
                                Text("JSON: \(caps.supportsStructuredJSON.map { $0 ? "Yes" : "No" } ?? "Unknown")")
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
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

    private var cloudOptInSection: some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            Toggle(isOn: $healthModel.allowCloudAI) {
                VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                    Text("Allow Optional Cloud AI APIs")
                        .font(.headline)
                    Text("Explicit opt-in required before any screenshot or AX excerpt leaves this Mac. Keys are saved strictly in macOS Keychain and never echoed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            if healthModel.allowCloudAI {
                Grid(alignment: .leading, horizontalSpacing: HealthDoctorMetrics.spaceSM, verticalSpacing: HealthDoctorMetrics.spaceSM) {
                    GridRow {
                        Text("Provider")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: HealthDoctorMetrics.formFieldLabelWidth, alignment: .leading)
                        Picker("Provider", selection: $healthModel.cloudKind) {
                            Text("Anthropic").tag(AIProviderKind.anthropic)
                            Text("Google Gemini").tag(AIProviderKind.gemini)
                            Text("OpenAI-Compatible").tag(AIProviderKind.openaiCompat)
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Profile Name")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("cloud-ai", text: $healthModel.cloudProviderID)
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Base URL")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Optional HTTPS endpoint override", text: $healthModel.cloudBaseURL)
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Model")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Optional default model ID", text: $healthModel.cloudModel)
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("API Key")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        SecureField("Stored in macOS Keychain (never logged)", text: $healthModel.cloudAPIKey)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                .padding(.top, HealthDoctorMetrics.spaceXS)

                HStack {
                    Button {
                        Task { await healthModel.saveCloudAIProvider() }
                    } label: {
                        Label("Save to Keychain", systemImage: "key.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                    HealthStatusBadge(label: "Metered · Vendor API", tone: .warning)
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

// MARK: - Tab 5: Project & Errors (Layer 5)

struct HealthProjectErrorsTabView: View {
    @Bindable var healthModel: HealthDoctorModel
    let projectDir: String?

    private var activeProject: DoctorActiveProjectSummary? {
        healthModel.doctorReport?.layers?.projectAndErrors?.activeProject
    }

    private var recentErrors: [DoctorDedupedError] {
        healthModel.doctorReport?.layers?.projectAndErrors?.recentErrors ?? []
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceLG) {
                projectOverviewCard
                if let report = healthModel.projectReport {
                    if !report.findings.isEmpty {
                        findingsSection(report.findings)
                    }
                    if report.hasChanges {
                        yamlDiffSection(report)
                    }
                }
                recentErrorsCard
            }
            .padding(HealthDoctorMetrics.spaceXL)
        }
    }

    private var projectOverviewCard: some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            HStack {
                VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                    Text("Project Manifest & Auto-Discovery")
                        .font(.headline)
                    if let path = healthModel.projectReport?.faberYamlPath ?? activeProject?.path ?? projectDir {
                        Text(path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(HealthDoctorMetrics.singleLine)
                            .truncationMode(.middle)
                    } else {
                        Text("Open a project folder to inspect targets, bundle IDs, ports, and safe repairs.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                if let projectDir {
                    Button {
                        Task { await healthModel.inspectProject(at: projectDir) }
                    } label: {
                        Label(
                            healthModel.isInspectingProject ? "Scanning…" : "Inspect Project",
                            systemImage: "magnifyingglass"
                        )
                    }
                    .buttonStyle(.bordered)
                    .disabled(healthModel.isInspectingProject)
                }
            }

            if let activeProject {
                HStack(spacing: HealthDoctorMetrics.spaceSM) {
                    HealthStatusBadge(
                        label: activeProject.loadStatus == "ok" ? "Loaded Cleanly" : "Partial Load",
                        tone: activeProject.loadStatus == "ok" ? .ready : .warning
                    )
                    Text("\(activeProject.readyTargets) valid target\(activeProject.readyTargets == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !activeProject.quarantined.isEmpty {
                        HealthStatusBadge(
                            label: "Quarantined: \(activeProject.quarantined.map(HealthDoctorModel.platformDisplayTitle).joined(separator: ", "))",
                            tone: .warning
                        )
                    }
                }
            }

            if let targets = healthModel.projectReport?.discoveredTargets, !targets.isEmpty {
                HStack(spacing: HealthDoctorMetrics.spaceXS) {
                    Text("Discovered targets:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(targets.map { "\(HealthDoctorModel.platformDisplayTitle($0.platform))\($0.detectedPort.map { " (:\($0))" } ?? "")" }.joined(separator: " · "))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(HealthDoctorMetrics.compactLineLimit)
                }
            }
        }
        .padding(HealthDoctorMetrics.spaceLG)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
    }

    private func findingsSection(_ findings: [ProjectOnboardFinding]) -> some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            Text("Detected Config Issues & Hints (\(findings.count))")
                .font(.headline)

            ForEach(findings) { finding in
                let tone: QuickCheckTone = finding.severity == "error" ? .error : .warning
                HStack(alignment: .top, spacing: HealthDoctorMetrics.spaceSM) {
                    Image(systemName: finding.severity == "error" ? "exclamationmark.triangle.fill" : "info.circle.fill")
                        .foregroundStyle(tone.swiftUIColor)
                        .frame(width: HealthDoctorMetrics.smallIconWidth)
                    VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                        HStack(spacing: HealthDoctorMetrics.spaceSM) {
                            Text(finding.message)
                                .font(.callout.weight(.medium))
                            if finding.autoFixable {
                                HealthStatusBadge(label: "Safe Fix", tone: .ready)
                            }
                        }
                        if let fix = finding.suggestedFix {
                            Text(fix)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if healthModel.showTechnicalDetails {
                            Text(finding.code)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(HealthDoctorMetrics.spaceSM)
                .background(
                    tone.swiftUIColor.opacity(HealthDoctorMetrics.cardFillOpacity),
                    in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
                )
            }
        }
        .padding(HealthDoctorMetrics.spaceLG)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
    }

    private func yamlDiffSection(_ report: ProjectOnboardReport) -> some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            HStack {
                Text("Proposed faber.yaml Repair (Side-by-Side)")
                    .font(.headline)
                Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
                if let repoPath = projectDir ?? (report.repoPath.isEmpty ? nil : report.repoPath) {
                    Button {
                        Task { await healthModel.applyProjectSafeFix(at: repoPath) }
                    } label: {
                        Label(
                            healthModel.isApplyingProjectFix ? "Applying…" : "Apply Safe Fix",
                            systemImage: "checkmark.circle.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(healthModel.isApplyingProjectFix)
                }
            }

            HStack(alignment: .top, spacing: HealthDoctorMetrics.spaceMD) {
                yamlPane(
                    title: "Current faber.yaml",
                    text: report.currentYaml ?? "(File does not exist yet)",
                    tint: .secondary
                )
                yamlPane(
                    title: "Proposed faber.yaml",
                    text: report.proposedYaml,
                    tint: .green
                )
            }
            .frame(minHeight: HealthDoctorMetrics.diffPaneMinHeight, maxHeight: HealthDoctorMetrics.diffPaneMaxHeight)
        }
        .padding(HealthDoctorMetrics.spaceLG)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
    }

    private func yamlPane(title: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXS) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            ScrollView([.vertical, .horizontal]) {
                HStack(spacing: 0) {
                    Text(text)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(HealthDoctorMetrics.spaceSM)
                    Spacer(minLength: 0)
                }
            }
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(HealthDoctorMetrics.cardBorderOpacity),
                        lineWidth: HealthDoctorMetrics.hairlineWidth
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var recentErrorsCard: some View {
        VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceSM) {
            Text("Recent Errors (Deduplicated · \(recentErrors.count))")
                .font(.headline)

            if recentErrors.isEmpty {
                Text("No recent errors recorded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(recentErrors, id: \.fingerprint) { err in
                    VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                        HStack(spacing: HealthDoctorMetrics.spaceSM) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Text(err.title)
                                .font(.callout.weight(.medium))
                            if err.count > 1 {
                                HealthStatusBadge(label: "×\(err.count)", tone: .warning)
                            }
                            if let platform = err.platform, !platform.isEmpty {
                                HealthStatusBadge(label: HealthDoctorModel.platformDisplayTitle(platform), tone: .pending)
                            }
                            Spacer(minLength: 0)
                            Text(err.lastSeenAt)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        Text(err.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if healthModel.showTechnicalDetails {
                            Text("\(err.code) · \(err.fingerprint)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(HealthDoctorMetrics.spaceSM)
                    .background(
                        Color.orange.opacity(HealthDoctorMetrics.errorBannerOpacity),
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
}
