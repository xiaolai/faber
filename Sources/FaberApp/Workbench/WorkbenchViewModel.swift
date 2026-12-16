import FaberConformance
#if !FABER_APP_STORE
import FaberRuntime
#endif
import FaberSpecRegistry
import FaberTokens
import FaberUICompiler
import Foundation
import Observation
import SwiftUI

// MARK: - Top-Level Workbench Mode & Distribution Split

/// Top-level studio mode switcher for Faber Studio.
/// Under `-DFABER_APP_STORE`, only `.iconStudio` is available (sandboxed Mac App Store distribution).
enum WorkbenchMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case iconStudio
    case tokenSmith
    case shellSmith
    case auditMatrix
    case liveWall

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .iconStudio: "Icon Studio"
        case .tokenSmith: "Token Smith"
        case .shellSmith: "Shell Smith"
        case .auditMatrix: "Audit Matrix"
        case .liveWall: "Live"
        }
    }

    var symbolName: String {
        switch self {
        case .iconStudio: "app.dashed"
        case .tokenSmith: "paintpalette"
        case .shellSmith: "macwindow"
        case .auditMatrix: "checkmark.shield"
        case .liveWall: "play.rectangle.on.rectangle"
        }
    }

    var shortcutKey: KeyEquivalent {
        switch self {
        case .iconStudio: "1"
        case .tokenSmith: "2"
        case .shellSmith: "3"
        case .auditMatrix: "4"
        case .liveWall: "5"
        }
    }

    /// True when compiled with `-DFABER_APP_STORE` (sandboxed Mac App Store distribution).
    static var isAppStoreBuild: Bool {
        #if FABER_APP_STORE
        true
        #else
        false
        #endif
    }

    /// Modes exposed in the current build distribution.
    static var availableModes: [WorkbenchMode] {
        #if FABER_APP_STORE
        [.iconStudio]
        #else
        WorkbenchMode.allCases
        #endif
    }

    /// Human-readable application title for the active distribution.
    static var applicationDisplayTitle: String {
        #if FABER_APP_STORE
        "Faber - an icon smith"
        #else
        "Faber Studio"
        #endif
    }
}

// MARK: - Scar-Rule Receipt Models (Audit Matrix)

enum ScarRuleStatus: String, Hashable, Sendable {
    case pass = "PASS"
    case fail = "FAIL"
    case skipped = "SKIPPED"
}

struct ScarRuleDefinition: Identifiable, Hashable, Sendable {
    let id: String
    let category: String
    let tier: String
    let title: String
    let summary: String
}

struct ScarRuleReceiptItem: Identifiable, Hashable, Sendable {
    let rule: ScarRuleDefinition
    let status: ScarRuleStatus
    let findingMessage: String?
    let filePath: String?
    let line: Int

    var id: String { rule.id }
}

/// Canonical empirical scar-rule catalog aligned with `conformance/rules.py`.
enum ScarRuleCatalog {
    static let allRules: [ScarRuleDefinition] = [
        // SDK (4)
        ScarRuleDefinition(id: "SDK-001", category: "SDK", tier: "tier1", title: "Zero Hand-Rolled Window Chrome", summary: "Forbids NSWindow, NSHostingView, NSApplicationDelegate, and fake traffic lights."),
        ScarRuleDefinition(id: "SDK-002", category: "SDK", tier: "tier2", title: "Native Titlebar & Traffic-Light Alignment", summary: "Traffic lights align within 1pt of toolbar row center with zero overflow."),
        ScarRuleDefinition(id: "SDK-003", category: "SDK", tier: "tier1", title: "No iOS Grouped Chrome on macOS", summary: "Preserves native macOS Liquid Glass without iOS grouped styles."),
        ScarRuleDefinition(id: "SDK-004", category: "SDK", tier: "tier1", title: "Pure Native Desktop Stack Guard", summary: "Rejects Tauri and Electron manifests in native desktop spikes."),
        // Tokens (4)
        ScarRuleDefinition(id: "TOK-001", category: "Tokens", tier: "tier1", title: "Zero Magic Numbers in UI Layout", summary: "Forbids raw numeric literals and metric laundering in layout modifiers."),
        ScarRuleDefinition(id: "TOK-002", category: "Tokens", tier: "tier1", title: "Zero Raw Hex / Hardcoded Focus Rings", summary: "All colors and focus accents resolve through generated DS tokens."),
        ScarRuleDefinition(id: "TOK-003", category: "Tokens", tier: "tier1", title: "Ban Stray Hairline Dividers", summary: "Forbids stray Divider() / <hr> / 1px hairline chrome lines."),
        ScarRuleDefinition(id: "TOK-004", category: "Tokens", tier: "tier1", title: "Icon-Button Consistency & Accessibility", summary: "Icon-only buttons carry explicit accessibility labels and uniform sizing."),
        // Geometry (3)
        ScarRuleDefinition(id: "GEO-001", category: "Geometry", tier: "tier2", title: "Runtime Alignment & Clipping Audit", summary: "Horizontal bar siblings share midY within 1pt with zero clipping."),
        ScarRuleDefinition(id: "GEO-002", category: "Geometry", tier: "tier2", title: "Window Relaunch & Resize Invariant", summary: "Relaunch frame matches saved frame within 1pt across displays."),
        ScarRuleDefinition(id: "GEO-003", category: "Geometry", tier: "tier2", title: "Aspect-Ratio Optical Square Check", summary: "Square media surfaces preserve 1:1 ratio within 3% tolerance."),
        // Optical (3)
        ScarRuleDefinition(id: "OPT-001", category: "Optical", tier: "tier2", title: "Icon Ink-Area & Keyline Analyzer", summary: "AppIcon full-bleed plate with 62%–76% foreground subject keyline."),
        ScarRuleDefinition(id: "OPT-002", category: "Optical", tier: "tier1", title: "Sibling Icon Weight & Size Parity", summary: "Sibling toolbar icons share identical weight and optical size."),
        ScarRuleDefinition(id: "OPT-003", category: "Optical", tier: "tier1", title: "Zero Placeholder Identity Strings", summary: "Forbids Placeholder, Lorem ipsum, Unassigned, and broken assets."),
        // State (5)
        ScarRuleDefinition(id: "STA-001", category: "State", tier: "tier1", title: "CJK IME Composition Guard", summary: "Composer handlers guard isComposing / hasMarkedText()."),
        ScarRuleDefinition(id: "STA-002", category: "State", tier: "tier1", title: "Hysteresis & Static Tray Rule", summary: "Menu-bar icons never bind directly to high-frequency progress ticks."),
        ScarRuleDefinition(id: "STA-003", category: "State", tier: "tier2", title: "Full-Area Composer Hit-Test", summary: "Clicking anywhere inside an empty composer focuses text entry."),
        ScarRuleDefinition(id: "STA-004", category: "State", tier: "tier2", title: "Toggle Persistence Stability", summary: "Mode and preference toggles persist without snapping back."),
        ScarRuleDefinition(id: "STA-005", category: "State", tier: "tier2", title: "Cursor-Hit & Menu-Bar Cmd+Q Contract", summary: "Menu-bar utilities hide on Cmd+Q; non-text canvas preserves arrow cursor."),
        // Cross-Platform (3)
        ScarRuleDefinition(id: "XPL-001", category: "Cross-Platform", tier: "tier2", title: "Shared Adaptive Layout Fixture Matrix", summary: "Covers Cover, Phone, Duo, Unfolded, Tabletop, and Desktop postures."),
        ScarRuleDefinition(id: "XPL-002", category: "Cross-Platform", tier: "tier1", title: "Safe-Area & Inset Enforcement", summary: "Root docks and IMEs honor safeAreaInset / imePadding."),
        ScarRuleDefinition(id: "XPL-003", category: "Cross-Platform", tier: "tier2", title: "Bidirectional Feature Parity Ledger", summary: "Multi-platform updates keep feature-parity-ledger.json synchronized."),
        // Visual (3)
        ScarRuleDefinition(id: "VIS-001", category: "Visual", tier: "tier2", title: "Mandatory Real-App State-Matrix Receipt", summary: "SHA-bound screenshots covering populated, active, and Light/Dark states."),
        ScarRuleDefinition(id: "VIS-002", category: "Visual", tier: "tier2", title: "Automated Contrast & Blank-Frame Pre-Screen", summary: "Verifies WCAG 2.2 AA contrast and non-blank rendered entropy."),
        ScarRuleDefinition(id: "VIS-003", category: "Visual", tier: "tier2", title: "Zero Gallery-Only Sign-Off", summary: "Rejects preview-only receipts without a real app bundle identifier."),
    ]
}

// MARK: - Immutable Audit Run Record

struct AuditRunRecord: Identifiable, Hashable, Sendable {
    let id: String
    let timestampLabel: String
    let targetPlatform: PlatformID
    let targetPath: String
    let provenanceSHA: String
    let filesScanned: Int
    let verdictLabel: String
    let passed: Bool
    let tierSummary: [String: String]
    let gateReceipt: GateReceipt?
    let auditReceipt: AuditReceipt?
    let capturedArtifacts: [String: String]
    let scarRuleReceipts: [ScarRuleReceiptItem]

    init(
        id: String,
        timestampLabel: String,
        targetPlatform: PlatformID,
        targetPath: String,
        provenanceSHA: String,
        filesScanned: Int,
        verdictLabel: String,
        passed: Bool,
        tierSummary: [String: String],
        gateReceipt: GateReceipt? = nil,
        auditReceipt: AuditReceipt? = nil,
        capturedArtifacts: [String: String] = [:],
        scarRuleReceipts: [ScarRuleReceiptItem]
    ) {
        self.id = id
        self.timestampLabel = timestampLabel
        self.targetPlatform = targetPlatform
        self.targetPath = targetPath
        self.provenanceSHA = provenanceSHA
        self.filesScanned = filesScanned
        self.verdictLabel = verdictLabel
        self.passed = passed
        self.tierSummary = tierSummary
        self.gateReceipt = gateReceipt
        self.auditReceipt = auditReceipt
        self.capturedArtifacts = capturedArtifacts
        self.scarRuleReceipts = scarRuleReceipts
    }
}

// MARK: - Token Group Model

struct TokenGroupSection: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let tokens: [ResolvedToken]
}

// MARK: - Unified Faber Studio Workbench ViewModel

@Observable
@MainActor
final class WorkbenchViewModel {
    // MARK: - Mode Switching

    var activeMode: WorkbenchMode = .iconStudio

    func selectMode(_ mode: WorkbenchMode) {
        guard WorkbenchMode.availableModes.contains(mode) else { return }
        activeMode = mode
    }

    // MARK: - Token Smith State

    var tokensJSON: String
    var resolvedTokenSet: ResolvedTokenSet
    var selectedTokenPath: String?
    var selectedEcosystem: TokenEcosystem = .swift
    var contrastReport: ContrastAuditReport
    var typographyReport: CraftValidationReport
    var emittedDSArtifact: EmittedTokenArtifact
    var tokenParseError: String?
    var lastTokenExportMessage: String?

    // MARK: - Shell Smith State

    var selectedArchetype: UIArchetype = .studioThreePane
    var appName: String = "Atelier"
    var bundleId: String = "com.faber.spike.atelier"
    var selectedTargets: Set<PlatformID> = [.macos, .web]
    var activeTargetPlatform: PlatformID = .macos
    var selectedFixtureID: String = "cell-01-light-resting"
    var showMacOSPreview: Bool = false
    var coverPosture: FoldablePaneStrategy = .singlePane
    var unfoldedPosture: FoldablePaneStrategy = .listDetailSplit
    var tabletopPosture: FoldablePaneStrategy = .tabletopControlsBottom
    var dualScreenPosture: FoldablePaneStrategy = .hingeAvoidanceSplit
    var uiDocument: FaberUIDocument
    var compiledResult: SpikeCompilationResult?
    var selectedCompiledFilePath: String?
    var shellError: String?
    var lastSpikeExportMessage: String?

    // MARK: - Audit Matrix State

    typealias GateExecutor = @Sendable (URL, GateOptions) throws -> GateReceipt
    typealias VisualAuditExecutor = @Sendable (URL, AuditOptions) throws -> AuditReceipt

    var runHistory: [AuditRunRecord] = []
    var selectedRunID: String?
    var selectedAuditTarget: PlatformID = .macos
    var selectedCellID: String = "cell-01-light-resting"
    var isRunningGate: Bool = false
    var gateError: String?
    var isRunningVisualAudit: Bool = false
    var visualAuditError: String?
    var auditRemoteHost: String = ""
    var auditBrowser: String = "chromium"
    var latestAuditReceipt: AuditReceipt?
    var capturedAuditArtifacts: [String: String] = [:]

    private let gateExecutor: GateExecutor
    private let auditExecutor: VisualAuditExecutor

    // MARK: - Initialization

    init(
        gateExecutor: @escaping GateExecutor = { targetURL, options in
            try GateBridge().run(targetURL: targetURL, options: options)
        },
        auditExecutor: @escaping VisualAuditExecutor = { spikeDirectory, options in
            try AuditRunnerBridge().run(spikeDirectory: spikeDirectory, options: options)
        }
    ) {
        self.gateExecutor = gateExecutor
        self.auditExecutor = auditExecutor

        let starterJSON = FaberStarterTokens.defaultJSON
        self.tokensJSON = starterJSON

        let resolved: ResolvedTokenSet
        if let parsed = try? DTCGDocument(jsonString: starterJSON).resolve() {
            resolved = parsed
        } else {
            resolved = ResolvedTokenSet(tokens: [])
        }
        self.resolvedTokenSet = resolved
        self.selectedTokenPath = resolved.tokens.first?.path
        self.contrastReport = Self.evaluateContrast(for: resolved)
        self.typographyReport = Self.evaluateTypography(for: resolved)
        self.emittedDSArtifact = TokenEmitter().emit(tokens: resolved, ecosystem: .swift)

        let starterDoc: FaberUIDocument
        if let doc = try? FaberUIDocument.starter(
            archetype: .studioThreePane,
            targets: [.macos, .web],
            appName: "Atelier",
            bundleId: "com.faber.spike.atelier"
        ) {
            starterDoc = doc
        } else {
            // Unreachable with valid starter constants, kept non-fatal for UI safety.
            starterDoc = try! FaberUIDocument.starter(archetype: .studioThreePane)
        }
        self.uiDocument = starterDoc
        self.selectedFixtureID = starterDoc.fixtures.first?.id ?? "cell-01-light-resting"
        self.selectedCellID = starterDoc.fixtures.first?.id ?? "cell-01-light-resting"

        compileCurrentSpike()

        if let launchMode = ProcessInfo.processInfo.environment["FABER_LAUNCH_MODE"]?.lowercased() {
            switch launchMode {
            case "live", "livewall": selectMode(.liveWall)
            case "tokens", "tokensmith": selectMode(.tokenSmith)
            case "shell", "shellsmith": selectMode(.shellSmith)
            case "audit", "auditmatrix": selectMode(.auditMatrix)
            case "icon", "iconstudio": selectMode(.iconStudio)
            default: break
            }
        }
    }

    // MARK: - Token Smith Computed Helpers

    var tokenGroups: [TokenGroupSection] {
        let grouped = Dictionary(grouping: resolvedTokenSet.tokens) { token -> String in
            token.path.split(separator: ".").first.map(String.init) ?? "other"
        }
        return grouped.keys.sorted().map { key in
            TokenGroupSection(
                id: key,
                title: Self.humanizeGroupKey(key),
                tokens: grouped[key] ?? []
            )
        }
    }

    var selectedToken: ResolvedToken? {
        guard let path = selectedTokenPath else { return resolvedTokenSet.tokens.first }
        return resolvedTokenSet.token(at: path) ?? resolvedTokenSet.tokens.first
    }

    var provenanceSHA: String {
        emittedDSArtifact.sourceTokensSHA256
    }

    var contrastPassingCount: Int {
        contrastReport.findings.filter(\.passed).count
    }

    var contrastTotalCount: Int {
        contrastReport.findings.count
    }

    var typographyViolationCount: Int {
        typographyReport.violations.count
    }

    func reloadTokens(from jsonString: String) {
        tokensJSON = jsonString
        do {
            let doc = try DTCGDocument(jsonString: jsonString)
            let resolved = try doc.resolve()
            resolvedTokenSet = resolved
            if selectedTokenPath == nil || resolved.token(at: selectedTokenPath ?? "") == nil {
                selectedTokenPath = resolved.tokens.first?.path
            }
            contrastReport = Self.evaluateContrast(for: resolved)
            typographyReport = Self.evaluateTypography(for: resolved)
            emittedDSArtifact = TokenEmitter().emit(tokens: resolved, ecosystem: selectedEcosystem)
            tokenParseError = nil
            compileCurrentSpike()
        } catch {
            tokenParseError = error.localizedDescription
        }
    }

    func selectEcosystem(_ ecosystem: TokenEcosystem) {
        selectedEcosystem = ecosystem
        emittedDSArtifact = TokenEmitter().emit(tokens: resolvedTokenSet, ecosystem: ecosystem)
    }

    func exportDesignSystem(to directory: URL) {
        do {
            let fm = FileManager.default
            let generatedDir = directory.appendingPathComponent("Generated", isDirectory: true)
            try fm.createDirectory(at: generatedDir, withIntermediateDirectories: true)

            let tokensDest = directory.appendingPathComponent("tokens.json")
            try Data(tokensJSON.utf8).write(to: tokensDest, options: .atomic)

            let artifacts = TokenEmitter().emitAll(tokens: resolvedTokenSet)
            for ecosystem in TokenEcosystem.allCases {
                if let artifact = artifacts[ecosystem] {
                    let fileDest = generatedDir.appendingPathComponent(artifact.fileName)
                    try Data(artifact.content.utf8).write(to: fileDest, options: .atomic)
                }
            }
            lastTokenExportMessage = "Exported 6 DS artifacts to \(directory.lastPathComponent)"
        } catch {
            lastTokenExportMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Shell Smith Actions

    func selectArchetype(_ archetype: UIArchetype) {
        selectedArchetype = archetype
        if archetype == .utilityMenuBar {
            selectedTargets = [.macos]
            activeTargetPlatform = .macos
        } else if selectedTargets.isEmpty {
            selectedTargets = [.macos, .web]
        }
        rebuildUIDocumentAndCompile()
    }

    func toggleTarget(_ platform: PlatformID) {
        if selectedTargets.contains(platform) {
            if selectedTargets.count > 1 {
                selectedTargets.remove(platform)
            }
        } else {
            selectedTargets.insert(platform)
        }
        rebuildUIDocumentAndCompile()
    }

    func selectActiveTarget(_ platform: PlatformID) {
        activeTargetPlatform = platform
        if platform != .macos {
            showMacOSPreview = false
        }
        compileCurrentSpike()
    }

    func updateAppMetadata(name: String? = nil, bundleId: String? = nil) {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.appName = name
        }
        if let bundleId, !bundleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.bundleId = bundleId
        }
        rebuildUIDocumentAndCompile()
    }

    func updateFoldablePolicy(
        cover: FoldablePaneStrategy? = nil,
        unfolded: FoldablePaneStrategy? = nil,
        tabletop: FoldablePaneStrategy? = nil,
        dualScreen: FoldablePaneStrategy? = nil
    ) {
        if let cover { coverPosture = cover }
        if let unfolded { unfoldedPosture = unfolded }
        if let tabletop { tabletopPosture = tabletop }
        if let dualScreen { dualScreenPosture = dualScreen }
        rebuildUIDocumentAndCompile()
    }

    func rebuildUIDocumentAndCompile() {
        let orderedTargets = PlatformID.allCases.filter { selectedTargets.contains($0) }
        let safeTargets = orderedTargets.isEmpty ? [.macos] : orderedTargets

        do {
            let base = try FaberUIDocument.starter(
                archetype: selectedArchetype,
                targets: safeTargets,
                appName: appName.isEmpty ? "Atelier" : appName,
                bundleId: bundleId.isEmpty ? "com.faber.spike.atelier" : bundleId
            )
            let updated = try FaberUIDocument(
                schemaVersion: base.schemaVersion,
                app: base.app,
                archetype: base.archetype,
                targets: base.targets,
                symbols: base.symbols,
                regions: base.regions,
                panes: base.panes,
                sections: base.sections,
                actions: base.actions,
                states: base.states,
                fixtures: base.fixtures,
                foldablePolicy: FoldablePosturePolicy(
                    coverScreen: coverPosture,
                    unfolded: unfoldedPosture,
                    tabletop: tabletopPosture,
                    dualScreen: dualScreenPosture
                ),
                tokensRef: base.tokensRef
            )
            uiDocument = updated
            if !updated.fixtures.contains(where: { $0.id == selectedFixtureID }) {
                selectedFixtureID = updated.fixtures.first?.id ?? "cell-01-light-resting"
            }
            shellError = nil
            compileCurrentSpike()
        } catch {
            shellError = error.localizedDescription
        }
    }

    func compileCurrentSpike() {
        do {
            let result = try SpikeCompilerRegistry.default.compile(
                document: uiDocument,
                tokens: resolvedTokenSet,
                rawTokensJSON: tokensJSON,
                target: activeTargetPlatform
            )
            compiledResult = result
            if let spike = result.emittedSpike {
                if selectedCompiledFilePath == nil || spike.file(at: selectedCompiledFilePath ?? "") == nil {
                    selectedCompiledFilePath = spike.files.first(where: { $0.relativePath.hasPrefix("App/") })?.relativePath
                        ?? spike.files.first?.relativePath
                }
            } else {
                selectedCompiledFilePath = nil
            }
            shellError = nil
        } catch {
            compiledResult = nil
            shellError = error.localizedDescription
        }
    }

    var selectedCompiledFile: SpikeFile? {
        guard let spike = compiledResult?.emittedSpike else { return nil }
        if let path = selectedCompiledFilePath, let file = spike.file(at: path) {
            return file
        }
        return spike.files.first
    }

    var selectedFixtureCell: SparseFixtureCell? {
        uiDocument.fixtures.first(where: { $0.id == selectedFixtureID }) ?? uiDocument.fixtures.first
    }

    func exportCurrentSpike(to directory: URL) {
        guard let spike = compiledResult?.emittedSpike else {
            lastSpikeExportMessage = "No compiled spike available for \(activeTargetPlatform.displayName)."
            return
        }
        do {
            let targetDir = directory.appendingPathComponent(activeTargetPlatform.rawValue, isDirectory: true)
            try spike.write(to: targetDir)
            lastSpikeExportMessage = "Exported \(spike.files.count) files to \(targetDir.lastPathComponent)/"
        } catch {
            lastSpikeExportMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Audit Matrix Actions

    var selectedRun: AuditRunRecord? {
        if let id = selectedRunID, let found = runHistory.first(where: { $0.id == id }) {
            return found
        }
        return runHistory.first
    }

    var selectedAuditCell: SparseFixtureCell? {
        uiDocument.fixtures.first(where: { $0.id == selectedCellID }) ?? uiDocument.fixtures.first
    }

    /// Decodes a JSON receipt emitted by `conformance/gate.py --json` and appends an immutable `AuditRunRecord`.
    @discardableResult
    func decodeGateReceipt(
        from jsonData: Data,
        provenanceSHA: String? = nil,
        target: PlatformID = .macos
    ) throws -> AuditRunRecord {
        let receipt = try JSONDecoder().decode(GateReceipt.self, from: jsonData)
        let sha = provenanceSHA
            ?? receipt.provenance.verifiedFiles.values.first?.actual
            ?? self.provenanceSHA
        return recordGateReceipt(receipt, provenanceSHA: sha, target: target)
    }

    @discardableResult
    func recordGateReceipt(
        _ receipt: GateReceipt,
        provenanceSHA: String,
        target: PlatformID
    ) -> AuditRunRecord {
        let items = Self.buildScarRuleReceipts(from: receipt)
        let runID = "run-\(runHistory.count + 1)"
        let formatter = ISO8601DateFormatter()
        let record = AuditRunRecord(
            id: runID,
            timestampLabel: formatter.string(from: Date()),
            targetPlatform: target,
            targetPath: receipt.target,
            provenanceSHA: provenanceSHA,
            filesScanned: receipt.filesScanned,
            verdictLabel: receipt.verdict.rawValue,
            passed: receipt.passed,
            tierSummary: receipt.tiers,
            gateReceipt: receipt,
            scarRuleReceipts: items
        )
        runHistory.insert(record, at: 0)
        selectedRunID = record.id
        gateError = nil
        return record
    }

    /// Resolves a captured PNG artifact path for `cellID` from the currently selected audit run.
    func artifactPath(forCellID cellID: String) -> String? {
        let artifacts = selectedRun?.capturedArtifacts ?? capturedAuditArtifacts
        if let direct = artifacts[cellID], !direct.isEmpty {
            return direct
        }
        let lowerCell = cellID.lowercased()
        for (key, value) in artifacts where !value.isEmpty {
            if key.lowercased().contains(lowerCell) || value.lowercased().contains(lowerCell) {
                return value
            }
        }
        return nil
    }

    @discardableResult
    func recordAuditReceipt(
        _ receipt: AuditReceipt,
        provenanceSHA: String,
        target: PlatformID
    ) -> AuditRunRecord {
        let items = Self.buildScarRuleReceipts(from: receipt)
        let runID = "audit-\(runHistory.count + 1)"
        let formatter = ISO8601DateFormatter()
        let record = AuditRunRecord(
            id: runID,
            timestampLabel: receipt.timestamp.isEmpty ? formatter.string(from: Date()) : receipt.timestamp,
            targetPlatform: target,
            targetPath: receipt.bundleDir.isEmpty ? receipt.spikeDir : receipt.bundleDir,
            provenanceSHA: provenanceSHA,
            filesScanned: receipt.artifacts.count,
            verdictLabel: receipt.verdict.rawValue,
            passed: receipt.verdict == .pass,
            tierSummary: [
                "tier0": "SKIPPED",
                "tier1": "SKIPPED",
                "tier2": receipt.verdict.rawValue,
            ],
            gateReceipt: nil,
            auditReceipt: receipt,
            capturedArtifacts: receipt.artifacts,
            scarRuleReceipts: items
        )
        runHistory.insert(record, at: 0)
        selectedRunID = record.id
        latestAuditReceipt = receipt
        capturedAuditArtifacts = receipt.artifacts
        visualAuditError = nil
        return record
    }

    /// Triggers `conformance/gate.py --strict --json` off `@MainActor` so the UI never freezes.
    func runGateOnCurrentSpike() {
        Task {
            await runGateOnCurrentSpikeAsync()
        }
    }

    /// Compiles the active spike into a temporary directory and runs `GateBridge` off `@MainActor`.
    @discardableResult
    func runGateOnCurrentSpikeAsync() async -> AuditRunRecord? {
        #if FABER_APP_STORE
        gateError = "Conformance subprocess execution is unavailable in the Mac App Store distribution."
        return nil
        #else
        guard let spike = compiledResult?.emittedSpike else {
            gateError = "Compile a supported platform spike before running the conformance gate."
            return nil
        }
        isRunningGate = true
        gateError = nil
        defer { isRunningGate = false }

        let executor = self.gateExecutor
        let result: Result<GateReceipt, Error> = await Task.detached(priority: .userInitiated) {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("faber-workbench-gate-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }
            return Result {
                try spike.write(to: tempDir)
                return try executor(tempDir, GateOptions(strict: true))
            }
        }.value

        switch result {
        case .success(let receipt):
            return recordGateReceipt(
                receipt,
                provenanceSHA: spike.lockfile.tokensSHA256,
                target: spike.platform
            )
        case .failure(let error):
            gateError = error.localizedDescription
            return nil
        }
        #endif
    }

    /// Triggers Tier 2 visual audit via `AuditRunnerBridge` (`conformance/runner.py`) off `@MainActor`.
    func runVisualAuditOnCurrentSpike() {
        Task {
            await runVisualAuditOnCurrentSpikeAsync()
        }
    }

    /// Compiles the active spike and runs `AuditRunnerBridge` (`conformance/runner.py`) off `@MainActor`.
    @discardableResult
    func runVisualAuditOnCurrentSpikeAsync(outputDirectory: URL? = nil) async -> AuditRunRecord? {
        #if FABER_APP_STORE
        visualAuditError = "Tier 2 visual audit subprocess execution is unavailable in the Mac App Store distribution."
        return nil
        #else
        let target = self.selectedAuditTarget
        let targetSpike: EmittedSpike
        if let existing = compiledResult?.emittedSpike, existing.platform == target {
            targetSpike = existing
        } else {
            do {
                let compiled = try SpikeCompilerRegistry.default.compile(
                    document: uiDocument,
                    tokens: resolvedTokenSet,
                    rawTokensJSON: tokensJSON,
                    target: target
                )
                guard let emitted = compiled.emittedSpike else {
                    visualAuditError = "Target '\(target.displayName)' is unsupported for the current UI archetype."
                    return nil
                }
                targetSpike = emitted
            } catch {
                visualAuditError = "Unable to compile '\(target.displayName)' spike for Tier 2 audit: \(error.localizedDescription)"
                return nil
            }
        }
        isRunningVisualAudit = true
        visualAuditError = nil
        defer { isRunningVisualAudit = false }

        let executor = self.auditExecutor
        let trimmedHost = self.auditRemoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteHost: String?
        if !trimmedHost.isEmpty {
            remoteHost = trimmedHost
        } else if let livePlatform = LivePlatform.parse(target.rawValue) {
            remoteHost = try? RunnerProfileRegistry.loadOrDefault().resolvedHost(for: livePlatform, explicitHost: nil)
        } else {
            remoteHost = nil
        }
        let browser = self.auditBrowser
        let outDir = outputDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-visual-audit-\(UUID().uuidString)", isDirectory: true)

        let result: Result<AuditReceipt, Error> = await Task.detached(priority: .userInitiated) {
            let spikeDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("faber-visual-spike-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: spikeDir) }
            return Result {
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                try targetSpike.write(to: spikeDir)
                let options = AuditOptions(
                    target: target,
                    outputDirectory: outDir,
                    remoteHost: remoteHost,
                    baselineDirectory: nil,
                    browser: browser
                )
                return try executor(spikeDir, options)
            }
        }.value

        switch result {
        case .success(let receipt):
            let sha = receipt.bundleDigestSHA256.isEmpty
                ? targetSpike.lockfile.tokensSHA256
                : receipt.bundleDigestSHA256
            return recordAuditReceipt(receipt, provenanceSHA: sha, target: target)
        case .failure(let error):
            visualAuditError = error.localizedDescription
            return nil
        }
        #endif
    }

    // MARK: - Internal Helpers

    private static func buildScarRuleReceipts(from receipt: AuditReceipt) -> [ScarRuleReceiptItem] {
        return ScarRuleCatalog.allRules.map { rule in
            if rule.tier == "tier2" {
                switch receipt.verdict {
                case .pass:
                    return ScarRuleReceiptItem(
                        rule: rule,
                        status: .pass,
                        findingMessage: nil,
                        filePath: receipt.bundleDir.isEmpty ? nil : receipt.bundleDir,
                        line: 0
                    )
                case .fail, .infraError:
                    return ScarRuleReceiptItem(
                        rule: rule,
                        status: .fail,
                        findingMessage: receipt.reason ?? "Tier 2 visual audit returned \(receipt.verdict.rawValue).",
                        filePath: receipt.bundleDir.isEmpty ? nil : receipt.bundleDir,
                        line: 0
                    )
                case .skipped, .reviewRequired:
                    return ScarRuleReceiptItem(
                        rule: rule,
                        status: .skipped,
                        findingMessage: receipt.reason ?? "Tier 2 visual audit verdict: \(receipt.verdict.rawValue).",
                        filePath: receipt.bundleDir.isEmpty ? nil : receipt.bundleDir,
                        line: 0
                    )
                }
            }
            return ScarRuleReceiptItem(
                rule: rule,
                status: .skipped,
                findingMessage: "Tier 1 static AST gate was not attached to this visual audit run.",
                filePath: nil,
                line: 0
            )
        }
    }

    private static func buildScarRuleReceipts(from receipt: GateReceipt) -> [ScarRuleReceiptItem] {
        let findingsByRule = Dictionary(grouping: receipt.findings, by: \.ruleID)
        let tier2Status = receipt.tiers["tier2"]?.uppercased() ?? "SKIPPED"
        let tier2Ran = tier2Status == "PASS" || tier2Status == "FAIL"

        return ScarRuleCatalog.allRules.map { rule in
            if let finding = findingsByRule[rule.id]?.first {
                return ScarRuleReceiptItem(
                    rule: rule,
                    status: .fail,
                    findingMessage: finding.message,
                    filePath: finding.path.isEmpty ? nil : finding.path,
                    line: finding.line
                )
            }
            if rule.tier == "tier2" && !tier2Ran {
                return ScarRuleReceiptItem(
                    rule: rule,
                    status: .skipped,
                    findingMessage: "Tier 2 visual capture not attached to this static gate run.",
                    filePath: nil,
                    line: 0
                )
            }
            return ScarRuleReceiptItem(
                rule: rule,
                status: .pass,
                findingMessage: nil,
                filePath: nil,
                line: 0
            )
        }
    }

    private static func evaluateContrast(for tokens: ResolvedTokenSet) -> ContrastAuditReport {
        let canonicalPairs: [ContrastPairSpec] = [
            ContrastPairSpec(
                name: "Primary Text on Primary Surface",
                foregroundToken: "color.text.primary",
                backgroundToken: "color.surface.primary",
                role: .bodyText
            ),
            ContrastPairSpec(
                name: "Secondary Text on Primary Surface",
                foregroundToken: "color.text.secondary",
                backgroundToken: "color.surface.primary",
                role: .bodyText
            ),
            ContrastPairSpec(
                name: "Primary Text on Sidebar Surface",
                foregroundToken: "color.text.primary",
                backgroundToken: "color.surface.sidebar",
                role: .bodyText
            ),
            ContrastPairSpec(
                name: "Primary Accent on Elevated Surface",
                foregroundToken: "color.accent.primary",
                backgroundToken: "color.surface.elevated",
                role: .uiComponent
            ),
            ContrastPairSpec(
                name: "Ready Status on Elevated Surface",
                foregroundToken: "color.status.ready",
                backgroundToken: "color.surface.elevated",
                role: .uiComponent
            ),
            ContrastPairSpec(
                name: "Error Status on Elevated Surface",
                foregroundToken: "color.status.error",
                backgroundToken: "color.surface.elevated",
                role: .uiComponent
            ),
        ].filter { pair in
            tokens.color(at: pair.foregroundToken) != nil && tokens.color(at: pair.backgroundToken) != nil
        }

        return ContrastAuditor().audit(tokens: tokens, pairs: canonicalPairs)
    }

    private static func evaluateTypography(for tokens: ResolvedTokenSet) -> CraftValidationReport {
        var rules: [ConcentricRadiusRule] = []
        if tokens.dimension(at: "radius.container") != nil,
           tokens.dimension(at: "radius.card") != nil,
           tokens.dimension(at: "space.sm") != nil {
            rules.append(
                ConcentricRadiusRule(
                    outerRadiusToken: "radius.container",
                    innerRadiusToken: "radius.card",
                    insetToken: "space.sm"
                )
            )
        }
        return TypographyCraftValidator().validate(tokens: tokens, concentricRules: rules)
    }

    private static func humanizeGroupKey(_ key: String) -> String {
        switch key.lowercased() {
        case "color": "Colors"
        case "space": "Spacing"
        case "radius": "Corner Radii"
        case "border": "Borders"
        case "layout": "Layout Dimensions"
        case "typography": "Typography"
        default: key.capitalized
        }
    }
}

// MARK: - Test & View Formatting Helpers

extension WorkbenchViewModel {
    /// Human-readable display label for a `FoldablePaneStrategy` (zero raw kebab-case slugs in UI).
    static func displayName(for strategy: FoldablePaneStrategy) -> String {
        switch strategy {
        case .singlePane: "Single Pane"
        case .listDetailSplit: "List-Detail Split"
        case .threePane: "Three-Pane Studio"
        case .hingeAvoidanceSplit: "Hinge-Avoidance Split"
        case .tabletopControlsBottom: "Tabletop Controls Bottom"
        }
    }

    /// Human-readable display label for a `FixtureViewportClass`.
    static func displayName(for viewport: FixtureViewportClass) -> String {
        switch viewport {
        case .desktopDefault: "Desktop Default"
        case .desktopWide: "Desktop Wide"
        case .compact: "Compact"
        case .coverScreen: "Foldable Cover"
        case .unfolded: "Foldable Unfolded"
        case .tabletop: "Foldable Tabletop"
        }
    }

    /// Human-readable display label for a `UIRegionRole`.
    static func displayName(for role: UIRegionRole) -> String {
        switch role {
        case .sidebar: "Sidebar"
        case .content: "Content"
        case .inspector: "Inspector"
        case .toolbar: "Toolbar"
        case .detail: "Detail"
        case .settingsGroup: "Settings Group"
        case .menuPopover: "Menu Popover"
        }
    }

    /// Converts an `SRGBColor` into a SwiftUI `Color` for live specimen rendering.
    static func swiftUIColor(from color: SRGBColor) -> Color {
        Color(.sRGB, red: color.r, green: color.g, blue: color.b, opacity: color.a)
    }
}
