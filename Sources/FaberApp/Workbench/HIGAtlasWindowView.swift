#if !FABER_APP_STORE
import FaberConformance
import Observation
import SwiftUI

struct NativeOSColumn: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let symbol: String
    let sourceKey: String
}

@Observable
@MainActor
final class HIGAtlasViewModel {
    static let nativeOSColumns: [NativeOSColumn] = [
        NativeOSColumn(id: "macos", title: "macOS", symbol: "desktopcomputer", sourceKey: "apple"),
        NativeOSColumn(id: "ios", title: "iOS", symbol: "iphone", sourceKey: "apple"),
        NativeOSColumn(id: "android", title: "Android", symbol: "iphone.gen3", sourceKey: "android"),
        NativeOSColumn(id: "windows", title: "Windows 11", symbol: "rectangle.grid.2x2", sourceKey: "windows"),
        NativeOSColumn(id: "linux", title: "Linux", symbol: "terminal", sourceKey: "linux"),
        NativeOSColumn(id: "harmonyos", title: "HarmonyOS NEXT", symbol: "apps.iphone", sourceKey: "harmonyos"),
        NativeOSColumn(id: "web", title: "Web", symbol: "globe", sourceKey: "web"),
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

    func nativeConstructs(for column: NativeOSColumn, entry: CrosswalkPlatformEntry?) -> [String] {
        guard let entry else { return [] }
        guard column.sourceKey == "apple" else { return entry.nativeConstructs }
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

/// `⌘⇧H` Utility Window presenting the curated 9-pattern × 7-OS HIG crosswalk (including Linux GNOME/Adwaita).
struct HIGAtlasWindowView: View {
    var workbench: WorkbenchViewModel?
    @State private var viewModel: HIGAtlasViewModel
    @State private var eraDigestExpanded = false
    @State private var pendingAdoption: FaberEraTargetEditor.Adoption?

    init(workbench: WorkbenchViewModel? = nil) {
        self.workbench = workbench
        _viewModel = State(initialValue: HIGAtlasViewModel())
    }

    var body: some View {
        NavigationSplitView {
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
            .searchable(text: $viewModel.searchQuery, placement: .sidebar, prompt: "Search 9 HIG patterns…")
            .navigationSplitViewColumnWidth(min: WorkbenchMetrics.atlasSidebarWidth, ideal: WorkbenchMetrics.atlasSidebarWidth)
        } detail: {
            if let error = viewModel.loadError {
                ContentUnavailableView(
                    "Unable to Load HIG Atlas",
                    systemImage: "book.closed",
                    description: Text(error)
                )
            } else if let pattern = viewModel.selectedPattern {
                patternDetailView(pattern)
            } else {
                ContentUnavailableView("Select a Pattern", systemImage: "book")
            }
        }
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
            Text(confirmMessage)
        }
    }

    private var confirmMessage: String {
        let key = pendingAdoption?.platformKey ?? "platform"
        let field = pendingAdoption?.field ?? "targetOS"
        return "Writes platforms.\(key).\(field) in faber.yaml. minOS, source, and virtual machines stay unchanged. The next Review tags new findings era-shift."
    }

    private func reloadDigest() {
        viewModel.reloadDigest(projectYAML: workbench?.projectYAMLForAtlas)
        workbench?.higAtlasNeedsAttention = viewModel.atlasNeedsAttention
    }

    private func patternDetailView(_ pattern: CrosswalkPattern) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                eraDigestSection

                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    HStack(spacing: WorkbenchMetrics.spaceSM) {
                        Text(pattern.title)
                            .font(.title2.weight(.bold))
                        if viewModel.atlasNeedsAttention {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                                .accessibilityLabel("Era or runtime needs attention")
                        }
                        Spacer(minLength: 0)
                    }
                    Text(pattern.intent)
                        .font(.body)
                        .foregroundStyle(.secondary)
                    Text("Native component crosswalk · \(WorkbenchMetrics.nativeOSCount) platforms")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                if !pattern.sharedInvariants.isEmpty {
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                            Text("Shared Invariants")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)
                            ForEach(pattern.sharedInvariants, id: \.self) { invariant in
                                Label(invariant, systemImage: "checkmark.shield")
                                    .font(.callout)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(WorkbenchMetrics.spaceMD)
                    .background(
                        Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                    )
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: WorkbenchMetrics.atlasCardMinWidth), spacing: WorkbenchMetrics.spaceMD)],
                    spacing: WorkbenchMetrics.spaceMD
                ) {
                    ForEach(HIGAtlasViewModel.nativeOSColumns) { column in
                        platformCrosswalkCard(
                            column: column,
                            entry: pattern.platforms[column.sourceKey] ?? pattern.platforms[column.id]
                        )
                    }
                }
            }
            .padding(WorkbenchMetrics.spaceXL)
        }
    }

    private var eraDigestSection: some View {
        DisclosureGroup(isExpanded: $eraDigestExpanded) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                ForEach(viewModel.eraCards) { card in
                    eraCard(card)
                }
            }
            .padding(.top, WorkbenchMetrics.spaceSM)
        } label: {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Text("Era & Runtime")
                    .font(.callout.weight(.semibold))
                if viewModel.atlasNeedsAttention {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                }
                Spacer(minLength: 0)
                Text("Quiet digest")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    static func digestAttributedLine(_ line: String) -> AttributedString {
        (try? AttributedString(
            markdown: line,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(line)
    }

    private func eraCard(_ card: EraRuntimeCard) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            Text(card.title)
                .font(.caption.weight(.semibold))
            ForEach(Array(card.lines.prefix(WorkbenchMetrics.digestLineCount).enumerated()), id: \.offset) { _, line in
                Text(Self.digestAttributedLine(line))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                digestChip(card.designChip, tint: Color.accentColor)
                digestChip(card.toolsChip, tint: card.toolsChip.contains("missing") ? Color.orange : Color.green)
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
        .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
    }

    private func digestChip(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
            .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
            .background(tint.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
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

    private func platformCrosswalkCard(
        column: NativeOSColumn,
        entry: CrosswalkPlatformEntry?
    ) -> some View {
        let constructs = viewModel.nativeConstructs(for: column, entry: entry)
        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Image(systemName: column.symbol)
                    .foregroundStyle(Color.accentColor)
                Text(column.title)
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
            }

            if let entry {
                if let primary = constructs.first {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text("Native component")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(primary)
                            .font(.caption.weight(.semibold))
                        ForEach(Array(constructs.dropFirst()), id: \.self) { construct in
                            Text("• \(construct)")
                                .font(.caption2)
                                .monospaced()
                        }
                    }
                }

                if !entry.keyRules.isEmpty {
                    Text("Rules: \(entry.keyRules.joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if !entry.antiPatterns.isEmpty {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text("Avoid")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                        ForEach(entry.antiPatterns, id: \.self) { anti in
                            Text("× \(anti)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !entry.notes.isEmpty {
                    Text(entry.notes)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            } else {
                Text("Crosswalk specification scheduled for upcoming rule pack.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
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
#endif
