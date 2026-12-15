import FaberSpecRegistry
import FaberTokens
import Foundation

/// Pure SwiftUI macOS 26/27 zero-Faber-runtime spike backend.
/// Emits standalone SwiftPM macOS apps passing all 21 empirical scar rules in `conformance/gate.py --strict`.
public struct MacOSBackend: SpikeEmitter, Sendable {
    public let platform: PlatformID = .macos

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
                reason: "UNSUPPORTED: Archetype '\(document.archetype.rawValue)' is not supported on macOS."
            )
        }

        let typePrefix = CanonicalSpikeBuilder.typeIdentifier(from: document.app.name)
        let resolver = SwiftTokenResolver(tokens: tokens)

        let extraFiles: [SpikeFile] = [
            SpikeFile(
                relativePath: "Package.swift",
                content: renderPackageSwift(typePrefix: typePrefix)
            ),
            SpikeFile(
                relativePath: "App/SpikeApp.swift",
                content: renderSpikeApp(document: document, typePrefix: typePrefix, resolver: resolver)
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

    // MARK: - Package.swift (Standalone Zero-Faber-Runtime)

    private func renderPackageSwift(typePrefix: String) -> String {
        """
        // swift-tools-version: 6.2
        import PackageDescription

        let package = Package(
            name: "\(typePrefix)Spike",
            platforms: [
                .macOS(.v26),
            ],
            targets: [
                .executableTarget(
                    name: "\(typePrefix)Spike",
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
        typePrefix: String,
        resolver: SwiftTokenResolver
    ) -> String {
        let title = escapeSwift(document.app.name)
        let sceneBody: String
        switch document.archetype {
        case .utilityMenuBar:
            // STA-002: Static MenuBarExtra icon — never bound to progress/sync state.
            let menuSymbol = document.symbolTable.symbol(for: "status.ready")?.sfSymbol ?? "checkmark.circle"
            sceneBody = """
                    MenuBarExtra("\(title)", systemImage: "\(escapeSwift(menuSymbol))") {
                        \(typePrefix)RootView(model: model)
                    }
                    .menuBarExtraStyle(.window)
            """
        case .studioThreePane, .listDetail, .settingsGrouped:
            sceneBody = """
                    WindowGroup("\(title)") {
                        \(typePrefix)RootView(model: model)
                    }
            """
        }

        return """
        import SwiftUI

        @main
        public struct \(typePrefix)SpikeApp: App {
            @State private var model = \(typePrefix)StateModel()

            public init() {}

            public var body: some Scene {
        \(sceneBody)
            }
        }
        """ + "\n"
    }

    // MARK: - App/SpikeRootView.swift

    private func renderSpikeRootView(
        document: FaberUIDocument,
        typePrefix: String,
        resolver: SwiftTokenResolver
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

        let bodyContent: String
        switch document.archetype {
        case .studioThreePane:
            bodyContent = """
                    NavigationSplitView {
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
            bodyContent = """
                    NavigationSplitView {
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
            // SDK-003: Never use .formStyle(.grouped) or .listStyle(.insetGrouped) on macOS.
            bodyContent = """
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
                    .toolbar {
                        ToolbarItemGroup(placement: .automatic) {
            \(toolbarButtons)
                        }
                    }
            """
        case .utilityMenuBar:
            bodyContent = """
                    VStack(alignment: .leading, spacing: \(spaceSm)) {
                        stageHeader
                        ForEach(model.sections) { section in
                            HStack(spacing: \(spaceSm)) {
                                Image(systemName: section.sfSymbol)
                                    .fontWeight(.regular)
                                    .foregroundStyle(\(statusReady))
                                Text(section.title)
                                    .font(.body)
                                    .foregroundStyle(\(textPrimary))
                                Spacer()
                            }
                            .padding(\(spaceSm))
                            .background(
                                RoundedRectangle(cornerRadius: \(radiusCard), style: .continuous)
                                    .fill(\(surfaceSecondary))
                            )
                        }
                        HStack(spacing: \(spaceSm)) {
            \(toolbarButtons)
                        }
                    }
                    .padding(\(spaceMd))
                    .frame(minWidth: \(sidebarMin), idealWidth: \(sidebarIdeal))
                    .background(\(surfacePrimary))
            """
        }

        let sectionLiterals = document.sections.map { sec -> String in
            let sf = document.symbolTable.symbol(for: sec.symbolId)?.sfSymbol ?? "doc.text"
            return """
                    \(typePrefix)SectionItem(
                        id: "\(escapeSwift(sec.id))",
                        title: "\(escapeSwift(sec.title))",
                        summary: "Region \(escapeSwift(sec.regionId))",
                        sfSymbol: "\(escapeSwift(sf))"
                    )
            """
        }.joined(separator: ",\n")

        return """
        import Observation
        import SwiftUI

        public enum \(typePrefix)CalmState: String, CaseIterable, Identifiable, Sendable {
        \(stateEnumCases)
            public var id: String { rawValue }
        }

        public struct \(typePrefix)SectionItem: Identifiable, Hashable, Sendable {
            public let id: String
            public let title: String
            public let summary: String
            public let sfSymbol: String
        }

        @Observable
        public final class \(typePrefix)StateModel {
            public var activeState: \(typePrefix)CalmState = .resting
            public var selectedSectionID: String?
            public var inspectorVisible: Bool = true
            public var lastActionID: String = ""
            public let sections: [\(typePrefix)SectionItem]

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

        public struct \(typePrefix)RootView: View {
            @Bindable public var model: \(typePrefix)StateModel

            public init(model: \(typePrefix)StateModel) {
                self.model = model
            }

            public var body: some View {
        \(bodyContent)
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
                    Picker("Calm State", selection: $model.activeState) {
                        ForEach(\(typePrefix)CalmState.allCases) { state in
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
                    \(typePrefix)HarnessCell(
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

        public struct \(typePrefix)HarnessCell: Identifiable, Hashable, Sendable {
            public let id: String
            public let label: String
            public let state: \(typePrefix)CalmState
            public let appearance: String
            public let viewport: String
            public let locale: String
        }

        public enum \(typePrefix)SparseHarness: Sendable {
            public static let cells: [\(typePrefix)HarnessCell] = [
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
        echo "Verifying standalone macOS spike in $ROOT"
        test -f "tokens.json"
        test -f "faber.ui.json"
        test -f "faber.lock.json"
        test -f "Generated/DS.swift"
        swift build
        echo "OK: macOS spike built cleanly with zero Faber runtime dependency."
        """ + "\n"
    }

    private func escapeSwift(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

// MARK: - Swift Token Identifier Resolver

private struct SwiftTokenResolver: Sendable {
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

    /// Mirrors `TokenEmitter.camelCaseIdentifier(_:)` exactly.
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
