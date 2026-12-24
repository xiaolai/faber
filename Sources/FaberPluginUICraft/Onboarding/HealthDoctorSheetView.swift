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
            Divider()
            statusBannerStrip
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(
            minWidth: HealthDoctorMetrics.sheetMinWidth,
            idealWidth: HealthDoctorMetrics.sheetIdealWidth,
            minHeight: HealthDoctorMetrics.sheetMinHeight,
            idealHeight: HealthDoctorMetrics.sheetIdealHeight
        )
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var headerBar: some View {
        VStack(spacing: HealthDoctorMetrics.spaceMD) {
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

            Picker("Section", selection: $healthModel.selectedTab) {
                ForEach(HealthDoctorTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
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
}
