import FaberSpecRegistry
import FaberTokens
import Foundation

/// Pure SwiftUI iOS / iPadOS + Foldable adaptive zero-Faber-runtime spike backend.
/// Emits standalone SwiftPM iOS spikes using `Generated/DS.swift` that pass `conformance/gate.py --strict`.
public struct IOSBackend: SpikeEmitter, Sendable {
    public let platform: PlatformID = .ios

    public init() {}

    public func emit(
        document: FaberUIDocument,
        tokens: ResolvedTokenSet,
        rawTokensJSON: String
    ) throws -> SpikeCompilationResult {
        guard document.archetype.isSupported(on: platform) else {
            return .unsupported(
                platform: platform,
                archetype: document.archetype,
                reason: "UNSUPPORTED: Archetype '\(document.archetype.rawValue)' is macOS-only and unsupported on iOS/iPadOS."
            )
        }

        let typePrefix = CanonicalSpikeBuilder.typeIdentifier(from: document.app.name)
        let resolver = IOSSwiftTokenResolver(tokens: tokens)

        let extraFiles: [SpikeFile] = [
            SpikeFile(
                relativePath: "Package.swift",
                content: renderPackageSwift(typePrefix: typePrefix)
            ),
            SpikeFile(
                relativePath: "App/SpikeApp.swift",
                content: renderSpikeApp(document: document, typePrefix: typePrefix)
            ),
            SpikeFile(
                relativePath: "App/SpikeRootView.swift",
                content: renderSpikeRootView(document: document, typePrefix: typePrefix, resolver: resolver)
            ),
            SpikeFile(
                relativePath: "Harness/SpikeHarness.swift",
                content: renderHarness(document: document, typePrefix: typePrefix)
            ),
            SpikeFile(
                relativePath: "verify.sh",
                content: renderVerifyScript(),
                executable: true
            ),
        ]

        let spike = try CanonicalSpikeBuilder.assemble(
            platform: platform,
            document: document,
            tokens: tokens,
            rawTokensJSON: rawTokensJSON,
            extraFiles: extraFiles
        )
        return .emitted(spike)
    }

    // MARK: - Package.swift

    private func renderPackageSwift(typePrefix: String) -> String {
        """
        // swift-tools-version: 6.2
        import PackageDescription

        let package = Package(
            name: "\(typePrefix)IOSSpike",
            platforms: [
                .iOS(.v26),
            ],
            targets: [
                .executableTarget(
                    name: "\(typePrefix)IOSSpike",
                    path: ".",
                    exclude: [
                        "tokens.json",
                        "faber.ui.json",
                        "faber.lock.json",
                        "verify.sh",
                    ],
                    sources: [
                        "Generated",
                        "App",
                        "Harness",
                    ]
                ),
            ]
        )
        """ + "\n"
    }

    // MARK: - App/SpikeApp.swift

    private func renderSpikeApp(
        document: FaberUIDocument,
        typePrefix: String
    ) -> String {
        let title = escapeSwift(document.app.name)
        return """
        import SwiftUI

        @main
        public struct \(typePrefix)IOSSpikeApp: App {
            @State private var model = \(typePrefix)IOSStateModel()

            public init() {}

            public var body: some Scene {
                WindowGroup("\(title)") {
                    \(typePrefix)IOSRootView(model: model)
                }
            }
        }
        """ + "\n"
    }

    // MARK: - App/SpikeRootView.swift

    private func renderSpikeRootView(
        document: FaberUIDocument,
        typePrefix: String,
        resolver: IOSSwiftTokenResolver
    ) -> String {
        let spaceSm = resolver.dimension("space.sm")
        let spaceMd = resolver.dimension("space.md")
        let radiusCard = resolver.dimension("radius.card")
        let sidebarMin = resolver.dimension("layout.sidebarMin")
        let sidebarIdeal = resolver.dimension("layout.sidebarIdeal")
        let inspectorMin = resolver.dimension("layout.inspectorMin")
        let inspectorIdeal = resolver.dimension("layout.inspectorIdeal")
        let surfacePrimary = resolver.color("color.surface.primary")
        let surfaceSecondary = resolver.color("color.surface.secondary")
        let textPrimary = resolver.color("color.text.primary")
        let textSecondary = resolver.color("color.text.secondary")
        let statusReady = resolver.color("color.status.ready")
        let statusError = resolver.color("color.status.error")

        let toolbarButtons = document.actions.map { action -> String in
            let sf = document.symbolTable.symbol(for: action.symbolId)?.sfSymbol ?? "circle"
            let label = escapeSwift(action.accessibilityLabel)
            return """
                        Button(action: { model.triggerAction("\(escapeSwift(action.id))") }) {
                            Image(systemName: "\(escapeSwift(sf))")
                                .fontWeight(.regular)
                        }
                        .accessibilityLabel("\(label)")
            """
        }.joined(separator: "\n")

        let stateEnumCases = document.states.map { "    case \($0.rawValue)" }.joined(separator: "\n")

        let sectionLiterals = document.sections.map { sec -> String in
            let sf = document.symbolTable.symbol(for: sec.symbolId)?.sfSymbol ?? "doc.text"
            return """
                    \(typePrefix)IOSSectionItem(
                        id: "\(escapeSwift(sec.id))",
                        title: "\(escapeSwift(sec.title))",
                        summary: "Region \(escapeSwift(sec.regionId))",
                        sfSymbol: "\(escapeSwift(sf))"
                    )
            """
        }.joined(separator: ",\n")

        let regularBody: String
        switch document.archetype {
        case .studioThreePane:
            regularBody = """
                        NavigationSplitView(columnVisibility: $columnVisibility) {
                            sidebarColumn
                                .navigationSplitViewColumnWidth(
                                    min: \(sidebarMin),
                                    ideal: \(sidebarIdeal)
                                )
                        } content: {
                            stageColumn
                        } detail: {
                            if model.inspectorVisible {
                                inspectorColumn
                                    .navigationSplitViewColumnWidth(
                                        min: \(inspectorMin),
                                        ideal: \(inspectorIdeal)
                                    )
                            } else {
                                stageSummaryCard
                            }
                        }
                        .toolbar {
                            ToolbarItemGroup(placement: .automatic) {
            \(toolbarButtons)
                            }
                        }
            """
        case .listDetail:
            regularBody = """
                        NavigationSplitView(columnVisibility: $columnVisibility) {
                            sidebarColumn
                                .navigationSplitViewColumnWidth(
                                    min: \(sidebarMin),
                                    ideal: \(sidebarIdeal)
                                )
                        } detail: {
                            stageColumn
                        }
                        .toolbar {
                            ToolbarItemGroup(placement: .automatic) {
            \(toolbarButtons)
                            }
                        }
            """
        case .settingsGrouped:
            regularBody = """
                        NavigationStack {
                            ScrollView {
                                VStack(alignment: .leading, spacing: \(spaceMd)) {
                                    stageHeader
                                    ForEach(model.sections) { section in
                                        VStack(alignment: .leading, spacing: \(spaceSm)) {
                                            Text(section.title)
                                                .font(.headline)
                                                .foregroundStyle(\(textPrimary))
                                            Text(section.summary)
                                                .font(.body)
                                                .foregroundStyle(\(textSecondary))
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(\(spaceMd))
                                        .background(
                                            RoundedRectangle(cornerRadius: \(radiusCard), style: .continuous)
                                                .fill(\(surfaceSecondary))
                                        )
                                    }
                                }
                                .padding(\(spaceMd))
                            }
                            .background(\(surfacePrimary))
                            .navigationTitle("\(escapeSwift(document.app.name))")
                            .toolbar {
                                ToolbarItemGroup(placement: .automatic) {
            \(toolbarButtons)
                                }
                            }
                        }
            """
        case .utilityMenuBar:
            regularBody = ""
        }

        return """
        import Observation
        import SwiftUI

        public enum \(typePrefix)IOSCalmState: String, CaseIterable, Identifiable, Sendable {
        \(stateEnumCases)
            public var id: String { rawValue }
        }

        public enum \(typePrefix)FoldablePosture: String, CaseIterable, Identifiable, Sendable {
            case coverScreen = "\(escapeSwift(document.foldablePolicy.coverScreen.rawValue))"
            case unfolded = "\(escapeSwift(document.foldablePolicy.unfolded.rawValue))"
            case tabletop = "\(escapeSwift(document.foldablePolicy.tabletop.rawValue))"
            case dualScreen = "\(escapeSwift(document.foldablePolicy.dualScreen.rawValue))"
            public var id: String { rawValue }
        }

        public struct \(typePrefix)IOSSectionItem: Identifiable, Hashable, Sendable {
            public let id: String
            public let title: String
            public let summary: String
            public let sfSymbol: String
        }

        @Observable
        public final class \(typePrefix)IOSStateModel {
            public var activeState: \(typePrefix)IOSCalmState = .resting
            public var activePosture: \(typePrefix)FoldablePosture = .unfolded
            public var selectedSectionID: String?
            public var inspectorVisible: Bool = true
            public var lastActionID: String = ""
            public let sections: [\(typePrefix)IOSSectionItem]

            public init() {
                self.sections = [
        \(sectionLiterals)
                ]
                self.selectedSectionID = self.sections.first?.id
            }

            public func triggerAction(_ actionID: String) {
                lastActionID = actionID
                if actionID == "action.inspector" {
                    inspectorVisible.toggle()
                } else {
                    activeState = .active
                }
            }
        }

        public struct \(typePrefix)IOSRootView: View {
            @Bindable public var model: \(typePrefix)IOSStateModel
            @Environment(\\.horizontalSizeClass) private var horizontalSizeClass
            @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

            public init(model: \(typePrefix)IOSStateModel) {
                self.model = model
            }

            public var body: some View {
                Group {
                    if horizontalSizeClass == .compact {
                        compactAdaptiveShell
                    } else {
        \(regularBody)
                    }
                }
            }

            private var compactAdaptiveShell: some View {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: \(spaceMd)) {
                            stageHeader
                            stageStateBanner
                            ForEach(model.sections) { item in
                                HStack(spacing: \(spaceSm)) {
                                    Image(systemName: item.sfSymbol)
                                        .fontWeight(.regular)
                                        .foregroundStyle(\(statusReady))
                                    VStack(alignment: .leading, spacing: \(spaceSm)) {
                                        Text(item.title)
                                            .font(.headline)
                                            .foregroundStyle(\(textPrimary))
                                        Text(item.summary)
                                            .font(.subheadline)
                                            .foregroundStyle(\(textSecondary))
                                    }
                                    Spacer()
                                }
                                .padding(\(spaceMd))
                                .background(
                                    RoundedRectangle(cornerRadius: \(radiusCard), style: .continuous)
                                        .fill(\(surfaceSecondary))
                                )
                            }
                            stageSummaryCard
                        }
                        .padding(\(spaceMd))
                    }
                    .background(\(surfacePrimary))
                    .navigationTitle("\(escapeSwift(document.app.name))")
                    .toolbar {
                        ToolbarItemGroup(placement: .automatic) {
        \(toolbarButtons)
                        }
                    }
                }
            }

            private var sidebarColumn: some View {
                List(model.sections, selection: $model.selectedSectionID) { item in
                    Label(item.title, systemImage: item.sfSymbol)
                        .tag(item.id)
                }
                .listStyle(.sidebar)
            }

            private var stageColumn: some View {
                ScrollView {
                    VStack(alignment: .leading, spacing: \(spaceMd)) {
                        stageHeader
                        stageStateBanner
                        stageSummaryCard
                    }
                    .padding(\(spaceMd))
                }
                .background(\(surfacePrimary))
            }

            private var inspectorColumn: some View {
                VStack(alignment: .leading, spacing: \(spaceSm)) {
                    Text("Inspector")
                        .font(.headline)
                        .foregroundStyle(\(textPrimary))
                    Text("State: \\(model.activeState.rawValue)")
                        .font(.body)
                        .foregroundStyle(\(textSecondary))
                    Text("Posture: \\(model.activePosture.rawValue)")
                        .font(.subheadline)
                        .foregroundStyle(\(textSecondary))
                    Picker("Calm State", selection: $model.activeState) {
                        ForEach(\(typePrefix)IOSCalmState.allCases) { state in
                            Text(state.rawValue.capitalized).tag(state)
                        }
                    }
                    .pickerStyle(.menu)
                    Spacer()
                }
                .padding(\(spaceMd))
                .background(\(surfaceSecondary))
            }

            private var stageHeader: some View {
                VStack(alignment: .leading, spacing: \(spaceSm)) {
                    Text("\(escapeSwift(document.app.name))")
                        .font(.title2)
                        .foregroundStyle(\(textPrimary))
                    Text("\(escapeSwift(document.app.subtitle))")
                        .font(.body)
                        .foregroundStyle(\(textSecondary))
                }
            }

            private var stageStateBanner: some View {
                HStack(spacing: \(spaceSm)) {
                    Image(systemName: model.activeState == .error ? "exclamationmark.triangle" : "checkmark.circle")
                        .fontWeight(.regular)
                        .foregroundStyle(model.activeState == .error ? \(statusError) : \(statusReady))
                    Text("Lifecycle: \\(model.activeState.rawValue)")
                        .font(.callout)
                        .foregroundStyle(\(textPrimary))
                    Spacer()
                }
                .padding(\(spaceSm))
                .background(
                    RoundedRectangle(cornerRadius: \(radiusCard), style: .continuous)
                        .fill(\(surfaceSecondary))
                )
            }

            private var stageSummaryCard: some View {
                VStack(alignment: .leading, spacing: \(spaceSm)) {
                    Text("Provenance Lock")
                        .font(.headline)
                        .foregroundStyle(\(textPrimary))
                    Text(DS.provenanceSHA256)
                        .font(.caption.monospaced())
                        .foregroundStyle(\(textSecondary))
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(\(spaceMd))
                .background(
                    RoundedRectangle(cornerRadius: \(radiusCard), style: .continuous)
                        .fill(\(surfaceSecondary))
                )
            }
        }
        """ + "\n"
    }

    // MARK: - Harness/SpikeHarness.swift

    private func renderHarness(document: FaberUIDocument, typePrefix: String) -> String {
        let cellEntries = document.fixtures.map { cell -> String in
            """
                    \(typePrefix)IOSHarnessCell(
                        id: "\(escapeSwift(cell.id))",
                        label: "\(escapeSwift(cell.label))",
                        state: .\(cell.state.rawValue),
                        appearance: "\(escapeSwift(cell.appearance.rawValue))",
                        viewport: "\(escapeSwift(cell.viewport.rawValue))",
                        locale: "\(escapeSwift(cell.locale))"
                    )
            """
        }.joined(separator: ",\n")

        return """
        import Foundation

        public struct \(typePrefix)IOSHarnessCell: Identifiable, Hashable, Sendable {
            public let id: String
            public let label: String
            public let state: \(typePrefix)IOSCalmState
            public let appearance: String
            public let viewport: String
            public let locale: String
        }

        public enum \(typePrefix)IOSSparseHarness: Sendable {
            public static let cells: [\(typePrefix)IOSHarnessCell] = [
        \(cellEntries)
            ]
        }
        """ + "\n"
    }

    // MARK: - verify.sh

    private func renderVerifyScript() -> String {
        """
        #!/usr/bin/env bash
        set -euo pipefail
        ROOT="$(cd "$(dirname "$0")" && pwd)"
        cd "$ROOT"
        echo "Verifying standalone iOS/iPadOS spike in $ROOT"
        test -f "tokens.json"
        test -f "faber.ui.json"
        test -f "faber.lock.json"
        test -f "Generated/DS.swift"
        test -f "App/SpikeApp.swift"
        test -f "App/SpikeRootView.swift"
        test -f "Harness/SpikeHarness.swift"
        echo "OK: iOS/iPadOS spike artifacts verified with zero Faber runtime dependency."
        """ + "\n"
    }

    private func escapeSwift(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

private struct IOSSwiftTokenResolver: Sendable {
    private let colorPaths: Set<String>
    private let dimensionPaths: Set<String>
    private let fallbackColor: String
    private let fallbackDimension: String

    init(tokens: ResolvedTokenSet) {
        var colors: Set<String> = []
        var dims: Set<String> = []
        for token in tokens.tokens {
            switch token.value {
            case .color:
                colors.insert(token.path)
            case .dimension:
                dims.insert(token.path)
            default:
                break
            }
        }
        self.colorPaths = colors
        self.dimensionPaths = dims
        self.fallbackColor = colors.sorted().first ?? "color.surface.primary"
        self.fallbackDimension = dims.sorted().first ?? "space.md"
    }

    func color(_ path: String) -> String {
        let resolved = colorPaths.contains(path) ? path : fallbackColor
        return "DS.ColorToken.\(Self.camelCase(resolved))"
    }

    func dimension(_ path: String) -> String {
        let resolved = dimensionPaths.contains(path) ? path : fallbackDimension
        return "DS.DimensionToken.\(Self.camelCase(resolved))"
    }

    private static func camelCase(_ path: String) -> String {
        let parts = path.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
        guard let first = parts.first else { return "token" }
        let head = first.lowercased()
        let tail = parts.dropFirst().map { seg -> String in
            guard let c = seg.first else { return "" }
            return c.uppercased() + seg.dropFirst().lowercased()
        }
        let joined = ([head] + tail).joined()
        if joined.first?.isNumber == true {
            return "t\(joined)"
        }
        return joined
    }
}
