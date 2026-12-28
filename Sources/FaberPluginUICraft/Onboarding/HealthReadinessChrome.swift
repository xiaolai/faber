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
/// Uses a plain SwiftUI `Label` inside `.toolbar` so macOS manages Icon Only / Icon and Text /
/// Text Only display modes natively (zero custom `HStack` font sizing or Capsule background).
struct HealthReadinessToolbarButton: View {
    @Bindable var healthModel: HealthDoctorModel
    let action: () -> Void

    var toolbarForegroundColor: Color {
        Self.resolvedToolbarForegroundColor(
            allowHostWindow: healthModel.allowHostWindow,
            tone: healthModel.toolbarTone
        )
    }

    static func resolvedToolbarForegroundColor(allowHostWindow: Bool, tone: QuickCheckTone) -> Color {
        if allowHostWindow {
            return .orange
        }
        switch tone {
        case .ready: return .green
        case .remote: return .blue
        case .pending: return .primary
        case .warning: return .orange
        case .error: return .red
        }
    }

    var body: some View {
        Button(action: action) {
            Label(healthModel.toolbarLabel, systemImage: healthModel.toolbarSymbolName)
                .foregroundStyle(toolbarForegroundColor)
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
/// In compact mode, every target (local or remote) renders a consistent status dot, and remote
/// targets (`lan_ssh` / `verified_remote`) always show a `Remote` pill alongside the dot.
struct TargetReadinessBadge: View {
    let kind: TargetReadinessKind
    var compact: Bool = true
    var isRemote: Bool = false
    var statusWord: TargetTileStatusWord? = nil

    struct DotPresentation: Equatable {
        let color: Color
        let filled: Bool
        let label: String
    }

    static func showsRemotePill(kind: TargetReadinessKind, isRemote: Bool) -> Bool {
        isRemote || kind == .remoteReady
    }

    static func dotPresentation(
        kind: TargetReadinessKind,
        statusWord: TargetTileStatusWord?
    ) -> DotPresentation {
        if let statusWord {
            switch statusWord {
            case .live:
                return DotPresentation(color: .green, filled: true, label: "Live")
            case .sampled:
                return DotPresentation(color: .orange, filled: true, label: "Sampled")
            case .issues:
                return DotPresentation(color: .red, filled: true, label: "Issues")
            case .applying, .starting, .stopping, .provisioning:
                return DotPresentation(color: .accentColor, filled: true, label: statusWord.rawValue)
            case .asleep:
                return DotPresentation(
                    color: Color.secondary.opacity(HealthDoctorMetrics.pillBorderOpacity),
                    filled: false,
                    label: "Asleep"
                )
            case .offline, .settled:
                break
            }
        }
        switch kind {
        case .live:
            return DotPresentation(color: .green, filled: true, label: "Live")
        case .ready:
            return DotPresentation(color: .green, filled: false, label: "Ready")
        case .remoteReady:
            return DotPresentation(
                color: Color.secondary.opacity(HealthDoctorMetrics.pillBorderOpacity),
                filled: true,
                label: "Offline"
            )
        case .configWarning, .degraded:
            return DotPresentation(color: .orange, filled: true, label: kind.label)
        case .incompatible:
            return DotPresentation(color: .red, filled: true, label: kind.label)
        case .needsSetup, .offline:
            return DotPresentation(
                color: Color.secondary.opacity(HealthDoctorMetrics.pillBorderOpacity),
                filled: true,
                label: kind.label
            )
        }
    }

    private var tint: Color {
        kind.tone.swiftUIColor
    }

    var body: some View {
        if compact {
            let showRemote = Self.showsRemotePill(kind: kind, isRemote: isRemote)
            let dot = Self.dotPresentation(kind: kind, statusWord: statusWord)
            HStack(spacing: HealthDoctorMetrics.spaceXS) {
                if showRemote {
                    pillBadge(label: "Remote", symbol: TargetReadinessKind.remoteReady.symbolName, tint: .blue)
                }
                if kind == .needsSetup || kind == .configWarning || kind == .degraded || kind == .incompatible {
                    pillBadge(label: compactLabel, symbol: kind.symbolName, tint: tint)
                }
                Group {
                    if dot.filled {
                        Circle().fill(dot.color)
                    } else {
                        Circle().strokeBorder(dot.color, lineWidth: HealthDoctorMetrics.borderWidth)
                    }
                }
                .frame(width: HealthDoctorMetrics.statusDotSize, height: HealthDoctorMetrics.statusDotSize)
                .help(showRemote ? "\(dot.label) · Remote" : dot.label)
                .accessibilityLabel(showRemote ? "\(dot.label), Remote" : dot.label)
            }
        } else {
            pillBadge(label: kind.label, symbol: kind.symbolName, tint: tint)
        }
    }

    private func pillBadge(label: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: HealthDoctorMetrics.spaceXXS) {
            Image(systemName: symbol)
                .font(.caption2.weight(.semibold))
            Text(label)
                .font(.caption2.weight(.semibold))
                .lineLimit(HealthDoctorMetrics.singleLine)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, HealthDoctorMetrics.spaceSMTight)
        .padding(.vertical, HealthDoctorMetrics.spaceXXS)
        .background(tint.opacity(HealthDoctorMetrics.pillFillOpacity), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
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
