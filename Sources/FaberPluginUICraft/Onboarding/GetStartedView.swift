import SwiftUI

/// Centered Liquid Glass empty-state card replacing the dummy `Faber Starter` fallback.
/// Displays 3 live Quick Check pills (`Web`, `Local Runtimes`, `LAN Fleet`) and two crisp
/// non-blocking actions: **Open Project Folder…** and **Open Health & Doctor**.
struct GetStartedView: View {
    @Bindable var healthModel: HealthDoctorModel
    let onOpenProject: () -> Void
    let onOpenHealthDoctor: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: HealthDoctorMetrics.spaceLG) {
            cardContainer
        }
        .padding(HealthDoctorMetrics.spaceXXL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var cardContainer: some View {
        let content = cardContent
            .padding(HealthDoctorMetrics.spaceXXL)
            .frame(maxWidth: HealthDoctorMetrics.getStartedMaxWidth)

        if reduceTransparency {
            content
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusXL, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusXL, style: .continuous)
                        .strokeBorder(.separator, lineWidth: HealthDoctorMetrics.borderWidth)
                }
        } else if #available(macOS 26, *) {
            GlassEffectContainer(spacing: HealthDoctorMetrics.glassSpacing) {
                content
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusXL, style: .continuous))
            }
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusXL, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusXL, style: .continuous)
                        .strokeBorder(
                            Color.primary.opacity(HealthDoctorMetrics.cardBorderOpacity),
                            lineWidth: HealthDoctorMetrics.borderWidth
                        )
                }
        }
    }

    private var cardContent: some View {
        VStack(spacing: HealthDoctorMetrics.spaceXL) {
            ZStack {
                RoundedRectangle(cornerRadius: HealthDoctorMetrics.getStartedEmblemCornerRadius, style: .continuous)
                    .fill(Color.accentColor.opacity(HealthDoctorMetrics.pillFillOpacity))
                Image(systemName: "app.dashed")
                    .font(.system(size: HealthDoctorMetrics.getStartedEmblemFontSize, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(
                width: HealthDoctorMetrics.getStartedEmblemSize,
                height: HealthDoctorMetrics.getStartedEmblemSize
            )
            .accessibilityHidden(true)

            VStack(spacing: HealthDoctorMetrics.spaceXS) {
                Text("Welcome to Faber")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Open a project folder with faber.yaml to inspect UI across platforms, audit icons, and verify parity.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Live 3-pill Quick Check summary (Web / Local Runtimes / LAN Fleet)
            HStack(spacing: HealthDoctorMetrics.spaceSM) {
                ForEach(healthModel.quickCheckPills) { item in
                    QuickCheckSummaryBadge(item: item)
                }
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: HealthDoctorMetrics.spaceMD) {
                Button(action: onOpenProject) {
                    Label("Open Project Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button(action: onOpenHealthDoctor) {
                    Label("Onboarding & Health…", systemImage: "stethoscope")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            Text("Core audits and icon builds run 100% offline. Local VMs stay isolated by default.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
    }
}

private struct QuickCheckSummaryBadge: View {
    let item: QuickCheckPillItem

    private var tint: Color {
        item.tone.swiftUIColor
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: HealthDoctorMetrics.spaceXXS) {
                HStack(spacing: HealthDoctorMetrics.spaceXS) {
                    Image(systemName: item.symbolName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                    Text(item.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(HealthDoctorMetrics.singleLine)
                }
                HStack(spacing: HealthDoctorMetrics.spaceXS) {
                    Circle()
                        .fill(tint)
                        .frame(width: HealthDoctorMetrics.statusDotSize, height: HealthDoctorMetrics.statusDotSize)
                    Text(item.detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(HealthDoctorMetrics.singleLine)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HealthDoctorMetrics.spaceMD)
        .padding(.vertical, HealthDoctorMetrics.spaceSM)
        .background(
            Color.primary.opacity(HealthDoctorMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous)
                .strokeBorder(
                    tint.opacity(HealthDoctorMetrics.pillBorderOpacity),
                    lineWidth: HealthDoctorMetrics.borderWidth
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: HealthDoctorMetrics.radiusMD, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.label): \(item.detail)")
    }
}
