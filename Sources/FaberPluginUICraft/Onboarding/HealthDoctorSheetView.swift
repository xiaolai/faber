import FaberProtocol
import SwiftUI

/// Unified 5-tab Health & Doctor native macOS sheet matching `faber doctor`'s 5 layers 1:1.
struct HealthDoctorSheetView: View {
    @Bindable var healthModel: HealthDoctorModel
    let projectDir: String?
    var onDismiss: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: HealthDoctorMetrics.hairlineWidth)
            statusBannerStrip
            HStack(spacing: 0) {
                sidebarNavigation
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: HealthDoctorMetrics.hairlineWidth)
                tabContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: HealthDoctorMetrics.hairlineWidth)
            configFooterBar
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("faber.health-doctor.sheet")
        .frame(
            minWidth: HealthDoctorMetrics.sheetMinWidth,
            idealWidth: HealthDoctorMetrics.sheetIdealWidth,
            minHeight: HealthDoctorMetrics.sheetMinHeight,
            idealHeight: HealthDoctorMetrics.sheetIdealHeight
        )
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var sidebarNavigation: some View {
        List(HealthDoctorTab.allCases, selection: $healthModel.selectedTab) { tab in
            Label(tab.title, systemImage: tab.symbolName)
                .tag(tab)
                .lineLimit(HealthDoctorMetrics.singleLine)
        }
        .listStyle(.sidebar)
        .frame(width: HealthDoctorMetrics.sidebarWidth)
        .accessibilityLabel("Health & Doctor Sections")
    }

    private var headerBar: some View {
        HStack(spacing: HealthDoctorMetrics.spaceMD) {
            Image(systemName: "stethoscope")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                Text("Onboarding & Health")
                    .font(.title3.weight(.semibold))
                Text("5-layer runtime setup, LAN & SSH pairing, AI providers, and diagnostics.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)

            if healthModel.isRefreshing {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                Task {
                    await healthModel.refreshFast(projectDir: projectDir)
                }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(healthModel.isRefreshing)

            Button("Done") {
                if let onDismiss {
                    onDismiss()
                } else {
                    dismiss()
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, HealthDoctorMetrics.spaceXL)
        .padding(.vertical, HealthDoctorMetrics.spaceMD)
    }

    @ViewBuilder
    private var statusBannerStrip: some View {
        if let err = healthModel.errorMessage, !err.isEmpty {
            HStack(spacing: HealthDoctorMetrics.spaceSM) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Button {
                    healthModel.errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .help("Dismiss error")
                .accessibilityLabel("Dismiss error")
            }
            .padding(.horizontal, HealthDoctorMetrics.spaceXL)
            .padding(.vertical, HealthDoctorMetrics.spaceSM)
            .background(Color.red.opacity(HealthDoctorMetrics.errorBannerOpacity))
        } else if let msg = healthModel.statusMessage, !msg.isEmpty {
            HStack(spacing: HealthDoctorMetrics.spaceSM) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Button {
                    healthModel.statusMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .help("Dismiss message")
                .accessibilityLabel("Dismiss message")
            }
            .padding(.horizontal, HealthDoctorMetrics.spaceXL)
            .padding(.vertical, HealthDoctorMetrics.spaceSM)
            .background(Color.accentColor.opacity(HealthDoctorMetrics.cardStrongFillOpacity))
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch healthModel.selectedTab {
        case .daemon:
            HealthDaemonTabView(healthModel: healthModel, projectDir: projectDir)
        case .localVMs:
            HealthLocalVMsTabView(healthModel: healthModel, projectDir: projectDir)
        case .lanHelpers:
            HealthLANHelpersTabView(healthModel: healthModel)
        case .aiProviders:
            HealthAIProvidersTabView(healthModel: healthModel)
        case .projectErrors:
            HealthProjectErrorsTabView(healthModel: healthModel, projectDir: projectDir)
        }
    }

    private var configFooterBar: some View {
        HStack(spacing: HealthDoctorMetrics.spaceSM) {
            Image(systemName: "doc.badge.gearshape")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(healthModel.showTechnicalDetails ? "Config:" : "Machine configuration:")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            if healthModel.showTechnicalDetails {
                Text(FaberEnvironment.abbreviatedPath(healthModel.machinesConfigURL.path))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.primary)
                    .lineLimit(HealthDoctorMetrics.singleLine)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } else {
                Text(healthModel.machinesConfigURL.lastPathComponent)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(HealthDoctorMetrics.singleLine)
            }
            if healthModel.machinesMigratedFrom != nil {
                HealthStatusBadge(label: "Migrated", tone: .remote)
            }
            Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)
            Button {
                healthModel.revealMachinesConfigInFinder()
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                healthModel.copyMachinesConfigPath()
            } label: {
                Label(
                    healthModel.copiedMachinesPath ? "Copied" : "Copy Path",
                    systemImage: healthModel.copiedMachinesPath ? "checkmark" : "doc.on.doc"
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, HealthDoctorMetrics.spaceXL)
        .padding(.vertical, HealthDoctorMetrics.spaceSM)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}
