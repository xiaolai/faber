import FaberProtocol
import Foundation

// MARK: - Detect-Before-Download Models

public enum DetectedArtifactState: String, Codable, Equatable, Hashable, Sendable {
    case ready
    case partial
    case missing
    case incompatible
    case staleCache = "stale_cache"
}

public enum DetectedArtifactKind: String, Codable, Equatable, Hashable, Sendable {
    case host
    case tool
    case cache
    case image
    case vm
    case sdk
    case avd
    case emulator
    case browser
}

public struct DetectedArtifact: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let platform: String
    public let kind: DetectedArtifactKind
    public let state: DetectedArtifactState
    public let version: String?
    public let path: String?
    public let reusable: Bool
    public let estimatedDownloadBytes: UInt64
    public let detail: String
    public let remediation: String?

    public init(
        id: String,
        platform: String,
        kind: DetectedArtifactKind,
        state: DetectedArtifactState,
        version: String? = nil,
        path: String? = nil,
        reusable: Bool,
        estimatedDownloadBytes: UInt64 = 0,
        detail: String,
        remediation: String? = nil
    ) {
        self.id = id
        self.platform = platform
        self.kind = kind
        self.state = state
        self.version = version
        self.path = path
        self.reusable = reusable
        self.estimatedDownloadBytes = estimatedDownloadBytes
        self.detail = detail
        self.remediation = remediation
    }
}

public struct EnvironmentScanReport: Codable, Equatable, Sendable {
    public let hostArch: String
    public let diskFreeBytes: UInt64
    public let memoryCeilingBytes: UInt64
    public let virtualizationSupported: Bool
    public let artifacts: [DetectedArtifact]
    public let readyPlatforms: [String]
    public let partialPlatforms: [String]
    public let missingPlatforms: [String]
    public let totalEstimatedDownloadBytes: UInt64
    public let scannedAt: String

    public init(
        hostArch: String,
        diskFreeBytes: UInt64,
        memoryCeilingBytes: UInt64,
        virtualizationSupported: Bool,
        artifacts: [DetectedArtifact],
        readyPlatforms: [String],
        partialPlatforms: [String],
        missingPlatforms: [String],
        totalEstimatedDownloadBytes: UInt64,
        scannedAt: String
    ) {
        self.hostArch = hostArch
        self.diskFreeBytes = diskFreeBytes
        self.memoryCeilingBytes = memoryCeilingBytes
        self.virtualizationSupported = virtualizationSupported
        self.artifacts = artifacts
        self.readyPlatforms = readyPlatforms
        self.partialPlatforms = partialPlatforms
        self.missingPlatforms = missingPlatforms
        self.totalEstimatedDownloadBytes = totalEstimatedDownloadBytes
        self.scannedAt = scannedAt
    }

    /// Returns `true` when the platform already has a valid reusable local tool/cache/image,
    /// so provisioning must avoid downloading large upstream artifacts.
    public func shouldSkipDownload(for platform: String) -> Bool {
        let key = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return readyPlatforms.contains(key)
    }

    /// Returns the estimated download bytes remaining for a platform (`0` on cache hit).
    public func estimatedDownloadBytes(for platform: String) -> UInt64 {
        let key = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return artifacts
            .filter { $0.platform == key && $0.state != .ready }
            .reduce(0) { $0 + $1.estimatedDownloadBytes }
    }
}

// MARK: - Scanner Configuration (Fully Injectable for Headless Tests)

public struct EnvironmentScannerConfig: Sendable {
    public var executor: any RuntimeCommandExecutor
    public var homeDirectory: URL
    public var vmRoot: URL
    public var downloadsDirectory: URL
    public var applicationsDirectory: URL
    public var playwrightCacheDirectories: [URL]
    public var androidSDKRoot: URL?
    public var androidAVDHome: URL?
    public var wdaAgentPath: String?
    public var availableDiskBytes: @Sendable () -> UInt64
    public var physicalMemoryBytes: @Sendable () -> UInt64
    public var fileExists: @Sendable (String) -> Bool
    public var isExecutable: @Sendable (String) -> Bool
    public var clock: @Sendable () -> String

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        homeDirectory: URL? = nil,
        vmRoot: URL? = nil,
        downloadsDirectory: URL? = nil,
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        playwrightCacheDirectories: [URL]? = nil,
        androidSDKRoot: URL? = nil,
        androidAVDHome: URL? = nil,
        wdaAgentPath: String? = nil,
        availableDiskBytes: (@Sendable () -> UInt64)? = nil,
        physicalMemoryBytes: (@Sendable () -> UInt64)? = nil,
        fileExists: (@Sendable (String) -> Bool)? = nil,
        isExecutable: (@Sendable (String) -> Bool)? = nil,
        clock: (@Sendable () -> String)? = nil
    ) {
        let resolvedHome = (homeDirectory ?? Self.defaultHomeDirectory()).standardizedFileURL
        let resolvedVMRoot = (vmRoot ?? FaberPaths.vmRootDirectory).standardizedFileURL
        let resolvedDownloads = (downloadsDirectory ?? TargetProvisioner.defaultDownloadsDirectory).standardizedFileURL
        self.executor = executor
        self.homeDirectory = resolvedHome
        self.vmRoot = resolvedVMRoot
        self.downloadsDirectory = resolvedDownloads
        self.applicationsDirectory = applicationsDirectory.standardizedFileURL
        self.playwrightCacheDirectories = playwrightCacheDirectories ?? Self.defaultPlaywrightDirs(home: resolvedHome)
        self.androidSDKRoot = androidSDKRoot ?? Self.defaultAndroidSDKRoot(home: resolvedHome)
        self.androidAVDHome = androidAVDHome ?? Self.defaultAndroidAVDHome(home: resolvedHome)
        self.wdaAgentPath = wdaAgentPath ?? Self.nonEmptyEnv("FABER_WDA_AGENT")
        self.availableDiskBytes = availableDiskBytes ?? {
            ResourceGovernor.availableCapacity(at: resolvedVMRoot) ?? 0
        }
        self.physicalMemoryBytes = physicalMemoryBytes ?? { ProcessInfo.processInfo.physicalMemory }
        self.fileExists = fileExists ?? { FileManager.default.fileExists(atPath: $0) }
        self.isExecutable = isExecutable ?? { FileManager.default.isExecutableFile(atPath: $0) }
        self.clock = clock ?? { ISO8601DateFormatter().string(from: Date()) }
    }

    private static func nonEmptyEnv(_ key: String) -> String? {
        guard let raw = ProcessInfo.processInfo.environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private static func defaultHomeDirectory() -> URL {
        if let envHome = nonEmptyEnv("HOME") {
            return URL(fileURLWithPath: envHome, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    private static func defaultPlaywrightDirs(home: URL) -> [URL] {
        var dirs: [URL] = []
        if let env = nonEmptyEnv("PLAYWRIGHT_BROWSERS_PATH"), env != "0" {
            dirs.append(URL(fileURLWithPath: env, isDirectory: true))
        }
        dirs.append(home.appendingPathComponent("Library/Caches/ms-playwright", isDirectory: true))
        dirs.append(home.appendingPathComponent(".cache/ms-playwright", isDirectory: true))
        return dirs
    }

    private static func defaultAndroidSDKRoot(home: URL) -> URL? {
        if let env = nonEmptyEnv("ANDROID_HOME") ?? nonEmptyEnv("ANDROID_SDK_ROOT") {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return home.appendingPathComponent("Library/Android/sdk", isDirectory: true)
    }

    private static func defaultAndroidAVDHome(home: URL) -> URL? {
        if let env = nonEmptyEnv("ANDROID_AVD_HOME") {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return home.appendingPathComponent(".android/avd", isDirectory: true)
    }
}

// MARK: - Unified Read-Only Detect-Before-Download Scanner

/// Read-only environment scanner inspecting already-installed runtimes, SDKs, caches,
/// and VM images on disk across all 7 platforms. Never downloads or mutates disk state.
public struct EnvironmentScanner: Sendable {
    public static let estimatedWebBrowserBytes: UInt64 = 450 * 1_024 * 1_024
    public static let estimatedIOSRuntimeBytes: UInt64 = 7_500 * 1_024 * 1_024
    public static let estimatedMacOSImageBytes: UInt64 = 14_000 * 1_024 * 1_024
    public static let estimatedLinuxImageBytes: UInt64 = 1_200 * 1_024 * 1_024
    public static let estimatedWindowsImageBytes: UInt64 = 5_900 * 1_024 * 1_024
    public static let estimatedAndroidImageBytes: UInt64 = 1_800 * 1_024 * 1_024
    public static let estimatedHarmonyImageBytes: UInt64 = 3_500 * 1_024 * 1_024

    public let config: EnvironmentScannerConfig

    public init(config: EnvironmentScannerConfig = EnvironmentScannerConfig()) {
        self.config = config
    }

    public func scan(platforms: [String]? = nil) -> EnvironmentScanReport {
        let requested = Set(
            (platforms ?? LivePlatform.allCases.map(\.rawValue))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )
        let hostArch: String = {
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x86_64"
            #else
            return "unknown"
            #endif
        }()
        let diskFree = config.availableDiskBytes()
        let memCeiling = ResourceGovernor.memoryCeilingBytes(for: config.physicalMemoryBytes())

        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var artifacts: [DetectedArtifact] = []
            var hvSupported = false
            func add(_ items: [DetectedArtifact]) {
                lock.withLock { artifacts.append(contentsOf: items) }
            }
            func setHV(_ value: Bool) {
                lock.withLock { hvSupported = value }
            }
        }
        let collector = Collector()
        var tasks: [@Sendable () -> Void] = []

        tasks.append {
            let hv = self.scanHypervisor(hostArch: hostArch, diskFree: diskFree, memCeiling: memCeiling)
            collector.setHV(hv.supported)
            collector.add([hv.artifact])
        }
        if requested.contains("web") {
            tasks.append { collector.add(self.scanWeb()) }
        }
        if requested.contains("ios") {
            tasks.append { collector.add(self.scanIOS()) }
        }
        if requested.contains("macos") {
            tasks.append { collector.add(self.scanMacOS()) }
        }
        if requested.contains("linux") {
            tasks.append { collector.add(self.scanLinux()) }
        }
        if requested.contains("windows") {
            tasks.append { collector.add(self.scanWindows()) }
        }
        if requested.contains("android") {
            tasks.append { collector.add(self.scanAndroid()) }
        }
        if requested.contains("harmony") || requested.contains("harmonyos") {
            tasks.append { collector.add(self.scanHarmony()) }
        }

        let scheduledTasks = tasks
        DispatchQueue.concurrentPerform(iterations: scheduledTasks.count) { idx in
            scheduledTasks[idx]()
        }

        let orderedArtifacts = collector.artifacts.sorted {
            if $0.platform != $1.platform { return $0.platform < $1.platform }
            return $0.id < $1.id
        }

        var readyPlatforms: [String] = []
        var partialPlatforms: [String] = []
        var missingPlatforms: [String] = []
        for platform in LivePlatform.allCases.map(\.rawValue) where requested.contains(platform) || (platform == "harmony" && requested.contains("harmonyos")) {
            let items = orderedArtifacts.filter { $0.platform == platform }
            if items.contains(where: { $0.state == .ready && $0.reusable }) && !items.contains(where: { $0.state == .missing || $0.state == .partial || $0.state == .staleCache || $0.state == .incompatible }) {
                readyPlatforms.append(platform)
            } else if items.contains(where: { $0.reusable && ($0.state == .ready || $0.state == .partial) }) {
                partialPlatforms.append(platform)
            } else {
                missingPlatforms.append(platform)
            }
        }
        let totalDownload = orderedArtifacts
            .filter { $0.state != .ready && $0.platform != "host" }
            .reduce(UInt64(0)) { $0 + $1.estimatedDownloadBytes }

        return EnvironmentScanReport(
            hostArch: hostArch,
            diskFreeBytes: diskFree,
            memoryCeilingBytes: memCeiling,
            virtualizationSupported: collector.hvSupported,
            artifacts: orderedArtifacts,
            readyPlatforms: readyPlatforms.sorted(),
            partialPlatforms: partialPlatforms.sorted(),
            missingPlatforms: missingPlatforms.sorted(),
            totalEstimatedDownloadBytes: totalDownload,
            scannedAt: config.clock()
        )
    }

    // MARK: - Host

    private func scanHypervisor(hostArch: String, diskFree: UInt64, memCeiling: UInt64) -> (supported: Bool, artifact: DetectedArtifact) {
        let probe = runCommand("sysctl", ["-n", "kern.hv_support"])
        let hv = probe.exitCode == 0 && probe.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
        let artifact = DetectedArtifact(
            id: "host.hypervisor",
            platform: "host",
            kind: .host,
            state: hv ? .ready : .incompatible,
            version: "\(hostArch), hv=\(hv ? 1 : 0)",
            path: hv ? "/System/Library/Frameworks/Virtualization.framework" : nil,
            reusable: hv,
            detail: hv
                ? "Apple Virtualization.framework supported (\(hostArch), \(diskFree / (1 << 30)) GiB free, \(memCeiling / (1 << 30)) GiB VM RAM ceiling)."
                : "Hardware virtualization not reported by kern.hv_support.",
            remediation: hv ? nil : "Run isolated VMs on a paired LAN runner or Apple Silicon host."
        )
        return (hv, artifact)
    }

    // MARK: - Web (Node + Cached Playwright Browsers)

    private func scanWeb() -> [DetectedArtifact] {
        var items: [DetectedArtifact] = []
        let nodeProbe = runWhich("node", versionArgs: ["--version"])
        items.append(DetectedArtifact(
            id: "web.node",
            platform: "web",
            kind: .tool,
            state: nodeProbe.found ? .ready : .missing,
            version: nodeProbe.version,
            path: nodeProbe.path,
            reusable: nodeProbe.found,
            estimatedDownloadBytes: nodeProbe.found ? 0 : 80 * 1_024 * 1_024,
            detail: nodeProbe.found ? "Node runtime detected." : "Node runtime not found on PATH.",
            remediation: nodeProbe.found ? nil : "Install Node.js to enable Playwright web capture."
        ))

        let cached = TargetProvisioner.detectCachedPlaywrightBrowsers(searchDirectories: config.playwrightCacheDirectories)
        if cached.chromium && cached.webkit {
            items.append(DetectedArtifact(
                id: "web.playwright_cache",
                platform: "web",
                kind: .browser,
                state: .ready,
                path: cached.matchedDirectory,
                reusable: true,
                estimatedDownloadBytes: 0,
                detail: "Cached Playwright Chromium and WebKit detected; skipping browser download."
            ))
        } else if cached.chromium || cached.webkit {
            let foundName = cached.chromium ? "Chromium" : "WebKit"
            let missingName = cached.chromium ? "WebKit" : "Chromium"
            items.append(DetectedArtifact(
                id: "web.playwright_cache",
                platform: "web",
                kind: .browser,
                state: .partial,
                path: cached.matchedDirectory,
                reusable: true,
                estimatedDownloadBytes: Self.estimatedWebBrowserBytes / 2,
                detail: "Cached Playwright \(foundName) detected; \(missingName) missing.",
                remediation: "Run '\(FaberRemediation.command(for: .web))' to install missing \(missingName)."
            ))
        } else {
            items.append(DetectedArtifact(
                id: "web.playwright_cache",
                platform: "web",
                kind: .browser,
                state: .missing,
                reusable: false,
                estimatedDownloadBytes: Self.estimatedWebBrowserBytes,
                detail: "No cached Playwright Chromium or WebKit browsers found.",
                remediation: "Run '\(FaberRemediation.command(for: .web))'."
            ))
        }
        return items
    }

    // MARK: - iOS (Xcode / CoreSimulator / WDA)

    private func scanIOS() -> [DetectedArtifact] {
        var items: [DetectedArtifact] = []
        let xcodeOut = runCommand("xcode-select", ["-p"])
        let xcodePath = xcodeOut.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasXcode = xcodeOut.exitCode == 0 && !xcodePath.isEmpty
        items.append(DetectedArtifact(
            id: "ios.xcode",
            platform: "ios",
            kind: .tool,
            state: hasXcode ? .ready : .missing,
            path: hasXcode ? xcodePath : nil,
            reusable: hasXcode,
            detail: hasXcode ? "Xcode command-line tools configured." : "Xcode developer directory not configured.",
            remediation: hasXcode ? nil : "Install Xcode and run 'xcode-select --switch'."
        ))

        let simOut = runCommand("xcrun", ["simctl", "list", "-j"])
        if simOut.exitCode == 0,
           let obj = (try? JSONSerialization.jsonObject(with: simOut.stdout)) as? [String: Any] {
            let runtimes = (obj["runtimes"] as? [[String: Any]] ?? []).filter {
                let isAvailable = ($0["isAvailable"] as? Bool) ?? true
                let ident = ($0["identifier"] as? String ?? "").lowercased()
                return isAvailable && ident.contains("ios")
            }
            let devicesMap = obj["devices"] as? [String: [[String: Any]]] ?? [:]
            let iosDevices = devicesMap.filter { $0.key.lowercased().contains("ios") }
                .values.flatMap { $0 }
                .filter { ($0["isAvailable"] as? Bool) ?? true }
            let latestVersion = runtimes.compactMap { $0["version"] as? String }.sorted().last
            if !runtimes.isEmpty && !iosDevices.isEmpty {
                items.append(DetectedArtifact(
                    id: "ios.simulator_runtime",
                    platform: "ios",
                    kind: .sdk,
                    state: .ready,
                    version: latestVersion,
                    reusable: true,
                    estimatedDownloadBytes: 0,
                    detail: "Found \(runtimes.count) iOS runtime(s) and \(iosDevices.count) available simulator device(s)."
                ))
            } else {
                items.append(DetectedArtifact(
                    id: "ios.simulator_runtime",
                    platform: "ios",
                    kind: .sdk,
                    state: .missing,
                    reusable: false,
                    estimatedDownloadBytes: Self.estimatedIOSRuntimeBytes,
                    detail: "No available iOS CoreSimulator runtime and device pair found.",
                    remediation: "Run '\(FaberRemediation.command(for: .ios))'."
                ))
            }
        } else {
            items.append(DetectedArtifact(
                id: "ios.simulator_runtime",
                platform: "ios",
                kind: .sdk,
                state: .missing,
                reusable: false,
                estimatedDownloadBytes: Self.estimatedIOSRuntimeBytes,
                detail: "CoreSimulator inventory unavailable via xcrun simctl.",
                remediation: "Run '\(FaberRemediation.command(for: .ios))'."
            ))
        }

        if let wda = config.wdaAgentPath, config.fileExists(wda) {
            items.append(DetectedArtifact(
                id: "ios.wda_agent",
                platform: "ios",
                kind: .cache,
                state: .ready,
                path: wda,
                reusable: true,
                detail: "Existing WebDriverAgent bundle detected."
            ))
        }
        return items
    }

    // MARK: - macOS (Tart VMs & Cached Base Images)

    private func scanMacOS() -> [DetectedArtifact] {
        var items: [DetectedArtifact] = []
        let tartProbe = runWhich("tart", versionArgs: ["--version"])
        items.append(DetectedArtifact(
            id: "macos.tart",
            platform: "macos",
            kind: .tool,
            state: tartProbe.found ? .ready : .missing,
            version: tartProbe.version,
            path: tartProbe.path,
            reusable: tartProbe.found,
            estimatedDownloadBytes: tartProbe.found ? 0 : 25 * 1_024 * 1_024,
            detail: tartProbe.found ? "Tart CLI detected." : "Tart CLI not installed.",
            remediation: tartProbe.found ? nil : "Install Tart ('brew install cirruslabs/cli/tart')."
        ))

        let listOut = tartProbe.found ? runCommand("tart", ["list", "--format", "json"]) : RuntimeCommandOutput(exitCode: 127)
        let tartVMs = Self.parseJSONArrayNames(from: listOut.stdout, keys: ["Name", "name"])
        let vmDir = config.vmRoot.appendingPathComponent("macos", isDirectory: true)
        let tartHomeDir = config.homeDirectory.appendingPathComponent(".tart/vms", isDirectory: true)
        let hasLocalStaged = Self.directoryHasEntries(vmDir) || Self.directoryHasEntries(tartHomeDir)

        if let match = tartVMs.first(where: { $0 == MacOSLiveAdapter.defaultVMName }) ?? tartVMs.first {
            items.append(DetectedArtifact(
                id: "macos.vm_image",
                platform: "macos",
                kind: .vm,
                state: .ready,
                version: match,
                path: tartHomeDir.appendingPathComponent(match).path,
                reusable: true,
                estimatedDownloadBytes: 0,
                detail: "Existing Tart VM '\(match)' detected; skipping base image download."
            ))
        } else if hasLocalStaged {
            items.append(DetectedArtifact(
                id: "macos.vm_image",
                platform: "macos",
                kind: .cache,
                state: .partial,
                path: Self.directoryHasEntries(vmDir) ? vmDir.path : tartHomeDir.path,
                reusable: true,
                estimatedDownloadBytes: 0,
                detail: "Staged macOS VM artifacts found on disk."
            ))
        } else {
            items.append(DetectedArtifact(
                id: "macos.vm_image",
                platform: "macos",
                kind: .image,
                state: .missing,
                reusable: false,
                estimatedDownloadBytes: Self.estimatedMacOSImageBytes,
                detail: "No local Tart macOS VM or cached OCI base image found.",
                remediation: "Run '\(FaberRemediation.command(for: .macos))'."
            ))
        }
        return items
    }

    // MARK: - Linux (Lima Instances & Templates)

    private func scanLinux() -> [DetectedArtifact] {
        var items: [DetectedArtifact] = []
        let limaProbe = runWhich("limactl", versionArgs: ["--version"])
        items.append(DetectedArtifact(
            id: "linux.limactl",
            platform: "linux",
            kind: .tool,
            state: limaProbe.found ? .ready : .missing,
            version: limaProbe.version,
            path: limaProbe.path,
            reusable: limaProbe.found,
            estimatedDownloadBytes: limaProbe.found ? 0 : 40 * 1_024 * 1_024,
            detail: limaProbe.found ? "limactl detected." : "limactl not installed.",
            remediation: limaProbe.found ? nil : "Install Lima ('brew install lima')."
        ))

        let listOut = limaProbe.found ? runCommand("limactl", ["list", "--json"]) : RuntimeCommandOutput(exitCode: 127)
        let instances = Self.parseJSONOrNDJSONNames(from: listOut.stdout, keys: ["name"])
        let limaHome = config.homeDirectory.appendingPathComponent(".lima", isDirectory: true)
        let stagedDir = config.vmRoot.appendingPathComponent("linux", isDirectory: true)

        if let match = instances.first(where: { $0.hasPrefix("faber-linux") }) ?? instances.first {
            items.append(DetectedArtifact(
                id: "linux.lima_instance",
                platform: "linux",
                kind: .vm,
                state: .ready,
                version: match,
                path: limaHome.appendingPathComponent(match).path,
                reusable: true,
                estimatedDownloadBytes: 0,
                detail: "Existing Lima instance '\(match)' detected; skipping cloud image download."
            ))
        } else if Self.directoryHasEntries(stagedDir) {
            items.append(DetectedArtifact(
                id: "linux.lima_instance",
                platform: "linux",
                kind: .cache,
                state: .partial,
                path: stagedDir.path,
                reusable: true,
                estimatedDownloadBytes: Self.estimatedLinuxImageBytes,
                detail: "Staged Lima template found; VM instance has not been created yet.",
                remediation: "Run '\(FaberRemediation.command(for: .linux))'."
            ))
        } else {
            items.append(DetectedArtifact(
                id: "linux.lima_instance",
                platform: "linux",
                kind: .image,
                state: .missing,
                reusable: false,
                estimatedDownloadBytes: Self.estimatedLinuxImageBytes,
                detail: "No local Lima Linux VM instance found.",
                remediation: "Run '\(FaberRemediation.command(for: .linux))'."
            ))
        }
        return items
    }

    // MARK: - Windows (QEMU / UTM / Golden QCOW2 / Downloads ISO/ESD)

    private func scanWindows() -> [DetectedArtifact] {
        var items: [DetectedArtifact] = []
        let qemuProbe = runWhich("qemu-system-aarch64", versionArgs: ["--version"])
        items.append(DetectedArtifact(
            id: "windows.qemu",
            platform: "windows",
            kind: .tool,
            state: qemuProbe.found ? .ready : .missing,
            version: qemuProbe.version,
            path: qemuProbe.path,
            reusable: qemuProbe.found,
            estimatedDownloadBytes: qemuProbe.found ? 0 : 120 * 1_024 * 1_024,
            detail: qemuProbe.found ? "qemu-system-aarch64 detected." : "qemu-system-aarch64 not installed.",
            remediation: qemuProbe.found ? nil : "Install QEMU ('brew install qemu')."
        ))

        let windowsVMDir = config.vmRoot.appendingPathComponent("windows", isDirectory: true)
        let utmDir = config.homeDirectory.appendingPathComponent("Library/Containers/com.utmapp.UTM/Data/Documents", isDirectory: true)
        let localGoldens = Self.findMatchingImages(in: windowsVMDir, suffixes: [".qcow2.zst", ".qcow2"])
        let downloadImages = Self.findMatchingImages(in: config.downloadsDirectory, suffixes: [".qcow2.zst", ".iso", ".esd"])
        let utmBundles = Self.findMatchingImages(in: utmDir, suffixes: [".utm"], allowDirectories: true)

        if let golden = localGoldens.first {
            let hasSidecar = config.fileExists(golden.path + ".sha256")
            items.append(DetectedArtifact(
                id: "windows.image",
                platform: "windows",
                kind: .image,
                state: (golden.lastPathComponent.lowercased().hasSuffix(".qcow2") || hasSidecar) ? .ready : .staleCache,
                path: golden.path,
                reusable: golden.lastPathComponent.lowercased().hasSuffix(".qcow2") || hasSidecar,
                estimatedDownloadBytes: 0,
                detail: hasSidecar || golden.lastPathComponent.lowercased().hasSuffix(".qcow2")
                    ? "Cached Windows ARM64 image '\(golden.lastPathComponent)' detected; skipping download."
                    : "Cached golden image '\(golden.lastPathComponent)' is missing its .sha256 sidecar.",
                remediation: hasSidecar || golden.lastPathComponent.lowercased().hasSuffix(".qcow2")
                    ? nil
                    : "Add '\(golden.lastPathComponent).sha256' before reusing this golden image."
            ))
        } else if let dl = downloadImages.first {
            items.append(DetectedArtifact(
                id: "windows.image",
                platform: "windows",
                kind: .cache,
                state: .ready,
                path: dl.path,
                reusable: true,
                estimatedDownloadBytes: 0,
                detail: "Reusable ARM64 Windows installer/image '\(dl.lastPathComponent)' found in Downloads."
            ))
        } else if let utm = utmBundles.first {
            items.append(DetectedArtifact(
                id: "windows.image",
                platform: "windows",
                kind: .vm,
                state: .partial,
                path: utm.path,
                reusable: true,
                estimatedDownloadBytes: 0,
                detail: "Existing UTM bundle '\(utm.lastPathComponent)' found; verify ARM64 before import.",
                remediation: "Import with 'faber target import windows \"\(utm.path)\"'."
            ))
        } else {
            items.append(DetectedArtifact(
                id: "windows.image",
                platform: "windows",
                kind: .image,
                state: .missing,
                reusable: false,
                estimatedDownloadBytes: Self.estimatedWindowsImageBytes,
                detail: "No local Windows 11 ARM64 golden image, ISO, ESD, or UTM bundle found.",
                remediation: "Run '\(FaberRemediation.command(for: .windows))'."
            ))
        }
        return items
    }

    // MARK: - Android (SDK / adb / AVDs / System Images)

    private func scanAndroid() -> [DetectedArtifact] {
        var items: [DetectedArtifact] = []
        let sdkRoot = config.androidSDKRoot
        let sdkExists = sdkRoot.map { config.fileExists($0.path) } ?? false
        let adbCandidate = sdkRoot?.appendingPathComponent("platform-tools/adb").path
        let adbFound: (found: Bool, path: String?, version: String?) = {
            if let adbCandidate, config.isExecutable(adbCandidate) {
                let ver = runCommand(adbCandidate, ["version"])
                let first = ver.stdoutString.split(whereSeparator: \.isNewline).first.map(String.init)
                return (true, adbCandidate, first)
            }
            return runWhich("adb", versionArgs: ["version"])
        }()

        items.append(DetectedArtifact(
            id: "android.adb",
            platform: "android",
            kind: .sdk,
            state: adbFound.found ? .ready : .missing,
            version: adbFound.version,
            path: adbFound.path ?? (sdkExists ? sdkRoot?.path : nil),
            reusable: adbFound.found,
            estimatedDownloadBytes: adbFound.found ? 0 : 180 * 1_024 * 1_024,
            detail: adbFound.found ? "Android platform-tools (adb) detected." : "Android SDK/adb not found.",
            remediation: adbFound.found ? nil : "Run '\(FaberRemediation.command(for: .android))'."
        ))

        let emulatorBin = sdkRoot?.appendingPathComponent("emulator/emulator").path
        var avds: [String] = []
        if let emulatorBin, config.isExecutable(emulatorBin) {
            let out = runCommand(emulatorBin, ["-list-avds"])
            if out.exitCode == 0 {
                avds = out.stdoutString
                    .split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        }
        if avds.isEmpty, let avdHome = config.androidAVDHome {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: avdHome.path)) ?? []
            avds = entries
                .filter { $0.hasSuffix(".ini") }
                .map { String($0.dropLast(4)) }
                .sorted()
        }

        if !avds.isEmpty {
            items.append(DetectedArtifact(
                id: "android.avd",
                platform: "android",
                kind: .avd,
                state: .ready,
                version: avds.joined(separator: ", "),
                path: config.androidAVDHome?.path,
                reusable: true,
                estimatedDownloadBytes: 0,
                detail: "Found \(avds.count) reusable Android AVD(s); skipping system-image download."
            ))
        } else {
            items.append(DetectedArtifact(
                id: "android.avd",
                platform: "android",
                kind: .avd,
                state: .missing,
                reusable: false,
                estimatedDownloadBytes: Self.estimatedAndroidImageBytes,
                detail: "No Android AVD found.",
                remediation: "Run '\(FaberRemediation.command(for: .android))'."
            ))
        }
        return items
    }

    // MARK: - HarmonyOS (DevEco Studio / hdc / Verified Downloads)

    private func scanHarmony() -> [DetectedArtifact] {
        var items: [DetectedArtifact] = []
        let devEcoURL = config.applicationsDirectory.appendingPathComponent("DevEco-Studio.app", isDirectory: true)
        let hasDevEco = config.fileExists(devEcoURL.path)
        items.append(DetectedArtifact(
            id: "harmony.deveco",
            platform: "harmony",
            kind: .sdk,
            state: hasDevEco ? .ready : .missing,
            path: hasDevEco ? devEcoURL.path : nil,
            reusable: hasDevEco,
            detail: hasDevEco ? "DevEco Studio installation detected." : "DevEco Studio not installed in /Applications.",
            remediation: hasDevEco ? nil : "Run '\(FaberRemediation.command(for: .harmony))'."
        ))

        let hdcProbe = runWhich("hdc", versionArgs: ["version"])
        let downloads = HarmonyDownloads.scan(config.downloadsDirectory)
        if hdcProbe.found {
            items.append(DetectedArtifact(
                id: "harmony.hdc",
                platform: "harmony",
                kind: .emulator,
                state: .ready,
                version: hdcProbe.version,
                path: hdcProbe.path,
                reusable: true,
                estimatedDownloadBytes: 0,
                detail: "HarmonyOS hdc tool detected."
            ))
        } else if let archive = downloads.first {
            let hasSum = HarmonyDownloads.hasChecksum(archive)
            items.append(DetectedArtifact(
                id: "harmony.download_cache",
                platform: "harmony",
                kind: .cache,
                state: hasSum ? .partial : .staleCache,
                path: archive.path,
                reusable: hasSum,
                estimatedDownloadBytes: 0,
                detail: hasSum
                    ? "Verified HarmonyOS download '\(archive.lastPathComponent)' found with .sha256 sidecar."
                    : "HarmonyOS download '\(archive.lastPathComponent)' is missing its .sha256 sidecar.",
                remediation: hasSum ? "Run '\(FaberRemediation.command(for: .harmony))'." : "Place the published .sha256 sidecar alongside '\(archive.lastPathComponent)'."
            ))
        } else {
            items.append(DetectedArtifact(
                id: "harmony.hdc",
                platform: "harmony",
                kind: .emulator,
                state: .missing,
                reusable: false,
                estimatedDownloadBytes: Self.estimatedHarmonyImageBytes,
                detail: "No HarmonyOS hdc CLI or verified Downloads archive found.",
                remediation: "Run '\(FaberRemediation.command(for: .harmony))'."
            ))
        }
        return items
    }

    // MARK: - Helpers

    private func runCommand(_ executable: String, _ arguments: [String]) -> RuntimeCommandOutput {
        (try? config.executor.execute(RuntimeCommandSpec(executable: executable, arguments: arguments)))
            ?? RuntimeCommandOutput(exitCode: 127)
    }

    private func runWhich(_ tool: String, versionArgs: [String]) -> (found: Bool, path: String?, version: String?) {
        let whichOut = runCommand("which", [tool])
        let path = whichOut.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard whichOut.exitCode == 0, !path.isEmpty else {
            return (false, nil, nil)
        }
        let verOut = runCommand(path, versionArgs)
        let raw = verOut.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = verOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = (raw.isEmpty ? fallback : raw).split(whereSeparator: \.isNewline).first.map(String.init)
        return (true, path, first)
    }

    private static func directoryHasEntries(_ url: URL) -> Bool {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
            return false
        }
        return items.contains { !$0.hasPrefix(".") }
    }

    private static func findMatchingImages(in dir: URL, suffixes: [String], allowDirectories: Bool = false) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items.filter { url in
            let lower = url.lastPathComponent.lowercased()
            guard suffixes.contains(where: { lower.hasSuffix($0) }) else { return false }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]),
                  values.isSymbolicLink != true else {
                return false
            }
            let typeOk = allowDirectories ? (values.isDirectory == true) : (values.isRegularFile == true)
            guard typeOk else { return false }
            if suffixes.contains(".utm") && lower.hasSuffix(".utm") { return true }
            return lower.contains("arm64") || lower.contains("aarch64") || lower.contains("win11") || lower.contains("faber-windows")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func parseJSONArrayNames(from data: Data, keys: [String]) -> [String] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return obj.compactMap { entry in
            keys.lazy.compactMap { entry[$0] as? String }.first
        }.filter { !$0.isEmpty }
    }

    private static func parseJSONOrNDJSONNames(from data: Data, keys: [String]) -> [String] {
        if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return arr.compactMap { entry in keys.lazy.compactMap { entry[$0] as? String }.first }
        }
        let text = String(decoding: data, as: UTF8.self)
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                return nil
            }
            return keys.lazy.compactMap { obj[$0] as? String }.first
        }.filter { !$0.isEmpty }
    }
}
