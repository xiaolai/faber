#if DirectStudio && !FABER_APP_STORE
import FaberConformance
import Observation
import SwiftUI

struct NativeOSColumn: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let symbol: String
    let sourceKey: String
    let designSystemName: String
}

@Observable
@MainActor
final class HIGAtlasViewModel {
    static let nativeOSColumns: [NativeOSColumn] = [
        NativeOSColumn(id: "macos", title: "macOS", symbol: "desktopcomputer", sourceKey: "apple", designSystemName: "Apple HIG"),
        NativeOSColumn(id: "ios", title: "iOS", symbol: "iphone", sourceKey: "apple", designSystemName: "Apple HIG"),
        NativeOSColumn(id: "android", title: "Android", symbol: "iphone.gen3", sourceKey: "android", designSystemName: "Material 3"),
        NativeOSColumn(id: "windows", title: "Windows 11", symbol: "rectangle.grid.2x2", sourceKey: "windows", designSystemName: "Fluent 2"),
        NativeOSColumn(id: "linux", title: "Linux", symbol: "terminal", sourceKey: "linux", designSystemName: "GNOME HIG / Libadwaita"),
        NativeOSColumn(id: "harmonyos", title: "HarmonyOS NEXT", symbol: "apps.iphone", sourceKey: "harmony", designSystemName: "HarmonyOS Design"),
        NativeOSColumn(id: "web", title: "Web", symbol: "globe", sourceKey: "web", designSystemName: "Web Standards / WCAG"),
    ]

    var patterns: [CrosswalkPattern] = []
    var selectedPatternId: String?
    var searchQuery: String = ""
    var loadError: String?
    var eraCards: [EraRuntimeCard] = []

    private let registry: GuidelinesRegistry

    init(registry: GuidelinesRegistry = GuidelinesRegistry()) {
        self.registry = registry
        load()
    }

    var atlasNeedsAttention: Bool {
        eraCards.contains(where: \.needsAttention)
    }

    func entry(for column: NativeOSColumn, in pattern: CrosswalkPattern) -> CrosswalkPlatformEntry? {
        pattern.platforms[column.id] ?? pattern.platforms[column.sourceKey]
    }

    func eraCard(for column: NativeOSColumn) -> EraRuntimeCard? {
        eraCards.first { $0.platformKey == column.id || $0.platformKey == column.sourceKey }
    }

    func nativeConstructs(for column: NativeOSColumn, entry: CrosswalkPlatformEntry?) -> [String] {
        guard let entry else { return [] }
        guard entry.platform == "apple" else { return entry.nativeConstructs }
        let iosHints = ["ios", "iphone", "tabview", "44pt", "44x44"]
        let macHints = ["macos", "mac ", "navigationsplitview", "inspector", "toolbar", "glass", "hiddentitlebar"]
        let filtered = entry.nativeConstructs.filter { construct in
            let line = construct.lowercased()
            let ios = iosHints.contains { line.contains($0) }
            let mac = macHints.contains { line.contains($0) }
            if column.id == "ios" { return !mac || ios }
            if column.id == "macos" { return !ios || mac }
            return true
        }
        if !filtered.isEmpty { return filtered }
        return entry.notes.isEmpty ? entry.nativeConstructs : [entry.notes]
    }

    var filteredPatterns: [CrosswalkPattern] {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return patterns }
        return patterns.filter { pattern in
            pattern.title.lowercased().contains(needle)
                || pattern.intent.lowercased().contains(needle)
                || pattern.id.lowercased().contains(needle)
        }
    }

    var selectedPattern: CrosswalkPattern? {
        if let id = selectedPatternId, let matched = filteredPatterns.first(where: { $0.id == id }) {
            return matched
        }
        return filteredPatterns.first
    }

    func load() {
        do {
            patterns = try registry.loadCrosswalk()
            selectedPatternId = patterns.first?.id
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
        reloadDigest(projectYAML: nil)
    }

    func reloadDigest(projectYAML: String?) {
        let directory = try? registry.resolveGuidelinesDirectory()
        eraCards = FaberEraDigest.cards(guidelinesDirectory: directory, projectYAML: projectYAML)
    }
}

/// Left sidebar for the Design Atlas mode inside the unified single-window shell.
struct DesignAtlasSidebarView: View {
    @Bindable var viewModel: HIGAtlasViewModel

    var body: some View {
        List(viewModel.filteredPatterns, selection: $viewModel.selectedPatternId) { pattern in
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                Text(pattern.title)
                    .font(.callout.weight(.semibold))
                Text(pattern.intent)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(WorkbenchMetrics.compactLineLimit)
            }
            .padding(.vertical, WorkbenchMetrics.spaceXS)
            .tag(pattern.id)
        }
        .searchable(text: $viewModel.searchQuery, placement: .sidebar, prompt: "Search design patterns")
    }
}

/// Center stage for the Design Atlas mode: curated 9-pattern × 7-OS crosswalk with authentic OS design system labels.
struct DesignAtlasDetailView: View {
    @Bindable var viewModel: HIGAtlasViewModel
    @Binding var selectedPlatformFilter: String?

    private var visibleColumns: [NativeOSColumn] {
        guard let selectedPlatformFilter else {
            return HIGAtlasViewModel.nativeOSColumns
        }
        return HIGAtlasViewModel.nativeOSColumns.filter { $0.id == selectedPlatformFilter }
    }

    var body: some View {
        Group {
            if let error = viewModel.loadError {
                ContentUnavailableView(
                    "Unable to Load Design Atlas",
                    systemImage: "book.closed",
                    description: Text(error)
                )
            } else if let pattern = viewModel.selectedPattern {
                patternDetailView(pattern)
            } else {
                ContentUnavailableView("Select a Pattern", systemImage: "book")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func patternDetailView(_ pattern: CrosswalkPattern) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    Text(pattern.title)
                        .font(.title2.weight(.bold))
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(pattern.intent)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Native component crosswalk · \(WorkbenchMetrics.nativeOSCount) platforms")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                platformFilterStrip

                LazyVGrid(
                    columns: [
                        GridItem(
                            .adaptive(minimum: WorkbenchMetrics.atlasCardMinWidth),
                            spacing: WorkbenchMetrics.spaceLG,
                            alignment: .top
                        ),
                    ],
                    spacing: WorkbenchMetrics.spaceLG
                ) {
                    ForEach(visibleColumns) { column in
                        if let entry = viewModel.entry(for: column, in: pattern) {
                            platformCrosswalkCard(column: column, entry: entry)
                        }
                    }
                }
            }
            .padding(WorkbenchMetrics.spaceXL)
        }
    }

    private var platformFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                filterButton(title: "All (\(WorkbenchMetrics.nativeOSCount))", isSelected: selectedPlatformFilter == nil) {
                    selectedPlatformFilter = nil
                }

                ForEach(HIGAtlasViewModel.nativeOSColumns) { column in
                    filterButton(title: column.title, isSelected: selectedPlatformFilter == column.id) {
                        selectedPlatformFilter = (selectedPlatformFilter == column.id) ? nil : column.id
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func filterButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        if isSelected {
            Button(title, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else {
            Button(title, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private func platformCrosswalkCard(
        column: NativeOSColumn,
        entry: CrosswalkPlatformEntry
    ) -> some View {
        let constructs = viewModel.nativeConstructs(for: column, entry: entry)
        let era = viewModel.eraCard(for: column)

        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            HStack(alignment: .top, spacing: WorkbenchMetrics.spaceSM) {
                Image(systemName: column.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: WorkbenchMetrics.atlasPlatformIconSize, height: WorkbenchMetrics.atlasPlatformIconSize)
                    .background(
                        Color.accentColor.opacity(WorkbenchMetrics.atlasPlatformIconFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.atlasBadgeCornerRadius)
                    )
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                    Text(column.title)
                        .font(.headline)
                    Text(column.designSystemName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let era {
                    DesignAtlasDigestChip(title: era.designChip, tint: era.needsAttention ? Color.accentColor : Color.secondary)
                }
            }

            if !constructs.isEmpty {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.atlasCardRowSpacing) {
                    Text("Native Components")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    ForEach(constructs, id: \.self) { construct in
                        HStack(alignment: .firstTextBaseline, spacing: WorkbenchMetrics.spaceSM) {
                            Image(systemName: "cube")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            Text(construct)
                                .font(.callout.monospaced())
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if !entry.antiPatterns.isEmpty {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.atlasCardRowSpacing) {
                    Text("Avoid")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                        .textCase(.uppercase)
                    ForEach(entry.antiPatterns, id: \.self) { anti in
                        HStack(alignment: .firstTextBaseline, spacing: WorkbenchMetrics.spaceSM) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                            Text(anti)
                                .font(.callout)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if !entry.notes.isEmpty {
                Text(entry.notes)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !entry.keyRules.isEmpty {
                RuleBadgeFlowLayout(
                    horizontalSpacing: WorkbenchMetrics.atlasRuleBadgeSpacing,
                    verticalSpacing: WorkbenchMetrics.atlasRuleBadgeSpacing
                ) {
                    ForEach(entry.keyRules, id: \.self) { rule in
                        Text(rule)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, WorkbenchMetrics.atlasRuleBadgeHorizontalPadding)
                            .padding(.vertical, WorkbenchMetrics.atlasRuleBadgeVerticalPadding)
                            .background(
                                Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                                in: Capsule()
                            )
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                                        lineWidth: WorkbenchMetrics.hairlineWidth
                                    )
                            }
                    }
                }
            }
        }
        .padding(WorkbenchMetrics.spaceLG)
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
        )
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Right inspector for the Design Atlas mode: hosts Shared Invariants + Era & Runtime Digest.
struct DesignAtlasInspectorView: View {
    @Bindable var viewModel: HIGAtlasViewModel
    var workbench: WorkbenchViewModel?
    @Binding var pendingAdoption: FaberEraTargetEditor.Adoption?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                if let pattern = viewModel.selectedPattern, !pattern.sharedInvariants.isEmpty {
                    sharedInvariantsSection(pattern.sharedInvariants)
                }
                eraRuntimeDigestSection
            }
            .padding(.top, WorkbenchMetrics.spaceMD)
            .padding(.horizontal, WorkbenchMetrics.spaceLG)
            .padding(.bottom, WorkbenchMetrics.spaceXL)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
    }

    private func sharedInvariantsSection(_ invariants: [String]) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            Text("Shared Invariants")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                    ForEach(invariants, id: \.self) { invariant in
                        HStack(alignment: .firstTextBaseline, spacing: WorkbenchMetrics.spaceSM) {
                            Image(systemName: "checkmark.shield")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            Text(invariant)
                                .font(.callout)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Spacer(minLength: 0)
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

    private var eraRuntimeDigestSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Text("Era & Runtime")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                if viewModel.atlasNeedsAttention {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                        .accessibilityLabel("Era or runtime needs attention")
                }
                Spacer(minLength: 0)
            }

            ForEach(viewModel.eraCards) { card in
                eraCard(card)
            }
        }
    }

    private func eraCard(_ card: EraRuntimeCard) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            Text(card.title)
                .font(.caption.weight(.semibold))
            ForEach(Array(card.lines.prefix(WorkbenchMetrics.digestLineCount).enumerated()), id: \.offset) { _, line in
                Text(HIGAtlasWindowView.digestAttributedLine(line))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                DesignAtlasDigestChip(title: card.designChip, tint: Color.accentColor)
                DesignAtlasDigestChip(title: card.toolsChip, tint: card.toolsChip.contains("missing") ? Color.orange : Color.green)
                Spacer(minLength: 0)
                if card.canAdopt {
                    Button("Use these rules") {
                        stageAdoption(card)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// Stages the write. The confirmation dialog is the only path that calls `commitEraAdoption`.
    private func stageAdoption(_ card: EraRuntimeCard) {
        guard let workbench,
              let adoption = workbench.previewEraAdoption(
                platformKey: card.platformKey,
                field: card.field,
                proposed: card.proposed
              ) else { return }
        pendingAdoption = adoption
    }
}

private struct DesignAtlasDigestChip: View {
    let title: String
    let tint: Color

    var body: some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
            .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
            .background(tint.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
    }
}

/// Backward-compatible wrapper around the 3-column Design Atlas views (used in tests and previews).
struct HIGAtlasWindowView: View {
    var workbench: WorkbenchViewModel?
    @State private var viewModel: HIGAtlasViewModel
    @State private var selectedPlatformFilter: String?
    @State private var pendingAdoption: FaberEraTargetEditor.Adoption?
    @State private var leftSidebarVisible = true
    @State private var isInspectorPresented = true

    init(workbench: WorkbenchViewModel? = nil) {
        self.workbench = workbench
        _viewModel = State(initialValue: HIGAtlasViewModel())
    }

    var body: some View {
        FaberSplitWorkspaceShell(
            leftSidebarVisible: $leftSidebarVisible,
            isInspectorPresented: $isInspectorPresented,
            sidebarMinWidth: WorkbenchMetrics.atlasSidebarWidth,
            sidebarIdealWidth: WorkbenchMetrics.atlasSidebarWidth,
            sidebarMaxWidth: WorkbenchMetrics.sidebarMaxWidth,
            inspectorMinWidth: WorkbenchMetrics.inspectorMinWidth,
            inspectorIdealWidth: WorkbenchMetrics.inspectorWidth,
            inspectorMaxWidth: WorkbenchMetrics.inspectorMaxWidth
        ) {
            DesignAtlasSidebarView(viewModel: viewModel)
        } detail: {
            DesignAtlasDetailView(
                viewModel: viewModel,
                selectedPlatformFilter: $selectedPlatformFilter
            )
        } inspector: {
            DesignAtlasInspectorView(
                viewModel: viewModel,
                workbench: workbench,
                pendingAdoption: $pendingAdoption
            )
        }
        .navigationTitle("Design Atlas")
        .frame(minWidth: WorkbenchMetrics.atlasMinWidth, minHeight: WorkbenchMetrics.atlasMinHeight)
        .onAppear { reloadDigest() }
        .confirmationDialog(
            "Use these rules?",
            isPresented: Binding(
                get: { pendingAdoption != nil },
                set: { if !$0 { pendingAdoption = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Update \(pendingAdoption?.field ?? "targetOS")") {
                if let pendingAdoption {
                    _ = workbench?.commitEraAdoption(pendingAdoption)
                }
                self.pendingAdoption = nil
                reloadDigest()
            }
            Button("Cancel", role: .cancel) {
                pendingAdoption = nil
            }
        } message: {
            Text(Self.eraAdoptionConfirmMessage(for: pendingAdoption))
        }
    }

    static func eraAdoptionConfirmMessage(for adoption: FaberEraTargetEditor.Adoption?) -> String {
        let key = adoption?.platformKey ?? "platform"
        let field = adoption?.field ?? "targetOS"
        return "Writes platforms.\(key).\(field) in faber.yaml. minOS, source, and virtual machines stay unchanged. The next Review tags new findings era-shift."
    }

    static func digestAttributedLine(_ line: String) -> AttributedString {
        (try? AttributedString(
            markdown: line,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(line)
    }

    private func reloadDigest() {
        viewModel.reloadDigest(projectYAML: workbench?.projectYAMLForAtlas)
        workbench?.higAtlasNeedsAttention = viewModel.atlasNeedsAttention
    }
}

private struct RuleBadgeFlowLayout: Layout {
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            maxRowWidth = max(maxRowWidth, currentX + size.width)
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
        }

        return CGSize(width: proposal.width ?? maxRowWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
        }
    }
}
#endif
