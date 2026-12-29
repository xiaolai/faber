import AppKit
import FaberCore
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Observation

// MARK: - 5-Tab Health & Doctor Navigation

enum HealthDoctorTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case daemon
    case localVMs
    case lanHelpers
    case aiProviders
    case projectErrors

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daemon: "Health & Daemon"
        case .localVMs: "Machines & VMs"
        case .lanHelpers: "LAN & SSH"
        case .aiProviders: "AI Providers"
        case .projectErrors: "Project & Errors"
        }
    }

    var shortTitle: String {
        switch self {
        case .daemon: "Daemon"
        case .localVMs: "Machines"
        case .lanHelpers: "LAN"
        case .aiProviders: "AI"
        case .projectErrors: "Project"
        }
    }

    var symbolName: String {
        switch self {
        case .daemon: "stethoscope"
        case .localVMs: "desktopcomputer"
        case .lanHelpers: "network"
        case .aiProviders: "sparkles"
        case .projectErrors: "doc.text.magnifyingglass"
        }
    }
}

// MARK: - Quick Check & Target Readiness Models

enum QuickCheckTone: String, Equatable, Sendable {
    case ready
    case remote
    case pending
    case warning
    case error
}

struct QuickCheckPillItem: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let detail: String
    let symbolName: String
    let tone: QuickCheckTone
}

/// Pre-click honest readiness state rendered on Workbench target rows and tiles.
enum TargetReadinessKind: String, Equatable, Sendable {
    case live
    case ready
    case remoteReady
    case needsSetup
    case configWarning
    case degraded
    case incompatible
    case offline

    var label: String {
        switch self {
        case .live: "Live"
        case .ready: "Ready"
        case .remoteReady: "Remote Ready"
        case .needsSetup: "Needs Setup"
        case .configWarning: "Config Warning"
        case .degraded: "Degraded"
        case .incompatible: "Incompatible"
        case .offline: "Offline"
        }
    }

    var symbolName: String {
        switch self {
        case .live: "circle.fill"
        case .ready: "checkmark.circle"
        case .remoteReady: "network"
        case .needsSetup: "arrow.down.circle"
        case .configWarning: "exclamationmark.triangle"
        case .degraded: "exclamationmark.circle"
        case .incompatible: "xmark.octagon"
        case .offline: "circle"
        }
    }

    var tone: QuickCheckTone {
        switch self {
        case .live, .ready: .ready
        case .remoteReady: .remote
        case .needsSetup, .offline: .pending
        case .configWarning, .degraded: .warning
        case .incompatible: .error
        }
    }

    var canStartWithoutSetup: Bool {
        self == .live || self == .ready || self == .remoteReady
    }
}

// MARK: - Project & Errors DTOs (Mirrors `faber onboard project --json`)

struct ProjectOnboardFinding: Codable, Equatable, Identifiable, Sendable {
    let code: String
    let severity: String
    let platform: String?
    let targetID: String?
    let message: String
    let suggestedFix: String?
    let autoFixable: Bool

    var id: String { "\(code)-\(platform ?? "all")-\(targetID ?? "root")" }
}

struct ProjectOnboardDiscoveredTarget: Codable, Equatable, Identifiable, Sendable {
    let targetID: String
    let platform: String
    let app: String?
    let detectedPort: Int?
    let staticDir: String?
    let sourcePaths: [String]
    let desktop: String?
    let toolkit: String?
    let evidenceFiles: [String]

    var id: String { targetID }
}

struct ProjectOnboardReport: Codable, Equatable, Sendable {
    let repoPath: String
    let faberYamlPath: String
    let exists: Bool
    let loadStatus: String
    let quarantinedPlatforms: [String]
    let findings: [ProjectOnboardFinding]
    let discoveredTargets: [ProjectOnboardDiscoveredTarget]
    let hasChanges: Bool
    let diffPreview: String
    let proposedYaml: String
    let wroteFile: Bool
    let backupPath: String?
    var currentYaml: String?

    init(
        repoPath: String,
        faberYamlPath: String,
        exists: Bool,
        loadStatus: String,
        quarantinedPlatforms: [String],
        findings: [ProjectOnboardFinding],
        discoveredTargets: [ProjectOnboardDiscoveredTarget],
        hasChanges: Bool,
        diffPreview: String,
        proposedYaml: String,
        wroteFile: Bool,
        backupPath: String?,
        currentYaml: String? = nil
    ) {
        self.repoPath = repoPath
        self.faberYamlPath = faberYamlPath
        self.exists = exists
        self.loadStatus = loadStatus
        self.quarantinedPlatforms = quarantinedPlatforms
        self.findings = findings
        self.discoveredTargets = discoveredTargets
        self.hasChanges = hasChanges
        self.diffPreview = diffPreview
        self.proposedYaml = proposedYaml
        self.wroteFile = wroteFile
        self.backupPath = backupPath
        self.currentYaml = currentYaml
    }
}

struct ProjectOnboardCLIEnvelope: Codable, Sendable {
    let ok: Bool
    let exitCode: Int32
    let summary: String
    let data: ProjectOnboardReport
}

// MARK: - In-Process Project Inspector (Single Source of Truth with `faber onboard project`)

enum FaberProjectCLIClient {
    static func runProject(repoPath: String, repair: Bool, daemonPaths: DaemonPaths = .fromEnvironment()) throws -> ProjectOnboardReport {
        let backupRoot = daemonPaths.rootURL.appendingPathComponent("backups", isDirectory: true)
        let coreReport = try RepoInitAnalyzer.inspectProject(
            directory: repoPath,
            write: repair,
            repair: repair,
            dryRun: !repair,
            backupRoot: backupRoot
        )
        let currentYaml: String? = coreReport.exists
            ? try? String(contentsOfFile: coreReport.faberYamlPath, encoding: .utf8)
            : nil
        return ProjectOnboardReport(
            repoPath: coreReport.repoPath,
            faberYamlPath: coreReport.faberYamlPath,
            exists: coreReport.exists,
            loadStatus: coreReport.loadStatus,
            quarantinedPlatforms: coreReport.quarantinedPlatforms,
            findings: coreReport.findings.map {
                ProjectOnboardFinding(
                    code: $0.code,
                    severity: $0.severity,
                    platform: $0.platform,
                    targetID: $0.targetID,
                    message: $0.message,
                    suggestedFix: $0.suggestedFix,
                    autoFixable: $0.autoFixable
                )
            },
            discoveredTargets: coreReport.discoveredTargets.map {
                ProjectOnboardDiscoveredTarget(
                    targetID: $0.targetID,
                    platform: $0.platform,
                    app: $0.app,
                    detectedPort: $0.detectedPort,
                    staticDir: $0.staticDir,
                    sourcePaths: $0.sourcePaths,
                    desktop: $0.desktop,
                    toolkit: $0.toolkit,
                    evidenceFiles: $0.evidenceFiles
                )
            },
            hasChanges: coreReport.hasChanges,
            diffPreview: coreReport.diffPreview,
            proposedYaml: coreReport.proposedYaml,
            wroteFile: coreReport.wroteFile,
            backupPath: coreReport.backupPath,
            currentYaml: currentYaml
        )
    }
}

// MARK: - Unified Health & Doctor ViewModel (100% backed by DoctorReport v2 & OnboardingState)

@Observable
@MainActor
final class HealthDoctorModel {
    typealias DoctorRunner = @Sendable (DoctorOptions) throws -> DoctorReport
    typealias EnvironmentRunner = @Sendable () -> EnvironmentScanReport?
    typealias LANDiscoveryRunner = @Sendable () -> LANDiscoveryReport
    typealias PairRunner = @Sendable (RemotePairingRequest) -> RemotePairingReport
    typealias ProjectRunner = @Sendable (String, Bool) throws -> ProjectOnboardReport

    // Sheet & Navigation
    var isPresented: Bool = false
    var selectedTab: HealthDoctorTab = .daemon
    var showTechnicalDetails: Bool = false

    // Shared State (Mirrors ~/.faber/onboarding-state.json + DoctorReport v2)
    var doctorReport: DoctorReport?
    var shmConsumerStatsProvider: () -> ShmTelemetrySnapshot = { .init() }
    var onboardingState: OnboardingState?
    var environmentScan: EnvironmentScanReport?
    var dismissedBanner: Bool = false
    var allowHostWindow: Bool = false
    @ObservationIgnored private var hostWindowRevokedThisSession: Bool = false
    var liveProjectURL: URL?
    var liveProjectReadyTargetCount: Int = 0
    var liveRunningTargetCount: Int = 0
    var liveRunningPlatforms: Set<FaberPlatform> = []

    var isRefreshing: Bool = false
    var isRunningDeepProbe: Bool = false
    var isApplyingSafeFixes: Bool = false
    var verifyingPlatform: FaberPlatform?
    var copiedDiagnostics: Bool = false
    var statusMessage: String?
    var errorMessage: String? {
        didSet {
            errorStateStore?.mirrorGUIError(action: "health-doctor.error", message: errorMessage)
        }
    }

    // Tab 2 & 3: Centralized ~/.faber/machines.json Management & Provisioning
    var machinesDocument: MachinesConfigDocument = .defaultDocument()
    var machinesMigratedFrom: String?
    var copiedMachinesPath: Bool = false
    var testingMachineTargets: Set<String> = []
    var machineTestReports: [String: MachinesTestReport] = [:]
    var expandedProvisionPlatforms: Set<FaberPlatform> = []
    var provisionDrafts: [FaberPlatform: MachineProvisionSettings] = [:]
    var provisioningPlatform: FaberPlatform?
    var lastProvisionReceipt: TargetProvisionReceipt?

    // Add LAN Machine Form (persists directly to machines.json)
    var newMachineID: String = ""
    var newMachineName: String = ""
    var newMachineHost: String = ""
    var newMachinePlatforms: Set<FaberPlatform> = [.macos]
    var newMachineLinuxRemoteKind: LinuxRemoteKind = .remoteLima
    var newMachineWebRemoteKind: WebRemoteKind = .remoteBrowser
    var newMachineNotes: String = ""
    var newMachineInstallHelper: Bool = false
    var newMachineSetActive: Bool = true

    // Physical Device Discovery (iOS devicectl / Android adb / HarmonyOS hdc)
    var discoveredPhysicalDevices: [DiscoveredPhysicalDevice] = []
    var isScanningPhones: Bool = false

    // Tab 3: LAN & Helpers
    var discoveredPeers: [DiscoveredPeer] = []
    var configuredRunners: [LivePlatform: RunnerProfile] = [:]
    var isScanningLAN: Bool = false
    var isPairing: Bool = false
    var pairingHostInput: String = ""
    var pairingPortInput: String = ""
    var pairingProxyJumpInput: String = ""
    var pairingPlatformsInput: String = ""
    var pairingReport: RemotePairingReport?

    // Tab 4: AI Providers (Optional — zero secrets persisted outside Keychain)
    var aiConfigured: [AIProviderConfig] = []
    var aiDetectedLocal: [AIDiscoveredLocalCandidate] = []
    var aiProbeReport: AIProviderProbeReport?
    var isScanningAI: Bool = false
    var isProbingAI: Bool = false
    var allowCloudAI: Bool = false
    var cloudProviderID: String = "cloud-ai"
    var cloudKind: AIProviderKind = .anthropic
    var cloudBaseURL: String = ""
    var cloudModel: String = ""
    var cloudAPIKey: String = ""

    // Tab 5: Project & Errors
    var projectReport: ProjectOnboardReport?
    var isInspectingProject: Bool = false
    var isApplyingProjectFix: Bool = false

    // Injected Dependencies
    @ObservationIgnored let daemonPaths: DaemonPaths
    @ObservationIgnored let machinesConfigURL: URL
    @ObservationIgnored let runnersConfigURL: URL
    @ObservationIgnored let aiService: AIProviderService
    @ObservationIgnored private let doctorRunner: DoctorRunner
    @ObservationIgnored private let environmentRunner: EnvironmentRunner
    @ObservationIgnored private let lanDiscoveryRunner: LANDiscoveryRunner
    @ObservationIgnored private let pairRunner: PairRunner
    @ObservationIgnored private let projectRunner: ProjectRunner
    @ObservationIgnored private let machineTestRunner: @Sendable (String, URL) throws -> MachinesTestReport
    @ObservationIgnored private let physicalDeviceScanner: @Sendable () -> PhysicalDevicesDiscoveryReport
    @ObservationIgnored private let provisionRunner: @Sendable (FaberPlatform, MachineProvisionSettings, Bool, URL) -> TargetProvisionReceipt
    @ObservationIgnored private let imageImportRunner: @Sendable (FaberPlatform, String, String?, Bool, URL) -> TargetProvisionReceipt
    @ObservationIgnored private let saveOnboardingState: @Sendable (OnboardingState) throws -> Void
    @ObservationIgnored private let isFixtureBacked: Bool
    @ObservationIgnored private let errorStateStore: LiveWallStateStore?
    @ObservationIgnored var onProjectFixed: (() -> Void)?
    @ObservationIgnored var onMachinesChanged: (() -> Void)?

    init(
        daemonPaths: DaemonPaths = .fromEnvironment(),
        machinesConfigURL: URL? = nil,
        runnersConfigURL: URL? = nil,
        aiService: AIProviderService? = nil,
        doctorRunner: DoctorRunner? = nil,
        environmentRunner: EnvironmentRunner? = nil,
        lanDiscoveryRunner: LANDiscoveryRunner? = nil,
        pairRunner: PairRunner? = nil,
        projectRunner: ProjectRunner? = nil,
        machineTestRunner: (@Sendable (String, URL) throws -> MachinesTestReport)? = nil,
        physicalDeviceScanner: (@Sendable () -> PhysicalDevicesDiscoveryReport)? = nil,
        provisionRunner: (@Sendable (FaberPlatform, MachineProvisionSettings, Bool, URL) -> TargetProvisionReceipt)? = nil,
        imageImportRunner: (@Sendable (FaberPlatform, String, String?, Bool, URL) -> TargetProvisionReceipt)? = nil,
        saveOnboardingState: (@Sendable (OnboardingState) throws -> Void)? = nil,
        initialState: OnboardingState? = nil,
        initialReport: DoctorReport? = nil,
        initialMachines: MachinesConfigDocument? = nil,
        allowHostWindow: Bool = ProcessInfo.processInfo.environment["FABER_ALLOW_HOST_WINDOW"] == "1",
        isFixtureBacked: Bool = false,
        errorStateStore: LiveWallStateStore? = LiveWallStateStore.defaultForGUIErrorMirror()
    ) {
        self.daemonPaths = daemonPaths
        let resolvedMachinesURL = (machinesConfigURL ?? daemonPaths.machinesConfigURL).standardizedFileURL
        self.machinesConfigURL = resolvedMachinesURL
        let resolvedRunnersURL = runnersConfigURL ?? OnboardingService.resolvedRunnersConfigURL(for: daemonPaths)
        self.runnersConfigURL = resolvedRunnersURL
        let resolvedAIService = aiService ?? AIProviderService(daemonRoot: daemonPaths.rootURL)
        self.aiService = resolvedAIService
        self.doctorRunner = doctorRunner ?? { options in
            // Fast probes stay responsive (15s); deep probes match RuntimeDoctor's canary budget (1800s).
            let timeout: TimeInterval = options.deep ? 1_800.0 : 15.0
            let client = FaberDaemonClient(paths: daemonPaths, timeout: timeout)
            var params: [String: JSONValue] = [
                "deep": .bool(options.deep),
                "fix": .bool(options.fix),
                "layer": .string(options.layer.rawValue),
                "includeErrorLimit": .integer(Int64(options.includeErrorLimit)),
            ]
            if let platform = options.platform {
                params["platform"] = .string(platform.rawValue)
            }
            if let projectDir = options.projectDir {
                params["dir"] = .string(projectDir)
            }
            do {
                let value = try client.call("doctor", params: .object(params), autoLaunch: false)
                return try value.decode(DoctorReport.self)
            } catch {
                // Honest fallback: report daemon reachability failure cleanly while still permitting local diagnostics.
                throw NSError(
                    domain: "FaberHealthDoctorRPC",
                    code: 3,
                    userInfo: [
                        NSLocalizedDescriptionKey: "faberd is unreachable for live doctor RPC (\(Self.formatError(error))). Start faberd or run 'faber doctor' in CLI.",
                    ]
                )
            }
        }
        self.environmentRunner = environmentRunner ?? {
            let client = FaberDaemonClient(paths: daemonPaths, timeout: 10.0)
            guard let value = try? client.call("environment.scan", params: .object([:]), autoLaunch: false),
                  let report = try? value.decode(EnvironmentScanReport.self) else {
                // Preserve nil rather than fabricating a 0 MB EnvironmentScanReport on RPC failure.
                return nil
            }
            return report
        }
        self.lanDiscoveryRunner = lanDiscoveryRunner ?? {
            let client = FaberDaemonClient(paths: daemonPaths, timeout: 10.0)
            if let value = try? client.call(
                "lan.discover",
                params: .object(["bonjourTimeoutSeconds": .number(HealthDoctorMetrics.bonjourTimeoutSeconds)]),
                autoLaunch: false
            ),
               let report = try? value.decode(LANDiscoveryReport.self) {
                return report
            }
            return LANDiscoveryReport(
                peers: [],
                sourcesQueried: ["faberd-unreachable"],
                scannedAt: ISO8601DateFormatter().string(from: Date())
            )
        }
        self.pairRunner = pairRunner ?? { request in
            let client = FaberDaemonClient(paths: daemonPaths, timeout: 30.0)
            do {
                let value = try client.call("remote.pair", params: try JSONValue(encoding: request), autoLaunch: false)
                return try value.decode(RemotePairingReport.self)
            } catch {
                return RemotePairingReport(
                    ok: false,
                    status: .unreachable,
                    host: request.host,
                    dryRun: request.dryRun,
                    attestationStatus: AttestationStatus.needsSetup.rawValue,
                    errorCode: "DAEMON_UNREACHABLE",
                    remediation: "faberd is unreachable (\(Self.formatError(error))). Start faberd or run 'faber onboard pair --host \(request.host)'.",
                    exitCode: 3
                )
            }
        }
        self.projectRunner = projectRunner ?? { repoPath, repair in
            try FaberProjectCLIClient.runProject(repoPath: repoPath, repair: repair, daemonPaths: daemonPaths)
        }
        self.machineTestRunner = machineTestRunner ?? { target, configURL in
            try MachinesRegistry.testTarget(target, at: configURL)
        }
        self.physicalDeviceScanner = physicalDeviceScanner ?? {
            MachinesRegistry.discoverPhysicalDevices()
        }
        self.provisionRunner = provisionRunner ?? { platform, settings, execute, configURL in
            let coordinator: (any VMReservationCoordinator)?
            if execute && platform == .linux {
                coordinator = try? GuestScheduler.sharedPersistentScheduler(
                    paths: daemonPaths,
                    volumeURL: LocalVMManager.defaultVMRootDirectory
                )
                if coordinator == nil {
                    return TargetProvisionReceipt(
                        status: "failed",
                        platform: platform.rawValue,
                        name: settings.vmName ?? LocalVMManager.defaultVMName(for: .linux),
                        channel: "stable",
                        source: "lima",
                        steps: [],
                        remediation: "Could not open the persistent guest reservation ledger for Linux VM admission.",
                        exitCode: 1,
                        checkedAt: ISO8601DateFormatter().string(from: Date())
                    )
                }
            } else {
                coordinator = nil
            }
            let provisioner = TargetProvisioner(
                runnersConfigURL: daemonPaths.runnersConfigURL,
                machinesConfigURL: configURL,
                governor: .shared,
                reservationCoordinator: coordinator
            )
            return provisioner.provision(
                platform: platform.rawValue,
                name: settings.vmName,
                fromLan: settings.goldenCacheHost,
                execute: execute
            )
        }
        self.imageImportRunner = imageImportRunner ?? { platform, path, name, execute, configURL in
            let provisioner = TargetProvisioner(
                runnersConfigURL: daemonPaths.runnersConfigURL,
                machinesConfigURL: configURL,
                governor: .shared
            )
            return provisioner.importImage(
                platform: platform.rawValue,
                path: path,
                name: name,
                execute: execute
            )
        }
        self.saveOnboardingState = saveOnboardingState ?? { state in
            _ = try OnboardingStateStore.save(state, paths: daemonPaths)
        }
        self.isFixtureBacked = isFixtureBacked
        self.errorStateStore = errorStateStore
        self.allowHostWindow = allowHostWindow

        let persisted = initialState ?? (isFixtureBacked ? nil : (try? OnboardingStateStore.readIfPresent(paths: daemonPaths)))
        self.onboardingState = persisted
        self.dismissedBanner = persisted?.dismissedBanner ?? false
        self.doctorReport = initialReport
        if let initialMachines {
            self.machinesDocument = initialMachines
            self.syncDraftsFromDocument(initialMachines)
        } else {
            self.syncDraftsFromDocument(self.machinesDocument)
        }
        if !isFixtureBacked {
            reloadConfiguredRunners()
            reloadAIConfig()
        }
    }

    var hasPersistedHostWindowMode: Bool {
        machinesDocument.platformConfig(for: .macos).activeMode == .hostWindowOptIn
    }

    /// Reverts macOS back to isolated VM mode for this session and clears any legacy persisted opt-in.
    func revertToIsolatedVM() {
        hostWindowRevokedThisSession = true
        allowHostWindow = false
        if hasPersistedHostWindowMode {
            setPlatformMode(.macos, mode: .localVM)
        } else {
            onMachinesChanged?()
            statusMessage = "macOS reverted to Isolated VM mode."
        }
    }

    func syncLiveProjectContext(
        projectURL: URL?,
        readyTargetCount: Int,
        runningTargetCount: Int,
        runningPlatforms: Set<FaberPlatform>
    ) {
        self.liveProjectURL = projectURL
        self.liveProjectReadyTargetCount = readyTargetCount
        self.liveRunningTargetCount = runningTargetCount
        self.liveRunningPlatforms = runningPlatforms
    }

    // MARK: - Computed Summaries

    var readinessTier: ReadinessTier {
        doctorReport?.readinessTier ?? onboardingState?.readinessTier ?? .t0AuditReady
    }

    var readinessCounts: (ready: Int, total: Int, needsSetup: Int, degradedOrError: Int) {
        let totalPlatforms = LivePlatform.allCases.count
        guard let report = doctorReport else {
            let liveReady = liveRunningPlatforms.count
            return (liveReady, totalPlatforms, max(totalPlatforms - liveReady, 0), 0)
        }
        let platforms = report.platforms
        let ready = platforms.filter {
            Self.isHealthyStatus($0.status)
                || FaberPlatform(rawValue: $0.platform.rawValue).map { liveRunningPlatforms.contains($0) } == true
        }.count
        let needsSetup = platforms.filter {
            $0.status == AttestationStatus.needsSetup.rawValue
                && FaberPlatform(rawValue: $0.platform.rawValue).map { !liveRunningPlatforms.contains($0) } != false
        }.count
        let trouble = platforms.filter {
            $0.status == AttestationStatus.degraded.rawValue
                || $0.status == AttestationStatus.configError.rawValue
                || $0.status == AttestationStatus.incompatible.rawValue
        }.count
        return (ready, max(platforms.count, 1), needsSetup, trouble)
    }

    var toolbarLabel: String {
        if allowHostWindow {
            return "Host Window"
        }
        guard doctorReport != nil else {
            if liveRunningTargetCount > 0 {
                return "Live (\(liveRunningTargetCount))"
            }
            return "Setup & Health"
        }
        let counts = readinessCounts
        if counts.degradedOrError > 0 {
            return "\(counts.degradedOrError) Issue\(counts.degradedOrError == 1 ? "" : "s")"
        }
        if counts.ready == counts.total {
            return "Ready \(counts.ready)/\(counts.total)"
        }
        if counts.needsSetup > 0 {
            return "Setup & Health (\(counts.needsSetup))"
        }
        return "Ready \(counts.ready)/\(counts.total)"
    }

    var toolbarSymbolName: String {
        if allowHostWindow {
            return "macwindow.badge.plus"
        }
        guard doctorReport != nil else {
            return "stethoscope"
        }
        let counts = readinessCounts
        if counts.degradedOrError > 0 {
            return "exclamationmark.triangle.fill"
        }
        if counts.ready == counts.total {
            return "checkmark.circle.fill"
        }
        if counts.ready > 0 {
            return "circle.bottomhalf.filled"
        }
        return "stethoscope"
    }

    var toolbarTone: QuickCheckTone {
        if allowHostWindow { return .warning }
        guard doctorReport != nil else { return .pending }
        let counts = readinessCounts
        if counts.degradedOrError > 0 { return .warning }
        if counts.ready == counts.total { return .ready }
        if counts.ready > 0 { return .remote }
        return .pending
    }

    var shouldShowChecklistBanner: Bool {
        readinessTier < .t2PartialNative && !dismissedBanner
    }

    var quickCheckPills: [QuickCheckPillItem] {
        let webReport = doctorReport?.platforms.first { $0.platform == .web }
        let webTone: QuickCheckTone
        let webDetail: String
        if let webReport {
            if Self.isHealthyStatus(webReport.status) {
                webTone = webReport.status == AttestationStatus.verifiedRemote.rawValue ? .remote : .ready
                webDetail = "Ready"
            } else if webReport.status == AttestationStatus.incompatible.rawValue {
                webTone = .error
                webDetail = "Incompatible"
            } else if webReport.status == AttestationStatus.needsSetup.rawValue {
                webTone = .pending
                webDetail = "Needs Setup"
            } else {
                webTone = .warning
                webDetail = "Check"
            }
        } else {
            webTone = .pending
            webDetail = "Scanning…"
        }

        let localReady = doctorReport?.layers?.localVmsAndEmulators?.verifiedLocal.count ?? 0
        let localTools = doctorReport?.layers?.localVmsAndEmulators?.detectedTools.count ?? 0
        let localTone: QuickCheckTone = localReady > 0 ? .ready : (localTools > 0 ? .remote : .pending)
        let localDetail = localReady > 0
            ? "\(localReady) ready"
            : (localTools > 0 ? "\(localTools) tools" : "Needs setup")

        let lan = doctorReport?.layers?.lanRunnersAndHelpers
        let lanTone: QuickCheckTone
        let lanDetail: String
        if let lan {
            if !lan.configValid {
                lanTone = .warning
                lanDetail = "Config error"
            } else if lan.configured == 0 {
                lanTone = .pending
                lanDetail = "None paired"
            } else if lan.reachable == lan.configured {
                lanTone = .remote
                lanDetail = "\(lan.reachable)/\(lan.configured) online"
            } else {
                lanTone = .warning
                lanDetail = "\(lan.reachable)/\(lan.configured) online"
            }
        } else {
            lanTone = .pending
            lanDetail = "Optional"
        }

        return [
            QuickCheckPillItem(id: "web", label: "Web", detail: webDetail, symbolName: "globe", tone: webTone),
            QuickCheckPillItem(id: "local", label: "Local Runtimes", detail: localDetail, symbolName: "desktopcomputer", tone: localTone),
            QuickCheckPillItem(id: "lan", label: "LAN Fleet", detail: lanDetail, symbolName: "network", tone: lanTone),
        ]
    }

    var checklistSummaryLine: String {
        var parts: [String] = []
        if let project = doctorReport?.layers?.projectAndErrors?.activeProject {
            var label = "Project opened (\(project.readyTargets) ready)"
            if liveRunningTargetCount > 0 {
                label += " · \(liveRunningTargetCount) live"
            }
            parts.append(label)
        } else if liveProjectURL != nil {
            var label = "Project opened (\(liveProjectReadyTargetCount) target\(liveProjectReadyTargetCount == 1 ? "" : "s")"
            if liveRunningTargetCount > 0 {
                label += ", \(liveRunningTargetCount) live"
            }
            label += ")"
            parts.append(label)
        } else {
            parts.append("No project open")
        }
        let counts = readinessCounts
        parts.append("\(counts.ready)/\(counts.total) platforms ready")
        if counts.needsSetup > 0 {
            parts.append("\(counts.needsSetup) optional runtime\(counts.needsSetup == 1 ? "" : "s") not set up")
        }
        if aiConfigured.isEmpty {
            parts.append("AI optional")
        } else {
            parts.append("\(aiConfigured.count) AI provider\(aiConfigured.count == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }

    static func isHealthyStatus(_ raw: String?) -> Bool {
        guard let raw else { return false }
        return raw == "VERIFIED"
            || raw == AttestationStatus.verifiedLocal.rawValue
            || raw == AttestationStatus.verifiedRemote.rawValue
    }

    static func readinessKind(
        for target: WorkbenchTargetState,
        quarantined: [FaberPlatform: ManifestDiagnostic],
        doctorReport: DoctorReport?
    ) -> TargetReadinessKind {
        if target.isRunning { return .live }
        if quarantined[target.platform] != nil { return .configWarning }
        let raw = target.runtimeStatus ?? doctorReport?.platforms.first(where: { $0.platform == target.platform })?.status
        switch raw {
        case "VERIFIED", AttestationStatus.verifiedLocal.rawValue:
            return .ready
        case AttestationStatus.verifiedRemote.rawValue:
            return .remoteReady
        case AttestationStatus.needsSetup.rawValue:
            return .needsSetup
        case AttestationStatus.configError.rawValue:
            return .configWarning
        case AttestationStatus.degraded.rawValue:
            return .degraded
        case AttestationStatus.incompatible.rawValue:
            return .incompatible
        default:
            return .offline
        }
    }

    func estimatedDownloadBytes(for platform: FaberPlatform) -> UInt64 {
        if let scanned = environmentScan?.estimatedDownloadBytes(for: platform.rawValue) {
            return scanned
        }
        switch platform {
        case .web: return EnvironmentScanner.estimatedWebBrowserBytes
        case .ios: return EnvironmentScanner.estimatedIOSRuntimeBytes
        case .macos: return EnvironmentScanner.estimatedMacOSImageBytes
        case .linux: return EnvironmentScanner.estimatedLinuxImageBytes
        case .windows: return EnvironmentScanner.estimatedWindowsImageBytes
        case .android: return EnvironmentScanner.estimatedAndroidImageBytes
        case .harmony: return EnvironmentScanner.estimatedHarmonyImageBytes
        }
    }

    func activeDownload(for platform: FaberPlatform) -> OnboardingDownloadState? {
        onboardingState?.activeDownloads.first { $0.platform.lowercased() == platform.rawValue.lowercased() }
    }

    func cachedArtifacts(for platform: FaberPlatform) -> [DetectedArtifact] {
        environmentScan?.artifacts.filter { $0.platform.lowercased() == platform.rawValue.lowercased() } ?? []
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 MB" }
        let double = Double(bytes)
        if double >= HealthDoctorMetrics.bytesPerGiB {
            return String(format: "%.1f GB", double / HealthDoctorMetrics.bytesPerGiB)
        }
        return String(format: "%.0f MB", max(1, double / HealthDoctorMetrics.bytesPerMiB))
    }

    static func humanStatusLabel(_ raw: String) -> String {
        switch raw {
        case "VERIFIED", AttestationStatus.verifiedLocal.rawValue: "Verified Local"
        case AttestationStatus.verifiedRemote.rawValue: "Verified Remote"
        case AttestationStatus.needsSetup.rawValue: "Needs Setup"
        case AttestationStatus.configError.rawValue: "Config Warning"
        case AttestationStatus.degraded.rawValue: "Degraded"
        case AttestationStatus.incompatible.rawValue: "Incompatible"
        default: "Not Verified"
        }
    }

    static func statusTone(_ raw: String) -> QuickCheckTone {
        switch raw {
        case "VERIFIED", AttestationStatus.verifiedLocal.rawValue: .ready
        case AttestationStatus.verifiedRemote.rawValue: .remote
        case AttestationStatus.needsSetup.rawValue: .pending
        case AttestationStatus.configError.rawValue, AttestationStatus.degraded.rawValue: .warning
        case AttestationStatus.incompatible.rawValue: .error
        default: .pending
        }
    }

    static func tierDisplayTitle(_ tier: ReadinessTier) -> String {
        switch tier {
        case .t0AuditReady: "Audit Ready"
        case .t1WebFast: "Web Fast Ready"
        case .t2PartialNative: "Partial Native Ready"
        case .t3FullMatrix: "Full Matrix Ready"
        }
    }

    static func platformDisplayTitle(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let platform = FaberPlatform(rawValue: lower) {
            return platform.displayTitle
        }
        return raw.capitalized
    }

    static func aiKindDisplayName(_ kind: AIProviderKind) -> String {
        switch kind {
        case .ollama: "Ollama"
        case .lmstudio: "LM Studio"
        case .openaiCompat: "OpenAI-Compatible"
        case .anthropic: "Anthropic"
        case .gemini: "Google Gemini"
        case .cli: "Local CLI Agent"
        }
    }

    static func peerSourceLabel(_ source: DiscoveredPeerSource) -> String {
        switch source {
        case .bonjour: "Bonjour"
        case .sshConfig: "SSH Config"
        case .tailscale: "Tailscale"
        case .manual: "Manual"
        }
    }

    // MARK: - Actions

    func open(tab: HealthDoctorTab = .daemon, projectDir: String? = nil) {
        selectedTab = tab
        isPresented = true
        if !isFixtureBacked {
            Task {
                await refreshFast(projectDir: projectDir)
                if tab == .projectErrors, let projectDir {
                    await inspectProject(at: projectDir)
                }
            }
        }
    }

    func dismissChecklistBanner() {
        dismissedBanner = true
        var updated = onboardingState ?? OnboardingState(faberVersion: FaberVersion.current)
        updated.dismissedBanner = true
        updated.updatedAt = ISO8601DateFormatter().string(from: Date())
        onboardingState = updated
        if !isFixtureBacked {
            let saver = saveOnboardingState
            Task.detached(priority: .utility) {
                try? saver(updated)
            }
        }
    }

    nonisolated private static func formatError(_ error: Error, platform: FaberPlatform? = nil) -> String {
        let presentation = FaberErrorCatalog.describe(error, platform: platform)
        if let remediation = presentation.remediation, !remediation.isEmpty {
            return "\(presentation.summary) \(remediation)"
        }
        return presentation.summary
    }

    static let environmentScanUnavailableMessage = "Environment scan unavailable from faberd; showing default size estimates."

    func refreshFast(projectDir: String? = nil) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        errorMessage = nil
        defer { isRefreshing = false }
        let runner = doctorRunner
        let envRunner = environmentRunner
        let options = DoctorOptions(projectDir: projectDir, deep: false, fix: false)
        do {
            async let reportTask = Task.detached(priority: .userInitiated) {
                try runner(options)
            }.value
            async let envTask = Task.detached(priority: .utility) {
                envRunner()
            }.value
            let (report, env) = try await (reportTask, envTask)
            doctorReport = report
            if let env {
                environmentScan = env
                if statusMessage == Self.environmentScanUnavailableMessage {
                    statusMessage = nil
                }
            } else {
                environmentScan = nil
                statusMessage = Self.environmentScanUnavailableMessage
            }
            if !isFixtureBacked {
                reloadConfiguredRunners()
                reloadAIConfig()
            }
            if let projectDir, selectedTab == .projectErrors {
                await inspectProject(at: projectDir)
            }
        } catch {
            errorMessage = Self.formatError(error)
        }
    }

    func runDeepProbe(projectDir: String? = nil) async {
        guard !isRunningDeepProbe else { return }
        isRunningDeepProbe = true
        errorMessage = nil
        statusMessage = "Running deep runtime probe…"
        defer { isRunningDeepProbe = false }
        let runner = doctorRunner
        let options = DoctorOptions(projectDir: projectDir, deep: true, fix: false)
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try runner(options)
            }.value
            doctorReport = report
            statusMessage = "Deep probe completed (\(report.coverage["verified"] ?? 0)/\(report.platforms.count) verified)."
        } catch {
            errorMessage = Self.formatError(error)
            statusMessage = nil
        }
    }

    func runSafeFixes(projectDir: String? = nil) async {
        guard !isApplyingSafeFixes else { return }
        isApplyingSafeFixes = true
        errorMessage = nil
        defer { isApplyingSafeFixes = false }
        let runner = doctorRunner
        let options = DoctorOptions(projectDir: projectDir, deep: false, fix: true)
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try runner(options)
            }.value
            doctorReport = report
            let appliedCount = report.fixesApplied.filter(\.applied).count
            statusMessage = appliedCount == 0
                ? "No safe fixes were needed."
                : "Applied \(appliedCount) safe fix\(appliedCount == 1 ? "" : "es")."
        } catch {
            errorMessage = Self.formatError(error)
        }
    }

    func verifyPlatform(_ platform: FaberPlatform, projectDir: String? = nil) async {
        guard verifyingPlatform == nil else { return }
        verifyingPlatform = platform
        errorMessage = nil
        defer { verifyingPlatform = nil }
        let runner = doctorRunner
        let options = DoctorOptions(platform: platform, projectDir: projectDir, deep: true, fix: false)
        do {
            let single = try await Task.detached(priority: .userInitiated) {
                try runner(options)
            }.value
            if let existing = doctorReport {
                var merged = existing.platforms
                for updated in single.platforms {
                    if let idx = merged.firstIndex(where: { $0.platform == updated.platform }) {
                        merged[idx] = updated
                    } else {
                        merged.append(updated)
                    }
                }
                doctorReport = DoctorReport(
                    schemaVersion: existing.schemaVersion,
                    reportId: single.reportId,
                    ok: single.ok,
                    exitCode: single.exitCode,
                    status: existing.status,
                    readinessTier: max(existing.readinessTier, single.readinessTier),
                    layer: existing.layer,
                    mode: "deep",
                    checkedAt: single.checkedAt,
                    durationMs: single.durationMs,
                    layers: existing.layers,
                    platforms: merged,
                    transport: existing.transport,
                    coverage: existing.coverage,
                    sourceDigests: existing.sourceDigests,
                    remediation: existing.remediation,
                    findings: existing.findings,
                    fixesApplied: existing.fixesApplied,
                    recommendedActions: existing.recommendedActions
                )
            } else {
                doctorReport = single
            }
            if let match = single.platforms.first(where: { $0.platform == platform }) {
                statusMessage = "\(platform.displayTitle): \(Self.humanStatusLabel(match.status))."
            }
        } catch {
            errorMessage = Self.formatError(error, platform: platform)
        }
    }

    func copyDiagnosticReport() {
        guard let report = doctorReport else { return }
        let redacted = DoctorBundleRedactor.redactReport(report, anonymize: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(redacted) else { return }
        let text = String(decoding: data, as: UTF8.self)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedDiagnostics = true
        statusMessage = "Copied redacted diagnostic report to clipboard."
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: HealthDoctorMetrics.copyFeedbackDurationNs)
            copiedDiagnostics = false
        }
    }

    // MARK: - Tab 2 & 3: Centralized machines.json Management

    private func syncDraftsFromDocument(_ doc: MachinesConfigDocument) {
        var drafts: [FaberPlatform: MachineProvisionSettings] = [:]
        for platform in FaberPlatform.allCases {
            drafts[platform] = doc.platformConfig(for: platform).provision
        }
        provisionDrafts = drafts
    }

    func lanMachines(for platform: FaberPlatform) -> [MachineEntry] {
        machinesDocument.machines.filter { $0.kind == .lanSSH && $0.platforms.contains(platform) }
    }

    var allLANMachines: [MachineEntry] {
        machinesDocument.machines.filter { $0.kind == .lanSSH }.sorted { $0.id < $1.id }
    }

    func provisionDraft(for platform: FaberPlatform) -> MachineProvisionSettings {
        provisionDrafts[platform] ?? machinesDocument.platformConfig(for: platform).provision
    }

    func updateProvisionDraft(for platform: FaberPlatform, _ mutate: (inout MachineProvisionSettings) -> Void) {
        var copy = provisionDraft(for: platform)
        mutate(&copy)
        provisionDrafts[platform] = copy
    }

    func reloadMachines() {
        let registry = MachinesRegistry.loadOrDefault(from: machinesConfigURL)
        machinesDocument = registry.document
        machinesMigratedFrom = registry.migratedFrom
        syncDraftsFromDocument(registry.document)
        configuredRunners = registry.toRunnerProfileRegistry().profiles.filter { $0.value.transport == .ssh }
        // Never auto-enable hostWindowOptIn from persisted machines.json across launches,
        // and honor explicit session revocation even when FABER_ALLOW_HOST_WINDOW=1 is set.
        if !hostWindowRevokedThisSession && ProcessInfo.processInfo.environment["FABER_ALLOW_HOST_WINDOW"] == "1" {
            allowHostWindow = true
        }
        onMachinesChanged?()
    }

    func reloadConfiguredRunners() {
        if !isFixtureBacked {
            reloadMachines()
            return
        }
        let registry = RunnerProfileRegistry.loadOrDefault(from: runnersConfigURL)
        configuredRunners = registry.profiles.filter { $0.value.transport == .ssh }
    }

    func physicalDevices(for platform: FaberPlatform) -> [DiscoveredPhysicalDevice] {
        discoveredPhysicalDevices.filter { $0.platform == platform }
    }

    func scanPhysicalDevices() async {
        guard !isScanningPhones else { return }
        isScanningPhones = true
        errorMessage = nil
        defer { isScanningPhones = false }
        let scanner = physicalDeviceScanner
        let report = await Task.detached(priority: .userInitiated) {
            scanner()
        }.value
        discoveredPhysicalDevices = report.devices
        statusMessage = report.devices.isEmpty
            ? "No physical iOS, Android, or HarmonyOS devices detected."
            : "Found \(report.devices.count) physical device\(report.devices.count == 1 ? "" : "s")."
    }

    func setPlatformMode(
        _ platform: FaberPlatform,
        mode: MachineConnectionMode,
        host: String? = nil,
        vmName: String? = nil,
        machineId: String? = nil,
        device: String? = nil,
        deviceTransport: DeviceTransport? = nil,
        linuxRemoteKind: LinuxRemoteKind? = nil,
        webRemoteKind: WebRemoteKind? = nil
    ) {
        errorMessage = nil
        do {
            // Host Window mode is strictly per-session and must never persist across launches.
            if platform == .macos && mode == .hostWindowOptIn {
                hostWindowRevokedThisSession = false
                allowHostWindow = true
                statusMessage = "Host Window indicator enabled for this session only (machines.json remains isolated; pass --allow-host-window for CLI desktop attach)."
                onMachinesChanged?()
                return
            }
            if mode == .lanSSH, host == nil, machineId == nil,
               lanMachines(for: platform).isEmpty {
                errorMessage = "Add a LAN SSH machine for \(platform.displayTitle) in the LAN & SSH tab first."
                return
            }
            if mode == .physicalDevice, device == nil, machineId == nil {
                let firstDiscovered = physicalDevices(for: platform).first
                let saved = machinesDocument.machines.first { $0.kind == .physicalDevice && $0.platforms.contains(platform) }
                if let picked = firstDiscovered {
                    let updated = try MachinesRegistry.usePlatformMode(
                        platform: platform,
                        mode: mode,
                        device: picked.serial,
                        deviceTransport: picked.transport,
                        at: machinesConfigURL
                    )
                    machinesDocument = updated.document
                    syncDraftsFromDocument(updated.document)
                    configuredRunners = updated.toRunnerProfileRegistry().profiles.filter { $0.value.transport == .ssh }
                    statusMessage = "\(platform.displayTitle) switched to physical device '\(picked.name)'."
                    return
                } else if saved == nil && machinesDocument.platformConfig(for: platform).device == nil {
                    errorMessage = "Click Scan Phones to detect a USB/Wi-Fi device for \(platform.displayTitle) first."
                    return
                }
            }
            let updated = try MachinesRegistry.usePlatformMode(
                platform: platform,
                mode: mode,
                host: host,
                vmName: vmName,
                machineId: machineId,
                device: device,
                deviceTransport: deviceTransport,
                linuxRemoteKind: linuxRemoteKind,
                webRemoteKind: webRemoteKind,
                at: machinesConfigURL
            )
            machinesDocument = updated.document
            syncDraftsFromDocument(updated.document)
            configuredRunners = updated.toRunnerProfileRegistry().profiles.filter { $0.value.transport == .ssh }
            if platform == .macos {
                allowHostWindow = false
            }
            onMachinesChanged?()
            statusMessage = "\(platform.displayTitle) switched to \(mode.displayTitle(for: platform))."
        } catch {
            errorMessage = Self.formatError(error, platform: platform)
        }
    }

    func addLANMachine() async {
        let host = newMachineHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            errorMessage = "Enter an SSH host alias or user@host."
            return
        }
        let rawID = newMachineID.trimmingCharacters(in: .whitespacesAndNewlines)
        let machineID = rawID.isEmpty
            ? MachinesRegistry.sanitizedMachineID(from: host, existing: Set(machinesDocument.machines.map(\.id)))
            : rawID
        let displayName = newMachineName.trimmingCharacters(in: .whitespacesAndNewlines)
        let platforms = Array(newMachinePlatforms).sorted { $0.rawValue < $1.rawValue }
        guard !platforms.isEmpty else {
            errorMessage = "Select at least one platform for this LAN machine."
            return
        }
        let entry = MachineEntry(
            id: machineID,
            name: displayName.isEmpty ? host : displayName,
            kind: .lanSSH,
            platforms: platforms,
            host: host,
            transport: "ssh",
            linuxRemoteKind: platforms.contains(.linux) ? newMachineLinuxRemoteKind : nil,
            webRemoteKind: platforms.contains(.web) ? newMachineWebRemoteKind : nil,
            enabled: true,
            notes: newMachineNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : newMachineNotes
        )
        errorMessage = nil
        do {
            let updated = try MachinesRegistry.addMachine(
                entry,
                setActiveForPlatforms: newMachineSetActive,
                at: machinesConfigURL
            )
            machinesDocument = updated.document
            syncDraftsFromDocument(updated.document)
            configuredRunners = updated.toRunnerProfileRegistry().profiles.filter { $0.value.transport == .ssh }
            onMachinesChanged?()
            let shouldInstall = newMachineInstallHelper
            newMachineID = ""
            newMachineName = ""
            newMachineHost = ""
            newMachineNotes = ""
            statusMessage = "Saved LAN machine '\(entry.id)' to machines.json."
            if shouldInstall {
                await pairHost(host: host, platforms: platforms.map(\.rawValue), installHelpers: true)
            }
        } catch {
            errorMessage = Self.formatError(error)
        }
    }

    func removeMachine(id: String) {
        errorMessage = nil
        do {
            let updated = try MachinesRegistry.removeMachine(id: id, at: machinesConfigURL)
            machinesDocument = updated.document
            syncDraftsFromDocument(updated.document)
            configuredRunners = updated.toRunnerProfileRegistry().profiles.filter { $0.value.transport == .ssh }
            onMachinesChanged?()
            statusMessage = "Removed machine '\(id)' from machines.json."
        } catch {
            errorMessage = Self.formatError(error)
        }
    }

    func testMachine(target: String) async {
        guard !testingMachineTargets.contains(target) else { return }
        testingMachineTargets.insert(target)
        errorMessage = nil
        defer { testingMachineTargets.remove(target) }
        let runner = machineTestRunner
        let url = machinesConfigURL
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try runner(target, url)
            }.value
            machineTestReports[target] = report
            if !isFixtureBacked { reloadMachines() }
            statusMessage = "\(target): \(report.status) — \(report.detail)"
        } catch {
            errorMessage = Self.formatError(error)
        }
    }

    func saveProvisionSettings(for platform: FaberPlatform) {
        errorMessage = nil
        let draft = provisionDraft(for: platform)
        do {
            let patch = MachineProvisionPatch(
                vmName: draft.vmName ?? "",
                imageRef: draft.imageRef ?? "",
                goldenCacheHost: draft.goldenCacheHost ?? "",
                goldenCachePath: draft.goldenCachePath ?? "",
                goldenSHA256: draft.goldenSHA256 ?? "",
                virtioDriversPath: draft.virtioDriversPath ?? "",
                cpuCores: draft.cpuCores,
                memoryGB: draft.memoryGB,
                diskGB: draft.diskGB,
                autoPullFromLAN: draft.autoPullFromLAN
            )
            let updated = try MachinesRegistry.updateProvision(platform: platform, patch: patch, at: machinesConfigURL)
            machinesDocument = updated.document
            syncDraftsFromDocument(updated.document)
            statusMessage = "Saved \(platform.displayTitle) provision settings to machines.json."
        } catch {
            errorMessage = Self.formatError(error, platform: platform)
        }
    }

    func runProvision(for platform: FaberPlatform, execute: Bool) async {
        guard provisioningPlatform == nil else { return }
        saveProvisionSettings(for: platform)
        guard errorMessage == nil else { return }
        provisioningPlatform = platform
        defer { provisioningPlatform = nil }
        let settings = provisionDraft(for: platform)
        let runner = provisionRunner
        let url = machinesConfigURL
        let receipt = await Task.detached(priority: .userInitiated) {
            runner(platform, settings, execute, url)
        }.value
        lastProvisionReceipt = receipt
        if execute, receipt.exitCode == 0 {
            let now = ISO8601DateFormatter().string(from: Date())
            _ = try? MachinesRegistry.updateProvision(
                platform: platform,
                patch: MachineProvisionPatch(lastProvisionedAt: now, lastVerifiedAt: now, lastVerifiedStatus: receipt.status),
                at: machinesConfigURL
            )
            if !isFixtureBacked { reloadMachines() }
        }
        statusMessage = "\(platform.displayTitle) provision (\(execute ? "execute" : "dry-run")): \(receipt.status)."
    }

    func importImage(for platform: FaberPlatform, path: String, name: String? = nil, execute: Bool = true) async {
        guard provisioningPlatform == nil else { return }
        provisioningPlatform = platform
        errorMessage = nil
        defer { provisioningPlatform = nil }
        let runner = imageImportRunner
        let url = machinesConfigURL
        let receipt = await Task.detached(priority: .userInitiated) {
            runner(platform, path, name, execute, url)
        }.value
        lastProvisionReceipt = receipt
        if receipt.exitCode == 0 {
            if !isFixtureBacked { reloadMachines() }
            statusMessage = "Imported image for \(platform.displayTitle): \(receipt.status)."
        } else {
            errorMessage = receipt.remediation ?? "Failed to import image for \(platform.displayTitle)."
        }
    }

    func copyMachinesConfigPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(machinesConfigURL.path, forType: .string)
        copiedMachinesPath = true
        statusMessage = "Copied machines.json path."
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: HealthDoctorMetrics.copyFeedbackDurationNs)
            copiedMachinesPath = false
        }
    }

    func revealMachinesConfigInFinder() {
        let fm = FileManager.default
        if fm.fileExists(atPath: machinesConfigURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([machinesConfigURL])
        } else {
            let parent = machinesConfigURL.deletingLastPathComponent()
            NSWorkspace.shared.open(parent)
        }
    }

    func scanLANPeers() async {
        guard !isScanningLAN else { return }
        isScanningLAN = true
        errorMessage = nil
        defer { isScanningLAN = false }
        let scanner = lanDiscoveryRunner
        let report = await Task.detached(priority: .userInitiated) {
            scanner()
        }.value
        discoveredPeers = report.peers
        if report.sourcesQueried == ["faberd-unreachable"] {
            errorMessage = "faberd is unreachable for LAN discovery. Start faberd or run 'faber onboard pair --discover'."
            statusMessage = nil
        } else {
            statusMessage = report.peers.isEmpty
                ? "No LAN or SSH config peers found."
                : "Found \(report.peers.count) peer\(report.peers.count == 1 ? "" : "s") (none auto-connected)."
        }
    }

    func pairHost(host: String, platforms: [String], installHelpers: Bool) async {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isPairing else { return }
        isPairing = true
        errorMessage = nil
        defer { isPairing = false }
        let port = Int(pairingPortInput.trimmingCharacters(in: .whitespacesAndNewlines))
        let proxy = pairingProxyJumpInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = RemotePairingRequest(
            host: trimmed,
            platforms: platforms,
            installHelpers: installHelpers,
            dryRun: false,
            port: (port != nil && port! > 0 && port! <= 65535) ? port : nil,
            proxyJump: proxy.isEmpty ? nil : proxy
        )
        let runner = pairRunner
        let report = await Task.detached(priority: .userInitiated) {
            runner(request)
        }.value
        pairingReport = report
        if report.ok {
            statusMessage = "Paired \(report.host) (\(Self.humanStatusLabel(report.attestationStatus)))."
            if !isFixtureBacked { reloadConfiguredRunners() }
        } else {
            errorMessage = report.remediation ?? "Could not pair host \(report.host)."
        }
    }

    func removeRunner(platform: LivePlatform) {
        if let faberPlat = FaberPlatform(rawValue: platform.rawValue),
           let selectedID = machinesDocument.platformConfig(for: faberPlat).selectedMachineId,
           machinesDocument.machine(id: selectedID)?.kind == .lanSSH {
            removeMachine(id: selectedID)
            return
        }
        do {
            var runners: [String: RunnerProfileEntry] = [:]
            if FileManager.default.fileExists(atPath: runnersConfigURL.path),
               let data = try? Data(contentsOf: runnersConfigURL),
               let doc = try? JSONDecoder().decode(RunnerProfilesDocument.self, from: data) {
                runners = doc.runners
            }
            runners.removeValue(forKey: platform.rawValue)
            try RunnerProfileRegistry.saveDocument(RunnerProfilesDocument(runners: runners), to: runnersConfigURL)
            reloadConfiguredRunners()
            statusMessage = "Removed remote runner for \(platform.rawValue.capitalized)."
        } catch {
            errorMessage = Self.formatError(error, platform: FaberPlatform(rawValue: platform.rawValue))
        }
    }

    // MARK: - Tab 4: AI Providers (Optional)

    func reloadAIConfig() {
        aiConfigured = (try? aiService.store.load().providers) ?? []
    }

    func scanLocalAI() async {
        guard !isScanningAI else { return }
        isScanningAI = true
        errorMessage = nil
        defer { isScanningAI = false }
        let service = aiService
        let found = await Task.detached(priority: .userInitiated) {
            service.scanner.scanLocal()
        }.value
        aiDetectedLocal = found
        statusMessage = found.isEmpty
            ? "No local AI servers detected on loopback. AI remains optional."
            : "Detected \(found.count) local AI option\(found.count == 1 ? "" : "s")."
    }

    func useLocalCandidate(_ candidate: AIDiscoveredLocalCandidate) async {
        errorMessage = nil
        let service = aiService
        let model = candidate.models.first
        do {
            let payload = try await Task.detached(priority: .userInitiated) {
                try service.set(
                    id: candidate.id,
                    kind: candidate.kind.rawValue,
                    baseURL: candidate.baseURL,
                    model: model,
                    cliBinary: candidate.cliBinary,
                    allowCloudAI: false
                )
            }.value
            aiConfigured = payload.configured
            statusMessage = "Configured optional local AI provider '\(candidate.id)'."
        } catch {
            errorMessage = Self.formatError(error)
        }
    }

    func saveCloudAIProvider() async {
        guard allowCloudAI else {
            errorMessage = "Enable Cloud AI opt-in before saving a cloud provider."
            return
        }
        let trimmedID = cloudProviderID.trimmingCharacters(in: .whitespacesAndNewlines)
        let keySnapshot = cloudAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // Clear plaintext field immediately before awaiting I/O.
        cloudAPIKey = ""
        let kind = cloudKind
        let baseURL = cloudBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = cloudModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let service = aiService
        do {
            let payload = try await Task.detached(priority: .userInitiated) {
                try service.set(
                    id: trimmedID.isEmpty ? kind.rawValue : trimmedID,
                    kind: kind.rawValue,
                    baseURL: baseURL.isEmpty ? nil : baseURL,
                    model: model.isEmpty ? nil : model,
                    apiKey: keySnapshot.isEmpty ? nil : keySnapshot,
                    allowCloudAI: true
                )
            }.value
            aiConfigured = payload.configured
            statusMessage = "Saved cloud AI provider (API key stored in macOS Keychain)."
        } catch {
            errorMessage = Self.formatError(error)
        }
    }

    func probeAIProvider(id: String) async {
        guard !isProbingAI else { return }
        isProbingAI = true
        errorMessage = nil
        defer { isProbingAI = false }
        let service = aiService
        let cloudOptIn = allowCloudAI
        do {
            let payload = try await Task.detached(priority: .userInitiated) {
                try service.probe(providerID: id, allowCloudAI: cloudOptIn)
            }.value
            aiConfigured = payload.configured
            aiProbeReport = payload.probe
            if let probe = payload.probe {
                statusMessage = probe.capabilities.reachable
                    ? "Probe succeeded for \(id)."
                    : (probe.capabilities.probeNote ?? "Provider unreachable.")
            }
        } catch {
            errorMessage = Self.formatError(error)
        }
    }

    func removeAIProvider(id: String) async {
        let service = aiService
        do {
            let payload = try await Task.detached(priority: .userInitiated) {
                try service.remove(providerID: id)
            }.value
            aiConfigured = payload.configured
            statusMessage = "Removed AI provider '\(id)' and deleted any Keychain key."
        } catch {
            errorMessage = Self.formatError(error)
        }
    }

    func skipAIProviders() {
        var updated = onboardingState ?? OnboardingState(faberVersion: FaberVersion.current)
        updated.setStep(.aiProviders, OnboardingStepState(status: .skippedOptional, reason: "user_skipped"))
        updated.updatedAt = ISO8601DateFormatter().string(from: Date())
        onboardingState = updated
        statusMessage = "Skipped optional AI setup. Core audits and live checks run offline."
        if !isFixtureBacked {
            let saver = saveOnboardingState
            Task.detached(priority: .utility) {
                try? saver(updated)
            }
        }
    }

    // MARK: - Tab 5: Project & Errors

    func inspectProject(at repoPath: String) async {
        guard !isInspectingProject else { return }
        isInspectingProject = true
        errorMessage = nil
        defer { isInspectingProject = false }
        let runner = projectRunner
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try runner(repoPath, false)
            }.value
            projectReport = report
        } catch {
            errorMessage = Self.formatError(error)
        }
    }

    func applyProjectSafeFix(at repoPath: String) async {
        guard !isApplyingProjectFix else { return }
        isApplyingProjectFix = true
        errorMessage = nil
        defer { isApplyingProjectFix = false }
        let runner = projectRunner
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try runner(repoPath, true)
            }.value
            projectReport = report
            statusMessage = report.wroteFile
                ? "Applied safe fixes to faber.yaml (backup created)."
                : "No changes were applied."
            onProjectFixed?()
            await refreshFast(projectDir: repoPath)
        } catch {
            errorMessage = Self.formatError(error)
        }
    }
}
