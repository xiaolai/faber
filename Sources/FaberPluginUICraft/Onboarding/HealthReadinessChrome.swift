import SwiftUI

extension QuickCheckTone {
    var swiftUIColor: Color {
        switch self {
        case .ready: .green
        case .remote: .blue
        case .pending: .secondary
        case .warning: .orange
        case .error: .red
        }
    }
}

/// Native toolbar readiness trigger opening the unified 5-tab Onboarding & Health sheet.
/// Uses standard SwiftUI `Button` inside `.toolbar` (zero hand-rolled Capsule background).
struct HealthReadinessToolbarButton: View {
    @Bindable var healthModel: HealthDoctorModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: HealthDoctorMetrics.spaceXS) {
                Image(systemName: healthModel.toolbarSymbolName)
                Text(healthModel.toolbarLabel)
                    .font(.caption.weight(.medium))
                    .lineLimit(HealthDoctorMetrics.singleLine)
            }
            .foregroundStyle(healthModel.allowHostWindow ? Color.orange : healthModel.toolbarTone.swiftUIColor)
        }
        .help(
            healthModel.allowHostWindow
                ? "Host Window mode active (explicit opt-in) — click to inspect Onboarding & Health"
                : "Open Onboarding & Health (5-layer setup and diagnostics, ⇧⌘D)"
        )
        .accessibilityLabel("Onboarding and Health: \(healthModel.toolbarLabel)")
    }
}

/// Dismissible inline readiness checklist banner shown only when
/// `readinessTier < .t2PartialNative` and `!dismissedBanner`.
struct OnboardingChecklistBanner: View {
    @Bindable var healthModel: HealthDoctorModel
    let onSetUp: () -> Void

    var body: some View {
        HStack(spacing: HealthDoctorMetrics.spaceSM) {
            Image(systemName: "checklist")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: HealthDoctorMetrics.smallIconWidth)

            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                Text("Setup checklist · \(HealthDoctorModel.tierDisplayTitle(healthModel.readinessTier))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(healthModel.checklistSummaryLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(HealthDoctorMetrics.compactLineLimit)
            }

            Spacer(minLength: HealthDoctorMetrics.sectionMinSpacer)

            Button("Set Up…", action: onSetUp)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

            Button("Hide") {
                healthModel.dismissChecklistBanner()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, HealthDoctorMetrics.spaceMD)
        .padding(.vertical, HealthDoctorMetrics.spaceSM)
        .background(
            Color.accentColor.opacity(HealthDoctorMetrics.cardStrongFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusSM, style: .continuous)
                .strokeBorder(
                    Color.accentColor.opacity(HealthDoctorMetrics.pillBorderOpacity),
                    lineWidth: HealthDoctorMetrics.hairlineWidth
                )
        }
    }
}

/// Compact pre-click readiness badge rendered on Workbench sidebar rows and unready tile cards.
struct TargetReadinessBadge: View {
    let kind: TargetReadinessKind
    var compact: Bool = true

    private var tint: Color {
        kind.tone.swiftUIColor
    }

    var body: some View {
        if compact && (kind == .live || kind == .ready || kind == .offline) {
            Circle()
                .fill(kind == .offline ? Color.secondary.opacity(HealthDoctorMetrics.pillBorderOpacity) : tint)
                .frame(width: HealthDoctorMetrics.statusDotSize, height: HealthDoctorMetrics.statusDotSize)
                .help(kind.label)
                .accessibilityLabel(kind.label)
        } else {
            HStack(spacing: HealthDoctorMetrics.spaceXXS) {
                Image(systemName: kind.symbolName)
                    .font(.caption2.weight(.semibold))
                Text(compact ? compactLabel : kind.label)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(HealthDoctorMetrics.singleLine)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, HealthDoctorMetrics.spaceSMTight)
            .padding(.vertical, HealthDoctorMetrics.spaceXXS)
            .background(tint.opacity(HealthDoctorMetrics.pillFillOpacity), in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(kind.label)
        }
    }

    private var compactLabel: String {
        switch kind {
        case .remoteReady: "Remote"
        case .needsSetup: "Setup"
        case .configWarning: "Config"
        case .degraded: "Degraded"
        case .incompatible: "Incompat."
        case .live, .ready, .offline: kind.label
        }
    }
}

/// Shared inline status pill used inside the Health & Doctor tabs.
struct HealthStatusBadge: View {
    let label: String
    let tone: QuickCheckTone

    private var tint: Color { tone.swiftUIColor }

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, HealthDoctorMetrics.spaceSM)
            .padding(.vertical, HealthDoctorMetrics.spaceXXS)
            .background(tint.opacity(HealthDoctorMetrics.pillFillOpacity), in: Capsule())
            .lineLimit(HealthDoctorMetrics.singleLine)
    }
}
