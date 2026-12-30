import AppKit
import FaberPluginHostUI
import FaberProtocol
import FaberStageCore
import FaberStageRenderer
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Observable state owned exclusively by `StageStudioPluginUI` (zero coupling to `WorkbenchViewModel`).
@Observable
@MainActor
public final class StageStudioViewModel {
    public var document: StageMockDocument {
        didSet { refreshDerivedState() }
    }
    public var activeVariantID: String {
        didSet { refreshDerivedState() }
    }
    public var activeTheme: StageTheme {
        didSet { refreshDerivedState() }
    }
    public var activeLocale: StageLocale {
        didSet { refreshDerivedState() }
    }
    public var showExportPreview: Bool = false
    public var isShowingMockImporter: Bool = false
    public var statusNote: String = "Validated by stage_mock kernel (0 escapes)"

    public private(set) var validationReport: StageValidationReport
    public private(set) var exportPreview: StageExportResult

    public init(document: StageMockDocument = FaberStageDemoCatalog.healthStudioDocument()) {
        let theme = StageTheme(rawValue: document.theme) ?? .light
        let locale = StageLocale(rawValue: document.locale) ?? .en
        let initialVariantID = document.activeVariant
        self.document = document
        self.activeVariantID = initialVariantID
        self.activeTheme = theme
        self.activeLocale = locale
        let report = StageDocumentLoader.validate(
            document,
            requestedVariantID: initialVariantID,
            overrideTheme: theme,
            overrideLocale: locale
        )
        self.validationReport = report
        let resolvedID = report.activeVariantID ?? document.variants.first?.id ?? initialVariantID
        self.exportPreview = FaberStageSwiftUICodegen.export(
            document: document,
            variantID: resolvedID,
            locale: locale
        )
    }

    public var activeVariant: StageVariant? {
        if let found = document.variants.first(where: { $0.id == activeVariantID }) {
            return found
        }
        return document.variants.first
    }

    private func refreshDerivedState() {
        let report = StageDocumentLoader.validate(
            document,
            requestedVariantID: activeVariantID,
            overrideTheme: activeTheme,
            overrideLocale: activeLocale
        )
        validationReport = report
        let resolvedID = report.activeVariantID ?? activeVariant?.id ?? activeVariantID
        exportPreview = FaberStageSwiftUICodegen.export(
            document: document,
            variantID: resolvedID,
            locale: activeLocale
        )
    }

    public func loadIfPresent(fromProject projectURL: URL?, resetOnMissing: Bool = false) {
        guard let projectURL else {
            if resetOnMissing { resetToDemo() }
            return
        }
        let candidates = [
            projectURL.appendingPathComponent("stage.mock.json"),
            projectURL.appendingPathComponent("examples/stage-demos/faber-health-studio.mock.json"),
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let loaded = try? StageDocumentLoader.load(from: url) {
                let report = StageDocumentLoader.validate(loaded)
                if report.ok {
                    document = loaded
                    activeVariantID = report.activeVariantID ?? loaded.activeVariant
                    activeTheme = StageTheme(rawValue: loaded.theme) ?? .light
                    activeLocale = StageLocale(rawValue: loaded.locale) ?? .en
                    statusNote = "Loaded \(url.lastPathComponent)"
                    return
                }
            }
        }
        if resetOnMissing {
            resetToDemo()
            statusNote = "No valid stage.mock.json in \(projectURL.lastPathComponent); reset to demo."
        }
    }

    public func resetToDemo() {
        let demo = FaberStageDemoCatalog.healthStudioDocument()
        document = demo
        activeVariantID = demo.activeVariant
        activeTheme = StageTheme(rawValue: demo.theme) ?? .light
        activeLocale = StageLocale(rawValue: demo.locale) ?? .en
        statusNote = "Demo reloaded (Variants A / B / C)"
    }

    @discardableResult
    public func openMockDocument(from url: URL) -> Bool {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let loaded = try StageDocumentLoader.load(from: url)
            let report = StageDocumentLoader.validate(loaded)
            guard report.ok else {
                statusNote = "Rejected \(url.lastPathComponent): \(report.errors.first ?? "validation code \(report.schemaCode)")"
                return false
            }
            document = loaded
            activeVariantID = report.activeVariantID ?? loaded.activeVariant
            activeTheme = StageTheme(rawValue: loaded.theme) ?? .light
            activeLocale = StageLocale(rawValue: loaded.locale) ?? .en
            statusNote = "Opened \(url.lastPathComponent)"
            return true
        } catch {
            statusNote = "Failed to open \(url.lastPathComponent): \(error.localizedDescription)"
            return false
        }
    }

    public func exportSwiftUIToFile(_ destinationURL: URL) throws {
        let exported = exportPreview
        guard exported.ok else {
            let msg = exported.error ?? "Export blocked by purity guard (code \(exported.purityCode))."
            statusNote = msg
            throw NSError(domain: "FaberStageExport", code: Int(exported.purityCode), userInfo: [
                NSLocalizedDescriptionKey: msg,
            ])
        }
        try Data(exported.source.utf8).write(to: destinationURL, options: .atomic)
        statusNote = "Exported \(destinationURL.lastPathComponent)"
    }

    @discardableResult
    public func copyExportedSwiftUI() -> Bool {
        let exported = exportPreview
        guard exported.ok else {
            statusNote = exported.error ?? "Export blocked by purity guard (code \(exported.purityCode))."
            return false
        }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(exported.source, forType: .string) else {
            statusNote = "Failed to copy SwiftUI code to clipboard"
            return false
        }
        statusNote = "Copied SwiftUI code to clipboard"
        return true
    }

    public var suggestedExportFilename: String {
        let variant = (activeVariant?.id ?? "stage").lowercased()
            .map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" }
        return "StageView-\(String(variant)).swift"
    }
}

/// Tier-2 compile-time SwiftUI mounting adapter for `FaberStage` (`faber.stage-mock`).
/// Mounts strictly through `FaberPluginUIRegistry` and `FaberPluginHostActions` with zero
/// direct coupling to `WorkbenchViewModel` or sibling plugins.
@MainActor
public final class StageStudioPluginUI: FaberPluginUI, ProjectSyncPlugin, MenuCommandsPlugin {
    public let plugin: any FaberPlugin
    public let lensID: String = StageStudioPlugin.lensID
    public let displayName: String = "Stage"
    public let symbolName: String = "wand.and.stars"
    public let placement: FaberPluginPlacement = .secondaryTool
    public let shortcutHint: Character? = "6"
    public let viewModel: StageStudioViewModel

    public init(viewModel: StageStudioViewModel? = nil) {
        self.plugin = StageStudioPlugin()
        self.viewModel = viewModel ?? StageStudioViewModel()
    }

    public func applyStartupPolicy(
        hasProject: Bool,
        restoredPendingUpdate: Bool,
        projectName: String,
        bundleIdentifier: String?,
        projectURL: URL?
    ) {
        if hasProject {
            viewModel.loadIfPresent(fromProject: projectURL)
        }
    }

    public func syncFromHostProject(
        name: String,
        bundleIdentifier: String?,
        projectURL: URL?,
        forceReload: Bool
    ) {
        if forceReload || projectURL != nil {
            viewModel.loadIfPresent(fromProject: projectURL, resetOnMissing: forceReload)
        }
    }

    public func makeSidebarView() -> AnyView {
        AnyView(StageStudioSidebarView(viewModel: viewModel))
    }

    public func makeStageHeaderBar(host: FaberPluginHostActions) -> AnyView {
        AnyView(StageStudioHeaderBar(viewModel: viewModel, host: host))
    }

    public func makeStageView() -> AnyView {
        AnyView(
            StageStudioStageView(viewModel: viewModel)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("faber.stage.root")
        )
    }

    public func makeInspectorView() -> AnyView {
        AnyView(StageStudioInspectorView(viewModel: viewModel))
    }

    public var commandStateSnapshot: [String] {
        [
            "\(viewModel.showExportPreview)",
            "\(viewModel.exportPreview.ok)",
        ]
    }

    public func makeCommandSections(host: FaberPluginHostActions) -> [FaberPluginCommandSection] {
        func isStageLensActive() -> Bool {
            let workspaceOK = (host.activeWorkspaceID() ?? "workbench") == "workbench"
            let lensOK = (host.activeLensID() ?? StageStudioPlugin.lensID) == StageStudioPlugin.lensID
            return workspaceOK && lensOK
        }
        let inStageLens = isStageLensActive()
        return [
            FaberPluginCommandSection(
                id: "faber.stage-mock.commands",
                placement: .afterToolbar,
                items: [
                    FaberPluginCommandItem(
                        id: "stage.open-lens",
                        title: "Open Stage Mock Studio"
                    ) {
                        host.switchToWorkbenchMode()
                        host.activateHostLens(StageStudioPlugin.lensID)
                    },
                    FaberPluginCommandItem(
                        id: "stage.toggle-export-preview",
                        title: "Toggle SwiftUI Export Preview",
                        isDisabled: !inStageLens
                    ) { [viewModel] in
                        guard isStageLensActive() else { return }
                        viewModel.showExportPreview.toggle()
                    },
                ]
            ),
        ]
    }
}

private struct StageStudioSidebarView: View {
    @Bindable var viewModel: StageStudioViewModel

    var body: some View {
        let report = viewModel.validationReport
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: FaberStageTokens.spaceLG) {
                VStack(alignment: .leading, spacing: FaberStageTokens.spaceXXS) {
                    Label(viewModel.document.resolvedTitle(for: viewModel.activeLocale), systemImage: "wand.and.stars")
                        .font(.system(size: FaberStageTokens.fontCardTitle, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(viewModel.document.schema)
                        .font(.system(size: FaberStageTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: FaberStageTokens.spaceXS) {
                    Text("Variants")
                        .font(.system(size: FaberStageTokens.fontCaption, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    ForEach(Array(zip(viewModel.document.variants, report.variantStats)), id: \.0.id) { variant, stat in
                        let selected = variant.id == viewModel.activeVariant?.id
                        Button {
                            viewModel.activeVariantID = variant.id
                        } label: {
                            HStack(spacing: FaberStageTokens.spaceSM) {
                                Text(variant.id)
                                    .font(.system(size: FaberStageTokens.fontCaption, weight: .bold))
                                    .foregroundStyle(selected ? Color.white : Color.accentColor)
                                    .frame(width: FaberStageTokens.spaceXL, height: FaberStageTokens.spaceXL)
                                    .background(
                                        selected ? Color.accentColor : Color.accentColor.opacity(FaberStageTokens.badgeFillOpacity),
                                        in: RoundedRectangle(cornerRadius: FaberStageTokens.radiusXS)
                                    )
                                VStack(alignment: .leading, spacing: FaberStageTokens.hairlineWidth) {
                                    Text(variant.resolvedLabel(for: viewModel.activeLocale))
                                        .font(.system(size: FaberStageTokens.fontBody, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(stat.nodeCount) nodes • depth \(stat.maxDepth)")
                                        .font(.system(size: FaberStageTokens.fontCaption))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: FaberStageTokens.zero)
                            }
                            .padding(FaberStageTokens.spaceSM)
                            .background(
                                selected ? Color.accentColor.opacity(FaberStageTokens.sidebarRowOpacity) : Color.clear,
                                in: RoundedRectangle(cornerRadius: FaberStageTokens.radiusSM)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(height: FaberStageTokens.hairlineWidth)

                VStack(alignment: .leading, spacing: FaberStageTokens.spaceSM) {
                    Text("Appearance & Locale")
                        .font(.system(size: FaberStageTokens.fontCaption, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Picker("Theme", selection: $viewModel.activeTheme) {
                        Text("Light").tag(StageTheme.light)
                        Text("Dark").tag(StageTheme.dark)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Picker("Locale", selection: $viewModel.activeLocale) {
                        Text("EN").tag(StageLocale.en)
                        Text("中文").tag(StageLocale.zh)
                        Text("日本語").tag(StageLocale.ja)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            .padding(FaberStageTokens.spaceLG)
        }
    }
}

private struct StageSwiftFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.swiftSource] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let decoded = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = decoded
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private struct StageStudioHeaderBar: View {
    @Bindable var viewModel: StageStudioViewModel
    let host: FaberPluginHostActions
    @State private var isExportingSwiftFile = false

    var body: some View {
        HStack(spacing: FaberStageTokens.spaceMD) {
            VStack(alignment: .leading, spacing: FaberStageTokens.zero) {
                Text(viewModel.activeVariant?.resolvedLabel(for: viewModel.activeLocale) ?? "No Variant")
                    .font(.system(size: FaberStageTokens.fontCardTitle, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(viewModel.activeVariant?.resolvedSummary(for: viewModel.activeLocale) ?? "Load a stage.mock.v1 document to preview.")
                    .font(.system(size: FaberStageTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .layoutPriority(1)
            Spacer(minLength: FaberStageTokens.spaceSM)
            HStack(spacing: FaberStageTokens.spaceXS) {
                Button("Open Mock JSON…", systemImage: "doc.badge.plus") {
                    viewModel.isShowingMockImporter = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                Button("Reload Demo", systemImage: "arrow.clockwise") {
                    viewModel.resetToDemo()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                Button(viewModel.showExportPreview ? "Show Mock" : "Preview Code", systemImage: viewModel.showExportPreview ? "rectangle.on.rectangle" : "chevron.left.forwardslash.chevron.right") {
                    viewModel.showExportPreview.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                Button("Copy SwiftUI", systemImage: "doc.on.doc") {
                    viewModel.copyExportedSwiftUI()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(!viewModel.exportPreview.ok)
                Button("Export SwiftUI…", systemImage: "square.and.arrow.up") {
                    isExportingSwiftFile = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(!viewModel.exportPreview.ok)
            }
        }
        .padding(.horizontal, FaberStageTokens.spaceLG)
        .padding(.vertical, FaberStageTokens.spaceSM)
        .background {
            ZStack {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .fileImporter(
                        isPresented: $viewModel.isShowingMockImporter,
                        allowedContentTypes: [.json],
                        allowsMultipleSelection: false
                    ) { result in
                        switch result {
                        case .success(let urls):
                            if let url = urls.first {
                                viewModel.openMockDocument(from: url)
                            }
                        case .failure(let error):
                            if (error as? CocoaError)?.code == .userCancelled { return }
                            viewModel.statusNote = "Failed to open mock JSON: \(error.localizedDescription)"
                        }
                    }

                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .fileExporter(
                        isPresented: $isExportingSwiftFile,
                        document: StageSwiftFileDocument(text: viewModel.exportPreview.source),
                        contentType: .swiftSource,
                        defaultFilename: viewModel.suggestedExportFilename
                    ) { result in
                        switch result {
                        case .success(let url):
                            viewModel.statusNote = "Exported \(url.lastPathComponent)"
                        case .failure(let error):
                            if (error as? CocoaError)?.code == .userCancelled { return }
                            viewModel.statusNote = "Export failed: \(error.localizedDescription)"
                        }
                    }
            }
        }
    }
}

public enum StageStudioLayout {
    public static func minimumPreviewWidth(for variant: StageVariant) -> CGFloat? {
        if containsNavigationSplit(variant.root) || containsFloatingInspector(variant.root) {
            return FaberStageTokens.embeddedPreviewMinWidth
        }
        return nil
    }

    public static func effectivePreviewWidth(for variant: StageVariant, availableWidth: CGFloat) -> CGFloat {
        guard let minimum = minimumPreviewWidth(for: variant) else {
            return max(availableWidth, FaberStageTokens.zero)
        }
        return max(availableWidth, minimum)
    }

    private static func containsNavigationSplit(_ node: StageNode) -> Bool {
        if node.kind == .navigationSplit {
            return true
        }
        return (node.children ?? []).contains(where: containsNavigationSplit)
    }

    private static func containsFloatingInspector(_ node: StageNode) -> Bool {
        if node.kind == .card && node.spacing == "glass" {
            return true
        }
        return (node.children ?? []).contains(where: containsFloatingInspector)
    }
}

private struct StageStudioStageView: View {
    @Bindable var viewModel: StageStudioViewModel

    var body: some View {
        if viewModel.showExportPreview {
            let exported = viewModel.exportPreview
            ZStack(alignment: .topLeading) {
                Color(nsColor: .textBackgroundColor)
                ScrollView([.vertical, .horizontal]) {
                    Text(exported.ok ? exported.source : (exported.error ?? "Export blocked."))
                        .font(.system(size: FaberStageTokens.fontSubheadline, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(FaberStageTokens.spaceXL)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        } else if let variant = viewModel.activeVariant {
            GeometryReader { proxy in
                let width = StageStudioLayout.effectivePreviewWidth(for: variant, availableWidth: proxy.size.width)
                // Keep a single structural branch so resizing across the minimum-width breakpoint
                // never recreates FaberStageSwiftUIRenderer or resets its @State toggle/picker selections.
                ScrollView(.horizontal, showsIndicators: width > proxy.size.width) {
                    FaberStageSwiftUIRenderer(
                        document: viewModel.document,
                        variant: variant,
                        theme: viewModel.activeTheme,
                        locale: viewModel.activeLocale,
                        liveControls: true,
                        embeddedInSplitView: true
                    )
                    .id(viewModel.document.id)
                    .frame(width: width, height: max(proxy.size.height, FaberStageTokens.zero))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ContentUnavailableView(
                "No Stage Variants",
                systemImage: "wand.and.stars",
                description: Text("This stage.mock.v1 document has no variants to render.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct StageStudioInspectorView: View {
    @Bindable var viewModel: StageStudioViewModel

    var body: some View {
        let report = viewModel.validationReport
        let exported = viewModel.exportPreview
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: FaberStageTokens.spaceLG) {
                Label("Stage Inspector", systemImage: "sidebar.trailing")
                    .font(.system(size: FaberStageTokens.fontCardTitle, weight: .semibold))
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(height: FaberStageTokens.hairlineWidth)
                VStack(alignment: .leading, spacing: FaberStageTokens.spaceSM) {
                    inspectorRow(label: "Schema", value: viewModel.document.schema)
                    inspectorRow(label: "Kernel Gate", value: report.ok ? "Accepted (0)" : "Code \(report.schemaCode)")
                    inspectorRow(label: "Active Variant", value: viewModel.activeVariant?.id ?? "None")
                    inspectorRow(label: "Export Guard", value: exported.ok ? "Pure SwiftUI (0)" : "Code \(exported.purityCode)")
                    inspectorRow(label: "Status", value: viewModel.statusNote)
                }
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(height: FaberStageTokens.hairlineWidth)
                Toggle("SwiftUI Code Preview", isOn: $viewModel.showExportPreview)
                    .toggleStyle(.switch)
                Text("Compatible with blade.v1 stdio-jsonrpc verifier (conformance/blades/stage_mock).")
                    .font(.system(size: FaberStageTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }
            .padding(FaberStageTokens.spaceLG)
        }
    }

    private func inspectorRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: FaberStageTokens.spaceSM) {
            Text(label)
                .font(.system(size: FaberStageTokens.fontCaption, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: FaberStageTokens.spaceXXS)
            Text(value)
                .font(.system(size: FaberStageTokens.fontCaption, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }
}
