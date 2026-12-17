#if !FABER_APP_STORE
import FaberConformance
import Observation
import SwiftUI

@Observable
@MainActor
final class HIGAtlasViewModel {
    var patterns: [CrosswalkPattern] = []
    var selectedPatternId: String?
    var searchQuery: String = ""
    var loadError: String?

    private let registry: GuidelinesRegistry

    init(registry: GuidelinesRegistry = GuidelinesRegistry()) {
        self.registry = registry
        load()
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
    }
}

/// `⌘⇧H` Utility Window presenting the curated 9-pattern × 7-OS HIG crosswalk (including Linux GNOME/Adwaita).
struct HIGAtlasWindowView: View {
    @State private var viewModel = HIGAtlasViewModel()

    private let orderedPlatforms: [(key: String, title: String, symbol: String)] = [
        ("apple", "Apple (macOS & iOS)", "apple.logo"),
        ("web", "Web (WCAG / HTML)", "globe"),
        ("android", "Android (Material 3)", "iphone.gen3"),
        ("windows", "Windows 11 (Fluent 2)", "rectangle.grid.2x2"),
        ("linux", "Linux (GNOME / Libadwaita)", "terminal"),
        ("harmonyos", "HarmonyOS NEXT", "apps.iphone"),
    ]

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
            .searchable(text: $viewModel.searchQuery, prompt: "Search 9 HIG patterns…")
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
    }

    private func patternDetailView(_ pattern: CrosswalkPattern) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    Text(pattern.title)
                        .font(.title2.weight(.bold))
                    Text(pattern.intent)
                        .font(.body)
                        .foregroundStyle(.secondary)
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
                    ForEach(orderedPlatforms, id: \.key) { plat in
                        platformCrosswalkCard(
                            title: plat.title,
                            symbol: plat.symbol,
                            entry: pattern.platforms[plat.key]
                        )
                    }
                }
            }
            .padding(WorkbenchMetrics.spaceXL)
        }
    }

    private func platformCrosswalkCard(
        title: String,
        symbol: String,
        entry: CrosswalkPlatformEntry?
    ) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Image(systemName: symbol)
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
            }

            if let entry {
                if !entry.nativeConstructs.isEmpty {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text("Native Constructs")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(entry.nativeConstructs, id: \.self) { construct in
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
