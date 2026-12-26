import FaberPluginHostUI
import FaberConformance
import FaberProtocol
import FaberRust
import Foundation
import SwiftUI

// MARK: - Top-Level Application Distribution Mode

/// Top-level application workspaces for the single-window Faber shell
/// (Workbench + Icon Studio + Design Atlas).
enum WorkbenchMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case workbench
    case iconStudio
    case designAtlas

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .workbench: "Workbench"
        case .iconStudio: "Icon Studio"
        case .designAtlas: "Design Atlas"
        }
    }

    var symbolName: String {
        switch self {
        case .workbench: "macwindow.on.rectangle"
        case .iconStudio: "app.dashed"
        case .designAtlas: "book.closed"
        }
    }

    static var availableModes: [WorkbenchMode] {
        [.workbench, .designAtlas]
    }

    /// Migrates persisted `@AppStorage("faber.ui.activeWorkspace")` values into the 2-mode shell:
    /// legacy `"iconStudio"` maps to `.workbench` with the `.icon` (`App Icon`) lens active.
    static func resolvePersistedDirectMode(rawValue: String) -> (mode: WorkbenchMode, initialLens: WorkbenchLens?) {
        switch WorkbenchWorkflow.workspace(icon: rawValue == WorkbenchMode.iconStudio.rawValue,
                                           atlas: rawValue == WorkbenchMode.designAtlas.rawValue) {
        case .icon:
            return (.workbench, .icon)
        case .atlas:
            return (.designAtlas, nil)
        default:
            return (.workbench, nil)
        }
    }

    static var applicationDisplayTitle: String {
        FaberRuntimeProfile.current.appName
    }

    static let applicationSubtitle = "A workbench for Producers"
    static let websiteURL = URL(string: "https://faber.review")!
    static let supportURL = URL(string: "https://faber.review/support")!
    static let privacyURL = URL(string: "https://faber.review/privacy")!
}

// MARK: - Operate Workbench Enums & Models

enum WorkbenchCompareKind: String, CaseIterable, Hashable {
    case devices = "Devices"
    case browsers = "Browsers"
}

/// Unified single-row Compare mode picker merging `Desktop | Phone | Browsers`.
enum WorkbenchCompareSegment: String, CaseIterable, Identifiable, Hashable {
    case desktop = "Desktop"
    case phone = "Phone"
    case browsers = "Browsers"

    var id: String { rawValue }
    var displayName: String { rawValue }
}

/// Six Stage Lenses in Faber Workbench (`⌘1`–`⌘6` / `⇧⌘I`).
enum WorkbenchLens: String, CaseIterable, Identifiable, Hashable, Sendable {
    case focus
    case compare
    case review
    case icon
    case artifacts
    case stage

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .focus: "Focus"
        case .compare: "Compare"
        case .review: "Review"
        case .icon: "App Icon"
        case .artifacts: "Artifacts"
        case .stage: "Stage"
        }
    }

    var symbolName: String {
        switch self {
        case .focus: "rectangle.inset.filled"
        case .compare: "rectangle.split.2x1"
        case .review: "square.grid.3x2"
        case .icon: "app.dashed"
        case .artifacts: "doc.viewfinder"
        case .stage: "wand.and.stars"
        }
    }

    var shortcutKey: KeyEquivalent {
        switch self {
        case .focus: "1"
        case .compare: "2"
        case .review: "3"
        case .icon: "4"
        case .artifacts: "5"
        case .stage: "6"
        }
    }
}

/// Device class boundary enforcing same-class comparisons (`Desktop` vs `Phone`).
enum WorkbenchDeviceClass: String, CaseIterable, Identifiable, Hashable, Sendable {
    case desktop
    case phone

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .desktop: "Desktop"
        case .phone: "Phone"
        }
    }

    var pinDeviceClass: PinRecord.DeviceClass {
        switch self {
        case .desktop: .desktop
        case .phone: .phone
        }
    }

    static func classify(platform: FaberPlatform, posture: FaberPosture?) -> WorkbenchDeviceClass {
        ProjectTargetPolicy(platform: platform, posture: posture).isPhone ? .phone : .desktop
    }
}

enum ScenarioAppearance: String, CaseIterable, Identifiable, Hashable, Sendable {
    case light = "Light"
    case dark = "Dark"
    case increaseContrast = "Increase Contrast"

    var id: String { rawValue }
    var displayName: String { rawValue }

    var themeParam: String {
        switch self {
        case .light: "light"
        case .dark: "dark"
        case .increaseContrast: "dark"
        }
    }

    var contrastParam: String {
        switch self {
        case .increaseContrast: "increased"
        case .light, .dark: "normal"
        }
    }
}

enum ScenarioTypeScale: String, CaseIterable, Identifiable, Hashable, Sendable {
    case `default` = "Default"
    case large = "Large"
    case larger = "Larger"

    var id: String { rawValue }
    var displayName: String { rawValue }

    var scaleMultiplier: Double {
        switch self {
        case .default: WorkbenchMetrics.typeScaleDefault
        case .large: WorkbenchMetrics.typeScaleLarge
        case .larger: WorkbenchMetrics.typeScaleLarger
        }
    }
}

enum ApplyScope: String, CaseIterable, Identifiable, Hashable, Sendable {
    case thisPlatform = "This platform"
    case visiblePeers = "Visible peers"
    case allTargets = "All targets"

    var id: String { rawValue }
    var displayName: String { rawValue }
}

enum DiffViewMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case splitWipe = "Split Wipe"
    case onionSkin = "Onion-Skin"

    var id: String { rawValue }
    var displayName: String { rawValue }
}

/// Visible review label for a new finding. Era adoption uses `era-shift` and never the word regression.
enum ReviewFindingTag: String, Hashable, Sendable {
    case none
    case eraShift = "era-shift"
}

enum PinVerifyBadge {
    static func title(_ state: PinRecord.Verification) -> String {
        switch state {
        case .stillFailing: "Still failing"
        case .cleared: "Cleared"
        case .needsALook: "Needs a look"
        }
    }
}

struct WorkbenchLocaleOption: Identifiable, Hashable, Sendable {
    let code: String
    let displayName: String
    let isPinned: Bool

    var id: String { code }

    static let defaultLocales: [WorkbenchLocaleOption] = [
        WorkbenchLocaleOption(code: "en-US", displayName: "English (US)", isPinned: false),
        WorkbenchLocaleOption(code: "zh-Hans", displayName: "中文", isPinned: true),
        WorkbenchLocaleOption(code: "ar", displayName: "العربية", isPinned: true),
        WorkbenchLocaleOption(code: "ja-JP", displayName: "日本語", isPinned: false),
    ]
}

enum TargetLifecycleOperation: String, Equatable, Hashable, Sendable {
    case starting
    case stopping
    case restarting
    case provisioning

    func busyLabel(for title: String) -> String {
        switch self {
        case .starting: "Starting \(title)…"
        case .stopping: "Stopping \(title)…"
        case .restarting: "Restarting \(title)…"
        case .provisioning: "Provisioning \(title)…"
        }
    }
}

struct WorkbenchTargetState: Identifiable, @unchecked Sendable {
    let id: String
    let platform: FaberPlatform
    let deviceClass: WorkbenchDeviceClass
    var posture: FaberPosture?
    var declaredFoldablePostures: [FaberPosture]
    var viewport: [Int]
    var sessionId: String?
    var epoch: UInt64
    var captureKind: CaptureKind
    var statusWord: TargetTileStatusWord
    var isApplying: Bool
    var isAsleep: Bool
    var lastGoodFrame: DecodedMediaFrame?
    var fallbackImagePath: String?
    var frameGeneration: UInt64
    var frameSeq: UInt64
    var latestObservation: InspectObservation?
    var contrastReport: GraderContrastReport?
    var auditReceipt: FaberProtocol.AuditReceipt?
    var unverifiedSettings: [String] = []
    var lastError: String?
    var lifecycleOperation: TargetLifecycleOperation? = nil
    var runtimeStatus: String? = nil
    var runtimeRemediation: String? = nil
    var isRemoteConfigured: Bool = false
    var desktop: LinuxDesktop?
    var appliedRouteID: String?
    var appliedAppearance: String?
    var linuxRefreshError: String?
    var sessionDevice: String?
    var sessionTransport: String? = nil
    var sessionHost: String? = nil
    var autoInspection = true
    var inspectionTicket = UUID()
    var awaitingInputInspection = false
    var mediaTicket: UUID?
    var mediaError: String?
    var appMismatchMessage: String? = nil
    var expectedApp: String? = nil
    var foregroundApp: String? = nil
    var foregroundWindowTitle: String? = nil
    var launchError: String? = nil

    var displayTitle: String {
        if id.hasPrefix("real-machine"), let dev = sessionDevice, !dev.isEmpty {
            return "Real Machine · \(dev)"
        }
        if platform == .web, id != "web" { return "\(platform.displayTitle) · \(id)" }
        return desktop.map { "\($0.title) client" } ?? platform.displayTitle
    }

    mutating func bindSession(_ id: String?) {
        let reset = WorkbenchWorkflow.reset(changed: sessionId != id, media: lastError == mediaError)
        guard !reset.isEmpty else { return }
        sessionId = id
        applyReset(reset)
    }

    mutating func applyReset(_ reset: WorkbenchWorkflow.Reset) {
        let mask = faber_workbench_reset_mask_v1(UInt8(truncatingIfNeeded: reset.rawValue))
        if mask.clear_diagnostic {
            lastError = nil
            appMismatchMessage = nil
            launchError = nil
        }
        if mask.reset_epoch_and_session_meta {
            let priorMismatch = appMismatchMessage
            let priorLaunchError = launchError
            epoch = 0
            sessionDevice = nil
            sessionTransport = nil
            sessionHost = nil
            autoInspection = true
            expectedApp = nil
            foregroundApp = nil
            foregroundWindowTitle = nil
            launchError = nil
            appMismatchMessage = nil
            if (priorMismatch != nil && lastError == priorMismatch)
                || (priorLaunchError != nil && lastError == priorLaunchError) {
                lastError = nil
            }
        }
        if mask.clear_media {
            mediaTicket = nil
            mediaError = nil
            frameGeneration = 0
            frameSeq = 0
            lastGoodFrame = nil
        }
        if mask.clear_observations {
            inspectionTicket = UUID()
            awaitingInputInspection = false
            latestObservation = nil
            contrastReport = nil
            auditReceipt = nil
        }
        if mask.clear_scene {
            appliedRouteID = nil
            appliedAppearance = nil
            linuxRefreshError = nil
        }
        if mask.clear_settings {
            unverifiedSettings = []
            isApplying = false
        }
    }

    var previewState: (missing: Bool, sync: Bool) {
        WorkbenchWorkflow.preview(desktop: desktop != nil, bound: sessionId != nil, applied: appliedRouteID != nil,
            failed: linuxRefreshError != nil, applying: isApplying, frame: frameGeneration, epoch: epoch)
    }

    var needsPreviewScene: Bool { previewState.missing }

    var isRunning: Bool {
        WorkbenchWorkflow.running(bound: sessionId != nil, asleep: isAsleep)
    }

    var isBusy: Bool {
        lifecycleOperation != nil
    }

    var isRemoteTarget: Bool {
        isRemoteConfigured || runtimeStatus == AttestationStatus.verifiedRemote.rawValue
    }

    var needsProvisioning: Bool {
        !isRunning && !isRemoteTarget && WorkbenchWorkflow.provision(runtimeStatus)
    }

    var waitingForFirstFrame: Bool {
        isRunning && lastGoodFrame == nil && lastError == nil && mediaError == nil
    }

    var busyLabel: String? {
        lifecycleOperation?.busyLabel(for: displayTitle) ?? (waitingForFirstFrame ? "Waiting for first frame…" : nil)
    }
}

struct PendingPinDraft: Equatable, Sendable {
    let targetId: String
    let sessionId: String?
    let epoch: UInt64
    let screenID: String
    let scenario: PinRecord.Scenario
    let nx: Double
    let ny: Double
    var snapshot: String? = nil
    let candidateNodes: [InspectNode]
    /// `nil` selects `"Area / Human Taste"` instead of a specific DOM/AX node.
    var selectedNodeIndex: Int?
    var note: String

    var selectedNode: InspectNode? {
        guard let idx = selectedNodeIndex, candidateNodes.indices.contains(idx) else {
            return nil
        }
        return candidateNodes[idx]
    }
}

struct ReviewScenarioCell: Identifiable, Hashable, Sendable {
    let id: String
    let targetId: String
    let platform: FaberPlatform
    let screenId: String
    let screenTitle: String
    let scenarioName: String
    let appearance: ScenarioAppearance
    let beforeImagePath: String?
    let afterImagePath: String?
    let heatmapImagePath: String?
    let passed: Bool
    let ssim: Double?
    let observation: InspectObservation?
    var findingTag: ReviewFindingTag
    let browserProduct: String?
    let browserVersion: String?
    let driverVersion: String?
    let evidenceStatus: String?
    let incomparableReason: String?

    init(
        id: String,
        targetId: String,
        platform: FaberPlatform,
        screenId: String,
        screenTitle: String,
        scenarioName: String,
        appearance: ScenarioAppearance,
        beforeImagePath: String? = nil,
        afterImagePath: String? = nil,
        heatmapImagePath: String? = nil,
        passed: Bool,
        ssim: Double? = nil,
        observation: InspectObservation? = nil,
        findingTag: ReviewFindingTag = .none,
        browserProduct: String? = nil,
        browserVersion: String? = nil,
        driverVersion: String? = nil,
        evidenceStatus: String? = nil,
        incomparableReason: String? = nil
    ) {
        self.id = id
        self.targetId = targetId
        self.platform = platform
        self.screenId = screenId
        self.screenTitle = screenTitle
        self.scenarioName = scenarioName
        self.appearance = appearance
        self.beforeImagePath = beforeImagePath
        self.afterImagePath = afterImagePath
        self.heatmapImagePath = heatmapImagePath
        self.passed = passed
        self.ssim = ssim
        self.observation = observation
        self.findingTag = findingTag
        self.browserProduct = browserProduct
        self.browserVersion = browserVersion
        self.driverVersion = driverVersion
        self.evidenceStatus = evidenceStatus
        self.incomparableReason = incomparableReason
    }
}

struct DiffComparisonState: Equatable, Sendable {
    var cell: ReviewScenarioCell
    var mode: DiffViewMode = .splitWipe
    var splitRatio: Double = WorkbenchMetrics.diffDefaultSplit
    var onionOpacity: Double = WorkbenchMetrics.diffDefaultOnionOpacity
    var showHeatmap: Bool = false
    var showStructuralBounds: Bool = false
}

struct RunLedgerEntry: Identifiable, Hashable, Sendable {
    let id: String
    let timestamp: String
    let kind: String
    let verdict: String
    let detail: String
    var evidenceCells: [ReviewScenarioCell] = []
    var captureOnly = false
    var count: Int = 1

    @MainActor var currentSummary: (verdict: String, detail: String) {
        guard WorkbenchWorkflow.recomputeSummary(evidenceCells.count) else { return (verdict, detail) }
        return WorkbenchViewModel.summarizeMatrixRunVerdict(cells: evidenceCells, captureOnly: captureOnly)
    }
}

