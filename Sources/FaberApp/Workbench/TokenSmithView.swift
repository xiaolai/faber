import FaberSpecRegistry
import FaberTokens
import SwiftUI
import UniformTypeIdentifiers

/// Token Smith 3-column workbench mode:
/// Left: W3C DTCG 2025.10 token tree
/// Center: Live native SwiftUI specimen sheet rendered from `FaberTokens` + emitted DS preview
/// Right: Dual WCAG 2.2 AA + APCA `Lc` contrast & CJK+Latin typography audit + Export DS action
struct TokenSmithView: View {
    @Bindable var workbench: WorkbenchViewModel
    @State private var isChoosingExportFolder = false

    var body: some View {
        HStack(spacing: 0) {
            tokenTreeSidebar
                .frame(width: WorkbenchMetrics.sidebarWidth)
                .frame(maxHeight: .infinity)
                .clipped()

            columnSeparator

            specimenCenterStage
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            columnSeparator

            auditInspector
                .frame(width: WorkbenchMetrics.inspectorWidth)
                .frame(maxHeight: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .scrollEdgeEffectStyle(.none, for: .top)
        .fileImporter(
            isPresented: $isChoosingExportFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let folder = urls.first {
                let accessed = folder.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        folder.stopAccessingSecurityScopedResource()
                    }
                }
                workbench.exportDesignSystem(to: folder)
            }
        }
    }

    // MARK: - Left Column: DTCG 2025.10 Token Tree

    private var tokenTreeSidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    sectionHeader("DTCG 2025.10 Tokens")
                    Text("\(workbench.resolvedTokenSet.tokens.count) resolved tokens")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                ForEach(workbench.tokenGroups) { group in
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                        sectionHeader(group.title)

                        ForEach(group.tokens) { token in
                            let isSelected = workbench.selectedToken?.path == token.path
                            Button {
                                workbench.selectedTokenPath = token.path
                            } label: {
                                HStack(spacing: WorkbenchMetrics.spaceSM) {
                                    tokenLeadingPreview(for: token)
                                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                                        Text(token.path)
                                            .font(.caption.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(tokenSummaryValue(for: token))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .monospaced()
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, WorkbenchMetrics.spaceXS)
                                .padding(.horizontal, WorkbenchMetrics.spaceSM)
                                .background(
                                    isSelected
                                        ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.top, WorkbenchMetrics.topClearance)
            .padding(.horizontal, WorkbenchMetrics.spaceLG)
            .padding(.bottom, WorkbenchMetrics.spaceLG)
        }
        .scrollEdgeEffectStyle(.none, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
        .background(Color(nsColor: .textBackgroundColor))
    }

    // MARK: - Center Column: Live Specimen Sheet & Generated DS

    private var specimenCenterStage: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXL) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                        Text("Live Native Specimen")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Rendered directly from resolved W3C DTCG 2025.10 tokens")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Target Ecosystem", selection: Binding(
                        get: { workbench.selectedEcosystem },
                        set: { workbench.selectEcosystem($0) }
                    )) {
                        ForEach(TokenEcosystem.allCases) { eco in
                            Text(eco.displayName).tag(eco)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }

                liveSpecimenCard
                colorPaletteSpecimen
                emittedArtifactPreview
            }
            .frame(maxWidth: WorkbenchMetrics.specimenMaxWidth, alignment: .leading)
            .padding(.top, WorkbenchMetrics.topClearance)
            .padding(.horizontal, WorkbenchMetrics.spaceXXL)
            .padding(.bottom, WorkbenchMetrics.spaceXXL)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollEdgeEffectStyle(.none, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var liveSpecimenCard: some View {
        let surface = resolvedColor("color.surface.primary", fallback: Color(nsColor: .textBackgroundColor))
        let elevated = resolvedColor("color.surface.elevated", fallback: Color(nsColor: .controlBackgroundColor))
        let primaryText = resolvedColor("color.text.primary", fallback: .primary)
        let secondaryText = resolvedColor("color.text.secondary", fallback: .secondary)
        let accent = resolvedColor("color.accent.primary", fallback: .accentColor)
        let ready = resolvedColor("color.status.ready", fallback: .green)

        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            Text("Typography & Concentric Geometry")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(secondaryText)

            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                Text("Faber Studio — 工艺与秩序")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(primaryText)

                Text("Bilingual CJK + Latin body copy validates 1.5x–1.7x vertical rhythm across macOS, Web, iOS, Android, Linux, Windows, and HarmonyOS. 中英文混排在严格字号与行高约束下保持清晰透气。")
                    .font(.body)
                    .foregroundStyle(secondaryText)
                    .lineSpacing(WorkbenchMetrics.spaceXS)

                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Text("Primary Action")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(elevated)
                        .padding(.horizontal, WorkbenchMetrics.spaceMD)
                        .padding(.vertical, WorkbenchMetrics.spaceXS)
                        .background(accent, in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))

                    Text("Verified Ready")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ready)
                        .padding(.horizontal, WorkbenchMetrics.spaceSM)
                        .padding(.vertical, WorkbenchMetrics.spaceXS)
                        .background(
                            ready.opacity(WorkbenchMetrics.badgeFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                        )
                    Spacer(minLength: 0)
                }
            }
            .padding(WorkbenchMetrics.spaceMD)
            .background(
                elevated,
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.sampleConcentricInnerRadius)
            )
        }
        .padding(WorkbenchMetrics.sampleConcentricInset)
        .background(
            surface,
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.sampleConcentricOuterRadius)
        )
        .overlay(
            RoundedRectangle(cornerRadius: WorkbenchMetrics.sampleConcentricOuterRadius)
                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        )
    }

    private var colorPaletteSpecimen: some View {
        let colorTokens = workbench.resolvedTokenSet.tokens.filter { token in
            if case .color = token.value { return true }
            return false
        }

        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("Color Palette")
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: WorkbenchMetrics.gridColumnsMinimum), spacing: WorkbenchMetrics.spaceSM)],
                spacing: WorkbenchMetrics.spaceSM
            ) {
                ForEach(colorTokens) { token in
                    if case .color(let srgb) = token.value {
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                .fill(WorkbenchViewModel.swiftUIColor(from: srgb))
                                .frame(height: WorkbenchMetrics.specimenSwatchHeight)
                                .overlay(
                                    RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                        .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.hairlineWidth)
                                )
                            Text(token.path)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(srgb.hexString)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospaced()
                        }
                        .padding(WorkbenchMetrics.spaceSM)
                        .background(
                            Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                        )
                    }
                }
            }
        }
    }

    private var emittedArtifactPreview: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack {
                sectionHeader("Generated \(workbench.emittedDSArtifact.fileName)")
                Spacer()
                Text(String(workbench.emittedDSArtifact.sha256.prefix(WorkbenchMetrics.shaPrefixLength)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospaced()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                Text(workbench.emittedDSArtifact.content)
                    .font(.caption)
                    .monospaced()
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(WorkbenchMetrics.spaceMD)
            }
            .frame(minHeight: WorkbenchMetrics.codeEditorMinHeight, alignment: .topLeading)
            .background(
                Color.primary.opacity(WorkbenchMetrics.codeBlockFillOpacity),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
            )
            .overlay(
                RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                    .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.hairlineWidth)
            )
        }
    }

    // MARK: - Right Column: WCAG 2.2 AA + APCA Lc & Typography Audit

    private var auditInspector: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                    contrastSummarySection
                    typographyCraftSection
                    provenanceSection
                }
                .padding(.top, WorkbenchMetrics.inspectorTopPadding)
                .padding(.horizontal, WorkbenchMetrics.spaceLG)
                .padding(.bottom, WorkbenchMetrics.spaceLG)
            }
            .controlSize(.small)
            .scrollEdgeEffectStyle(.none, for: .top)
            .scrollEdgeEffectStyle(.none, for: .bottom)

            exportFooter
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var contrastSummarySection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack {
                sectionHeader("WCAG 2.2 AA + APCA Lc")
                Spacer()
                Text("\(workbench.contrastPassingCount)/\(workbench.contrastTotalCount)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(workbench.contrastReport.passed ? .green : .red)
            }

            ForEach(workbench.contrastReport.findings) { finding in
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    HStack {
                        Text(finding.pairName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(WorkbenchMetrics.compactLineLimit)
                        Spacer()
                        statusBadge(passed: finding.passed)
                    }

                    HStack(spacing: WorkbenchMetrics.spaceMD) {
                        Text(String(format: "WCAG %.2f:1", finding.wcagRatio))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(finding.wcagPassed ? Color.secondary : Color.red)
                        Text(String(format: "APCA Lc %.1f", abs(finding.apcaLc)))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(finding.apcaPassed ? Color.secondary : Color.red)
                    }
                }
                .padding(WorkbenchMetrics.spaceSM)
                .background(
                    Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                )
            }
        }
    }

    private var typographyCraftSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack {
                sectionHeader("Typography & Concentricity")
                Spacer()
                statusBadge(passed: workbench.typographyReport.passed)
            }

            if workbench.typographyReport.passed {
                Text("Scalable body units, 1.5x–1.7x CJK+Latin leading, and concentric corner radii verified.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(workbench.typographyReport.violations) { violation in
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text(violation.code)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                        Text(violation.message)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(WorkbenchMetrics.spaceSM)
                    .background(
                        Color.red.opacity(WorkbenchMetrics.warningFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    )
                }
            }
        }
    }

    private var provenanceSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            sectionHeader("Token Lock SHA-256")
            Text(workbench.provenanceSHA)
                .font(.caption2)
                .monospaced()
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var exportFooter: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            if let message = workbench.lastTokenExportMessage {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(WorkbenchMetrics.compactLineLimit)
            }

            Button {
                isChoosingExportFolder = true
            } label: {
                Label("Export Design System…", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(WorkbenchMetrics.spaceLG)
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }

    private func statusBadge(passed: Bool) -> some View {
        Text(passed ? "PASS" : "FAIL")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(passed ? .green : .red)
            .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
            .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
            .background(
                (passed ? Color.green : Color.red).opacity(WorkbenchMetrics.badgeFillOpacity),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
            )
    }

    @ViewBuilder
    private func tokenLeadingPreview(for token: ResolvedToken) -> some View {
        switch token.value {
        case .color(let srgb):
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
                .fill(WorkbenchViewModel.swiftUIColor(from: srgb))
                .frame(width: WorkbenchMetrics.swatchSize, height: WorkbenchMetrics.swatchSize)
                .overlay(
                    RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
                        .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.hairlineWidth)
                )
        case .typography:
            Image(systemName: "textformat")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: WorkbenchMetrics.swatchSize, height: WorkbenchMetrics.swatchSize)
        default:
            Image(systemName: "ruler")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: WorkbenchMetrics.swatchSize, height: WorkbenchMetrics.swatchSize)
        }
    }

    private func tokenSummaryValue(for token: ResolvedToken) -> String {
        switch token.value {
        case .color(let c): c.hexString
        case .dimension(let d): "\(Int(d.value.rounded()))\(d.unit.rawValue)"
        case .typography(let t): "\(t.fontSize.value)\(t.fontSize.unit.rawValue) / \(t.lineHeight)"
        case .fontWeight(let w): "weight \(w)"
        case .durationMs(let ms): "\(Int(ms.rounded()))ms"
        case .number(let n): "\(n)"
        case .fontFamily(let f): f.first ?? "system"
        case .cubicBezier: "cubic-bezier"
        case .string(let s): s
        }
    }

    private func resolvedColor(_ path: String, fallback: Color) -> Color {
        guard let c = workbench.resolvedTokenSet.color(at: path) else { return fallback }
        return WorkbenchViewModel.swiftUIColor(from: c)
    }

    private var columnSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(WorkbenchMetrics.columnSeparatorOpacity))
            .frame(width: 1)
            .ignoresSafeArea(.container, edges: .top)
    }
}
