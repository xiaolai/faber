import FaberRust
import CryptoKit
import Darwin
import FaberProtocol
import Foundation

// TargetProvisionStep and TargetProvisionReceipt live in FaberProtocol so sandboxed FaberApp can share them.

/// Zero-friction `faber target provision|import` for managed targets.
///
/// Windows acquisition order is local golden, Downloads, LAN `runners.json`, then the official
/// Microsoft catalog. Untrusted hosts are rejected.
public struct TargetProvisioner: Sendable {
    public static let baselineHeadroomBytes: Int64 = 16 * 1_024 * 1_024 * 1_024
    public static let heavyCloneBytes: Int64 = 10 * 1_024 * 1_024 * 1_024
    public static let wave2Platforms: Set<String> = ["web", "linux", "macos", "windows"]
    public static let mobilePlatforms: Set<String> = ["ios", "android", "harmony"]

    public var mobile = MobileProvisionOptions()
    public var executor: any RuntimeCommandExecutor
    public var vmRoot: URL
    public var sourceRoot: URL?
    public var downloadsDirectory: URL
    public var runnersConfigURL: URL
    public var machinesConfigURL: URL?
    public var availableBytes: @Sendable () -> Int64
    public var clock: @Sendable () -> String
    public var windowsISOResolver: WindowsISOResolver
    public var resolveOfficialISO: (@Sendable () throws -> WindowsISOResolution)?
    public var loadESDCatalog: (@Sendable () throws -> String)?
    public var playwrightCacheDirectories: [URL]?
    public var governor: ResourceGovernor?
    public var reservationCoordinator: (any VMReservationCoordinator)?

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        vmRoot: URL? = nil,
        sourceRoot: URL? = nil,
        downloadsDirectory: URL? = nil,
        runnersConfigURL: URL? = nil,
        machinesConfigURL: URL? = nil,
        availableBytes: (@Sendable () -> Int64)? = nil,
        clock: (@Sendable () -> String)? = nil,
        windowsISOResolver: WindowsISOResolver = WindowsISOResolver(),
        playwrightCacheDirectories: [URL]? = nil,
        governor: ResourceGovernor? = nil,
        reservationCoordinator: (any VMReservationCoordinator)? = nil
    ) {
        self.executor = executor
        let selectedRoot = (vmRoot ?? LocalVMManager.defaultVMRootDirectory).standardizedFileURL
        self.vmRoot = selectedRoot
        self.sourceRoot = sourceRoot ?? Self.discoverSourceRoot()
        self.downloadsDirectory = (downloadsDirectory ?? Self.defaultDownloadsDirectory).standardizedFileURL
        self.runnersConfigURL = runnersConfigURL ?? RunnerProfileRegistry.defaultConfigURL
        self.machinesConfigURL = machinesConfigURL?.standardizedFileURL
        self.availableBytes = availableBytes ?? {
            Int64(clamping: ResourceGovernor.availableCapacity(at: selectedRoot) ?? 0)
        }
        self.clock = clock ?? {
            ISO8601DateFormatter().string(from: Date())
        }
        self.windowsISOResolver = windowsISOResolver
        self.resolveOfficialISO = nil
        self.loadESDCatalog = nil
        self.playwrightCacheDirectories = playwrightCacheDirectories
        self.governor = governor
        self.reservationCoordinator = reservationCoordinator
    }

    public static func requiredHeadroomBytes(platform: String, activeHeavyClones: Int) -> Int64 {
        let target = faber_provision_target_v1(platform)
        return faber_provision_headroom_v1((2...4).contains(target), activeHeavyClones, baselineHeadroomBytes, heavyCloneBytes)
    }

    public static var defaultDownloadsDirectory: URL {
        if let env = ProcessInfo.processInfo.environment["FABER_DOWNLOADS_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return URL(fileURLWithPath: env).standardizedFileURL
        }
        return FaberEnvironment.userDownloadsDirectory
    }

    public static func discoverSourceRoot(
        startingAt cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FaberEnvironment.systemHomeDirectory,
        profile: FaberRuntimeProfile = FaberRuntimeProfile.current,
        bundleResourceURL: URL? = Bundle.main.resourceURL,
        executableURL: URL? = Bundle.main.executableURL
    ) -> URL? {
        func isValidSourceRoot(_ root: URL) -> Bool {
            let fm = FileManager.default
            return fm.fileExists(atPath: root.appendingPathComponent("stacks/web/pins.lock.json").path)
                || fm.fileExists(atPath: root.appendingPathComponent("stacks/windows/Autounattend.xml").path)
        }

        // 1. Explicit FABER_SOURCE_ROOT env var (if valid)
        if let env = environment["FABER_SOURCE_ROOT"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            let candidate = URL(fileURLWithPath: env).standardizedFileURL
            if isValidSourceRoot(candidate) { return candidate }
        }

        // 2. CWD / parent walk (dev checkouts)
        var url = cwd.standardizedFileURL
        for _ in 0..<8 {
            if isValidSourceRoot(url) { return url }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }

        // 3. Profile share dir (~/.local/share/faber or ~/.local/share/faber-dev)
        let shareRoot = homeDirectory
            .appendingPathComponent(".local/share/\(profile.shareDirName)", isDirectory: true)
            .standardizedFileURL
        if isValidSourceRoot(shareRoot) { return shareRoot }

        // 4. Bundled app Resources (Bundle.main.resourceURL / executable ../Resources)
        if let resourceRoot = bundleResourceURL?.standardizedFileURL, isValidSourceRoot(resourceRoot) {
            return resourceRoot
        }
        if let exe = executableURL?.resolvingSymlinksInPath() {
            let exeResources = exe
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources", isDirectory: true)
                .standardizedFileURL
            if isValidSourceRoot(exeResources) { return exeResources }
        }

        return nil
    }

    public static func liveAvailableBytes(at url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey]
        if let values = try? url.resourceValues(forKeys: keys),
           let capacity = values.volumeAvailableCapacityForImportantUsage {
            return Int64(capacity)
        }
        return 0
    }

    public func provision(
        platform rawPlatform: String,
        name: String? = nil,
        channel: String = "stable",
        fromLan: String? = nil,
        execute: Bool = false,
        activeHeavyClones: Int = 0
    ) -> TargetProvisionReceipt {
        let platform = rawPlatform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawName = name ?? defaultName(platform)
        let resolvedName: String
        do {
            resolvedName = try platform == "linux"
                ? LinuxDesktopTemplate.validatedName(rawName)
                : RuntimeInputSanitizer.validateDeviceIdentifier(rawName)
        } catch {
            return make(
                status: "usage", platform: platform, name: rawName, channel: channel, source: "none",
                steps: [], remediation: "Invalid --name '\(rawName)' for this profile.", exitCode: 2
            )
        }
        let route = platform.utf8.contains(0) ? 0 : faber_provision_target_v1(platform)
        guard route != 0 else {
            return make(
                status: "usage", platform: platform, name: resolvedName, channel: channel, source: "none",
                steps: [],
                remediation: "Usage: faber target provision web|linux|macos|windows|ios|android|harmony",
                exitCode: 2
            )
        }
        if let blocked = headroomReceipt(platform: platform, name: resolvedName, channel: channel, activeHeavyClones: activeHeavyClones) {
            return blocked
        }
        if route >= 5, let target = LivePlatform(rawValue: platform) {
            return MobileProvisioning(self, target, resolvedName, channel, execute: execute, fromLAN: fromLan).run()
        }
        switch route {
        case 1:
            return provisionWeb(name: resolvedName, channel: channel, execute: execute)
        case 2:
            return provisionLinux(name: resolvedName, channel: channel, execute: execute)
        case 3:
            return provisionMacOS(name: resolvedName, channel: channel, execute: execute)
        default:
            return provisionWindows(name: resolvedName, channel: channel, fromLan: fromLan, execute: execute, importURL: nil)
        }
    }

    public func importImage(
        platform rawPlatform: String,
        path: String,
        name: String? = nil,
        execute: Bool = false,
        activeHeavyClones: Int = 0
    ) -> TargetProvisionReceipt {
        let platform = rawPlatform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedName = (try? name.map(RuntimeInputSanitizer.validateDeviceIdentifier)) ?? defaultName(platform)
        if let name, (try? RuntimeInputSanitizer.validateDeviceIdentifier(name)) == nil {
            return make(status: "usage", platform: platform, name: name, channel: "stable", source: "import",
                        steps: [], remediation: "Invalid --name.", exitCode: 2)
        }
        if faber_provision_target_v1(platform) >= 5, let target = LivePlatform(rawValue: platform) {
            if let blocked = headroomReceipt(platform: platform, name: resolvedName, channel: "stable", activeHeavyClones: activeHeavyClones) {
                return blocked
            }
            return MobileProvisioning(self, target, resolvedName, "stable", execute: execute, path: path).run()
        }
        guard platform == "windows" else {
            return make(
                status: "usage", platform: platform, name: resolvedName, channel: "stable", source: "import",
                steps: [], remediation: "Usage: faber target import windows|ios|android|harmony <path>", exitCode: 2
            )
        }
        if let blocked = headroomReceipt(platform: "windows", name: resolvedName, channel: "stable", activeHeavyClones: activeHeavyClones) {
            return blocked
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        switch validateImport(url) {
        case .failure(let receipt):
            return receipt.replacing(name: resolvedName, checkedAt: clock())
        case .success(let pick):
            return finishWindows(pick: pick, name: resolvedName, channel: "stable", execute: execute, imported: true)
        }
    }

    // MARK: - Platforms

    /// Detects cached Playwright browser installations under `PLAYWRIGHT_BROWSERS_PATH`,
    /// `~/Library/Caches/ms-playwright`, and `~/.cache/ms-playwright`.
    public static func detectCachedPlaywrightBrowsers(
        searchDirectories: [URL]? = nil
    ) -> (chromium: Bool, webkit: Bool, matchedDirectory: String?) {
        let fm = FileManager.default
        let home = FaberEnvironment.systemHomeDirectory
        let bases: [URL] = searchDirectories ?? {
            var list: [URL] = []
            if let env = ProcessInfo.processInfo.environment["PLAYWRIGHT_BROWSERS_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !env.isEmpty, env != "0" {
                list.append(URL(fileURLWithPath: env, isDirectory: true))
            }
            list.append(home.appendingPathComponent("Library/Caches/ms-playwright", isDirectory: true))
            list.append(home.appendingPathComponent(".cache/ms-playwright", isDirectory: true))
            return list
        }()

        var hasChromium = false
        var hasWebKit = false
        var matched: String?
        for base in bases {
            guard let items = try? fm.contentsOfDirectory(atPath: base.path) else { continue }
            for name in items {
                if name.hasPrefix("chromium-") || name.hasPrefix("chromium_headless_shell-") {
                    hasChromium = true
                    matched = matched ?? base.path
                } else if name.hasPrefix("webkit-") {
                    hasWebKit = true
                    matched = matched ?? base.path
                }
            }
        }
        return (hasChromium, hasWebKit, matched)
    }

    private func provisionWeb(name: String, channel: String, execute: Bool) -> TargetProvisionReceipt {
        guard let root = sourceRoot else {
            return make(status: "infra", platform: "web", name: name, channel: channel, source: "pins", steps: [],
                        remediation: "Cannot find stacks/web/pins.lock.json. Set FABER_SOURCE_ROOT.", exitCode: 3)
        }
        let pinURL = root.appendingPathComponent("stacks/web/pins.lock.json")
        guard let data = try? Data(contentsOf: pinURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pins = json["runtimePins"] as? [String: String],
              let playwright = pins["playwright"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !playwright.isEmpty else {
            return make(status: "infra", platform: "web", name: name, channel: channel, source: "pins", steps: [],
                        remediation: "stacks/web/pins.lock.json has no runtimePins.playwright.", exitCode: 3)
        }
        let version = playwright.hasPrefix("v") ? String(playwright.dropFirst()) : playwright
        let cached = Self.detectCachedPlaywrightBrowsers(searchDirectories: playwrightCacheDirectories)
        var missing: [String] = []
        if !cached.chromium { missing.append("chromium") }
        if !cached.webkit { missing.append("webkit") }
        if missing.isEmpty {
            let step = TargetProvisionStep(
                id: "playwright-cache-hit",
                detail: "Reusing cached Playwright Chromium and WebKit from \(cached.matchedDirectory ?? "ms-playwright").",
                command: nil,
                state: execute ? "done" : "planned"
            )
            return make(
                status: execute ? "provisioned" : "planned",
                platform: "web", name: name, channel: channel, source: "cache", steps: [step],
                artifact: "playwright@\(version)", remediation: nil,
                exitCode: 0
            )
        }
        let spec = RuntimeCommandSpec(
            executable: "npx",
            arguments: ["--yes", "playwright@\(version)", "install"] + missing
        )
        var steps: [TargetProvisionStep] = []
        if cached.chromium || cached.webkit {
            steps.append(TargetProvisionStep(
                id: "playwright-cache-hit",
                detail: "Reusing cached \(cached.chromium ? "Chromium" : "WebKit") from \(cached.matchedDirectory ?? "ms-playwright").",
                command: nil,
                state: "done"
            ))
        }
        let ok = perform(spec, id: "playwright-install", detail: "Install pinned Playwright \(missing.joined(separator: ", ")) \(version).", steps: &steps, execute: execute)
        return make(
            status: ok ? (execute ? "provisioned" : "planned") : "failed",
            platform: "web", name: name, channel: channel, source: "pins", steps: steps,
            artifact: "playwright@\(version)", remediation: ok ? nil : "Playwright install failed.",
            exitCode: ok ? 0 : 1
        )
    }

    private struct LimaListedGuest: Decodable {
        let name: String
        let status: String
        let vmType: String?
        let memory: UInt64?
    }

    private enum LimaInventoryLookup {
        case found(LimaListedGuest)
        case absent
        case failed(String)
    }

    private func lookupLimaGuest(name: String) -> LimaInventoryLookup {
        let spec = RuntimeCommandSpec(executable: "limactl", arguments: ["list", "--json", name])
        guard let output = try? executor.execute(spec) else {
            return .failed("Failed to invoke 'limactl list --json \(name)'.")
        }
        if output.exitCode == 0 {
            guard let guests = LimaBackend.decodeInventoryGuests(output.stdout, as: LimaListedGuest.self) else {
                return .failed("Malformed JSON returned by 'limactl list --json \(name)'.")
            }
            let matches = guests.filter { $0.name == name }
            if matches.count == 1, let match = matches.first {
                return .found(match)
            }
            if matches.count > 1 {
                return .failed("Ambiguous Lima inventory returned \(matches.count) rows for '\(name)'.")
            }
            if guests.isEmpty {
                return .absent
            }
            return .failed("Unexpected inventory response returned by 'limactl list --json \(name)'.")
        }
        let allSpec = RuntimeCommandSpec(executable: "limactl", arguments: ["list", "--json"])
        guard let allOut = try? executor.execute(allSpec), allOut.exitCode == 0,
              let guests = LimaBackend.decodeInventoryGuests(allOut.stdout, as: LimaListedGuest.self) else {
            let err = String(SafeSubprocess.defaultStderrRedactor(output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)).prefix(240))
            let suffix = err.isEmpty ? "" : " (\(err))"
            return .failed("Could not query Lima inventory for '\(name)'\(suffix).")
        }
        let matches = guests.filter { $0.name == name }
        if matches.count == 1, let match = matches.first {
            return .found(match)
        }
        if matches.count > 1 {
            return .failed("Ambiguous Lima inventory returned \(matches.count) rows for '\(name)'.")
        }
        return .absent
    }

    private func writeLinuxInstallationRecord(name: String, vmType: String, status: String) {
        struct Record: Encodable {
            let platform: String
            let name: String
            let backend: String
            let vmType: String
            let status: String
            let checkedAt: String
        }
        let record = Record(platform: "linux", name: name, backend: "lima", vmType: vmType, status: status, checkedAt: clock())
        let url = vmRoot.appendingPathComponent("linux/state/installation.json")
        guard let data = try? JSONEncoder().encode(record) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func provisionLinux(name: String, channel: String, execute: Bool) -> TargetProvisionReceipt {
        let desktop = LinuxDesktopTemplate.profile(name)
        if execute, let desktop, name == desktop.defaultDevice,
           LinuxLiveAdapter(executor: executor).runningDesktop(desktop) {
            let manager = LocalVMManager(
                executor: executor,
                vmRootDirectory: vmRoot,
                governor: governor,
                reservationCoordinator: reservationCoordinator
            )
            guard (try? manager.managedLinuxDisplay(name: name)) != nil else {
                return make(status: "failed", platform: "linux", name: name, channel: channel,
                            source: "lima", steps: [], remediation: "The existing shell has no verified Faber QEMU + HVF display. Stop and restart the QEMU guest with Faber. Preserve legacy VZ disks and use a separate managed guest.",
                            exitCode: 1)
            }
            writeLinuxInstallationRecord(name: name, vmType: "qemu", status: "running")
            let step = TargetProvisionStep(id: "limactl-existing",
                detail: "Verified the running \(desktop.title) shell in its isolated guest.",
                command: "limactl shell \(name) (desktop probe)", state: "done")
            return make(status: "provisioned", platform: "linux", name: name, channel: channel,
                        source: "lima", steps: [step], exitCode: 0)
        }
        if execute {
            switch lookupLimaGuest(name: name) {
            case .failed(let reason):
                return make(
                    status: "failed", platform: "linux", name: name, channel: channel,
                    source: "lima", steps: [],
                    remediation: "\(reason) Verify `limactl list` before provisioning to avoid duplicate VMs.",
                    exitCode: 1
                )
            case .found(let existing):
                let state = existing.status.lowercased()
                let declaredType = existing.vmType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                let reuseAction = faber_resource_lima_reuse_v1(
                    state == "running",
                    state == "stopped",
                    state == "paused",
                    !declaredType.isEmpty,
                    declaredType == "qemu",
                    desktop != nil
                )
                switch reuseAction {
                case 1:
                    let reuseStep = TargetProvisionStep(
                        id: "limactl-existing",
                        detail: "Found existing running Lima guest '\(name)'.",
                        command: "limactl list --json \(name)",
                        state: "done"
                    )
                    if let desktop {
                        // runningDesktop(desktop) already returned false above for the managed device.
                        return make(
                            status: "failed", platform: "linux", name: name, channel: channel,
                            source: "lima", steps: [reuseStep],
                            remediation: "Existing running guest '\(name)' failed \(desktop.title) desktop shell readiness verification. Inspect guest services (`faber-shell.service`) and QEMU display.",
                            exitCode: 1
                        )
                    }
                    writeLinuxInstallationRecord(name: name, vmType: declaredType, status: "running")
                    return make(status: "provisioned", platform: "linux", name: name, channel: channel,
                                source: "lima", steps: [reuseStep], exitCode: 0)
                case 3:
                    return make(
                        status: "failed", platform: "linux", name: name, channel: channel, source: "lima", steps: [],
                        remediation: "Existing Lima guest '\(name)' did not report its VM backend (`vmType`). Refusing to reuse or start an unverified guest.",
                        exitCode: 1
                    )
                case 4:
                    return make(
                        status: "failed", platform: "linux", name: name, channel: channel, source: "lima", steps: [],
                        remediation: "Existing stopped guest '\(name)' uses '\(declaredType)' instead of QEMU. Preserve the legacy disk and provision a separate QEMU guest.",
                        exitCode: 1
                    )
                case 2:
                    var reuseSteps = [TargetProvisionStep(
                        id: "limactl-existing",
                        detail: "Found existing stopped Lima guest '\(name)'; starting through LocalVMManager instead of creating a duplicate.",
                        command: "limactl list --json \(name)",
                        state: "done"
                    )]
                    let manager = LocalVMManager(
                        executor: executor,
                        vmRootDirectory: vmRoot,
                        governor: governor,
                        reservationCoordinator: reservationCoordinator
                    )
                    var startedLeaseId: String?
                    var governorAdmitted = false
                    do {
                        try manager.accountForRunningGuests(excluding: .linux, name: name)
                        let (startReceipt, leaseId) = try manager.startReturningLease(
                            platform: .linux,
                            name: name,
                            onLeaseAcquired: { startedLeaseId = $0 },
                            onGovernorAdmitted: { governorAdmitted = true }
                        )
                        startedLeaseId = leaseId ?? startedLeaseId
                        let startCommand = startReceipt.commands.last ?? "limactl start --tty=false \(name)"
                        reuseSteps.append(TargetProvisionStep(
                            id: "limactl-start",
                            detail: "Started existing Lima guest '\(name)' with resource admission.",
                            command: startCommand,
                            state: "done"
                        ))
                    } catch {
                        var settledNote = ""
                        if case .found(let observed) = lookupLimaGuest(name: name),
                           observed.status.lowercased() == "stopped" {
                            if let leaseId = startedLeaseId {
                                do {
                                    try manager.releaseConfirmedStopped(
                                        platform: .linux, name: name, expectedLeaseId: leaseId
                                    )
                                } catch {
                                    settledNote = " Cleanup error: \(String(SafeSubprocess.defaultStderrRedactor(error.localizedDescription).prefix(200)))."
                                }
                            } else if governorAdmitted {
                                manager.releaseGovernorWorkload(platform: .linux, name: name)
                            }
                        }
                        let detail = String(SafeSubprocess.defaultStderrRedactor(error.localizedDescription).prefix(400))
                        let startCommand = (try? LinuxLiveAdapter(executor: executor).buildStartCommand(instance: name, host: nil).displayString)
                            ?? "limactl start --tty=false \(name)"
                        reuseSteps.append(TargetProvisionStep(
                            id: "limactl-start",
                            detail: "Start existing Lima guest '\(name)' (\(detail))",
                            command: startCommand,
                            state: "failed"
                        ))
                        return make(
                            status: "failed", platform: "linux", name: name, channel: channel,
                            source: "lima", steps: reuseSteps,
                            remediation: "Could not start existing Lima guest '\(name)'. Check `limactl list`. stderr: \(detail)\(settledNote)",
                            exitCode: 1
                        )
                    }
                    switch lookupLimaGuest(name: name) {
                    case .found(let postStart) where postStart.status.lowercased() == "running":
                        break
                    case .found(let postStart):
                        var cleanupError: String?
                        if postStart.status.lowercased() == "stopped" {
                            if let startedLeaseId {
                                do {
                                    try manager.releaseConfirmedStopped(
                                        platform: .linux, name: name, expectedLeaseId: startedLeaseId
                                    )
                                } catch {
                                    cleanupError = String(SafeSubprocess.defaultStderrRedactor(error.localizedDescription).prefix(300))
                                    reuseSteps.append(TargetProvisionStep(
                                        id: "reservation-cleanup",
                                        detail: "Failed releasing stopped guest reservation: \(cleanupError!)",
                                        command: nil,
                                        state: "failed"
                                    ))
                                }
                            } else if governorAdmitted {
                                manager.releaseGovernorWorkload(platform: .linux, name: name)
                            }
                        }
                        reuseSteps.append(TargetProvisionStep(
                            id: "limactl-verify-running",
                            detail: "Post-start inventory reported '\(postStart.status)' instead of 'running'.",
                            command: "limactl list --json \(name)",
                            state: "failed"
                        ))
                        let cleanupNote = cleanupError.map { " Reservation cleanup also failed: \($0)." } ?? ""
                        return make(
                            status: "failed", platform: "linux", name: name, channel: channel,
                            source: "lima", steps: reuseSteps,
                            remediation: "Started existing Lima guest '\(name)', but post-start inventory reported '\(postStart.status)'. Check `limactl list --json \(name)`. \(cleanupNote)",
                            exitCode: 1
                        )
                    case .absent, .failed:
                        reuseSteps.append(TargetProvisionStep(
                            id: "limactl-verify-running",
                            detail: "Could not confirm running state for '\(name)' after start.",
                            command: "limactl list --json \(name)",
                            state: "failed"
                        ))
                        return make(
                            status: "failed", platform: "linux", name: name, channel: channel,
                            source: "lima", steps: reuseSteps,
                            remediation: "Started existing Lima guest '\(name)', but could not confirm running state via `limactl list --json \(name)`.",
                            exitCode: 1
                        )
                    }
                    if let desktop {
                        let adapter = LinuxLiveAdapter(executor: executor)
                        if name == desktop.defaultDevice, !adapter.runningDesktop(desktop) {
                            return make(
                                status: "failed", platform: "linux", name: name, channel: channel,
                                source: "lima", steps: reuseSteps,
                                remediation: "Started existing guest '\(name)', but its \(desktop.title) desktop shell is not ready yet. Inspect guest cloud-init or `faber-shell.service`.",
                                exitCode: 1
                            )
                        }
                        guard (try? manager.managedLinuxDisplay(name: name)) != nil else {
                            return make(
                                status: "failed", platform: "linux", name: name, channel: channel,
                                source: "lima", steps: reuseSteps,
                                remediation: "Started existing guest '\(name)', but no verified Faber QEMU + HVF display was detected.",
                                exitCode: 1
                            )
                        }
                    }
                    writeLinuxInstallationRecord(name: name, vmType: declaredType, status: "running")
                    return make(status: "provisioned", platform: "linux", name: name, channel: channel,
                                source: "lima", steps: reuseSteps, exitCode: 0)
                default:
                    return make(
                        status: "failed", platform: "linux", name: name, channel: channel,
                        source: "lima", steps: [],
                        remediation: "Existing Lima guest '\(name)' is in state '\(existing.status)'. Resume or stop it before retrying provisioning.",
                        exitCode: 1
                    )
                }
            case .absent:
                break
            }
        }
        guard let root = sourceRoot else {
            return make(status: "infra", platform: "linux", name: name, channel: channel, source: "lima", steps: [],
                        remediation: "Cannot find the Faber source root.", exitCode: 3)
        }
        let memoryGiB = desktop == nil ? 4 : LinuxDesktopTemplate.memoryGiB()
        let asset = desktop == nil ? "stacks/linux/faber-linux.yaml" : LinuxDesktopTemplate.asset
        let template = root.appendingPathComponent(asset)
        let yaml: String
        do {
            if let desktop {
                yaml = try LinuxDesktopTemplate.render(desktop, from: template, memoryGiB: memoryGiB)
            } else {
                yaml = try String(contentsOf: template, encoding: .utf8)
            }
        } catch {
            return make(status: "infra", platform: "linux", name: name, channel: channel, source: "lima", steps: [],
                        remediation: "Missing or invalid \(asset).", exitCode: 3)
        }
        if let raw = faber_provision_missing_v1(yaml, desktop?.rawValue ?? "") {
            defer { faber_provision_release_v1(raw) }
            return make(status: "blocked", platform: "linux", name: name, channel: channel, source: "lima", steps: [],
                        remediation: "Linux template is missing guest packages: \(String(cString: raw)).", exitCode: 3)
        }
        let dest = vmRoot.appendingPathComponent("linux/\(name).yaml")
        var steps = [TargetProvisionStep(
            id: "cloud-init",
            detail: desktop.map { "Isolated \($0.title) desktop session with \($0.toolkit), Go, grim and AT-SPI. \(memoryGiB) GiB RAM, no host mounts." }
                ?? "Lima cloud-init installs sway, grim, ydotool, python3-gi, and fonts-noto-cjk.",
            command: dest.path,
            state: execute ? "done" : "planned"
        )]
        if execute {
            do {
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try yaml.write(to: dest, atomically: true, encoding: .utf8)
            } catch {
                return make(status: "failed", platform: "linux", name: name, channel: channel, source: "lima", steps: steps,
                            remediation: "Could not stage the Lima template.", exitCode: 1)
            }
        }
        let spec = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["create", "--name=\(name)", desktop == nil ? "--vm-type=vz" : "--vm-type=qemu", "--cpus=4", "--memory=\(memoryGiB)", "--disk=30", "--tty=false", (execute || desktop != nil) ? dest.path : template.path]
        )
        let created = performDetailed(spec, id: "limactl-create", detail: "Create the Lima guest from the Ubuntu cloud image.", steps: &steps, execute: execute)
        if created.ok && execute {
            writeLinuxInstallationRecord(name: name, vmType: desktop == nil ? "vz" : "qemu", status: "created")
        }
        let stderrDetail = created.stderrTail.map { " stderr: \($0)" } ?? ""
        return make(
            status: created.ok ? (execute ? "provisioned" : "planned") : "failed",
            platform: "linux", name: name, channel: channel, source: "lima-simplestreams", steps: steps,
            artifact: execute ? dest.path : template.path,
            remediation: created.ok ? nil : "Could not create \(name). Check limactl list. Start an existing managed QEMU guest through Faber and verify the native shell and display before retrying.\(stderrDetail)", exitCode: created.ok ? 0 : 1
        )
    }

    private func provisionMacOS(name: String, channel: String, execute: Bool) -> TargetProvisionReceipt {
        guard let root = sourceRoot else {
            return make(status: "infra", platform: "macos", name: name, channel: channel, source: "tart", steps: [],
                        remediation: "Cannot find the Faber source root for faber-macos-guest.", exitCode: 3)
        }
        let guestDir = root.appendingPathComponent("tools/faber-macos-guest")
        let guestSource = guestDir.appendingPathComponent("faber-macos-guest.swift")
        let header = guestDir.appendingPathComponent("GuestPolicy.h")
        let packaged = guestDir.appendingPathComponent("GuestPolicy.o")
        let object = FileManager.default.fileExists(atPath: packaged.path)
            ? packaged : root.appendingPathComponent("core/target/GuestPolicy.o")
        guard [guestSource, header].allSatisfy({ FileManager.default.isReadableFile(atPath: $0.path) }),
              !execute || FileManager.default.isReadableFile(atPath: object.path) else {
            return make(status: "infra", platform: "macos", name: name, channel: channel, source: "tart", steps: [],
                        remediation: "Missing guest build inputs. Reinstall the CLI or run scripts/build-guest-policy.sh from source.", exitCode: 3)
        }
        var steps: [TargetProvisionStep] = []
        if execute {
            let tartInstalled = ToolProber(executor: executor)
                .probeTool("tart", versionArgs: ["--version"], host: nil)
                .available
            guard tartInstalled else {
                return make(
                    status: "infra",
                    platform: "macos",
                    name: name,
                    channel: channel,
                    source: "tart",
                    steps: steps,
                    remediation: "Tart is not installed. Install with: brew install cirruslabs/cli/tart (or configure an SSH macOS runner in Setup & Health → LAN & Helpers).",
                    exitCode: 3
                )
            }
        }
        let clone = RuntimeCommandSpec(
            executable: "tart",
            arguments: ["clone", QualifiedDesktopDrivers.pinnedMacOSImage, name]
        )
        guard perform(clone, id: "tart-clone", detail: "Clone the pinned macOS OCI base.", steps: &steps, execute: execute) else {
            return make(status: "failed", platform: "macos", name: name, channel: channel, source: "tart-oci", steps: steps,
                        remediation: "tart clone failed.", exitCode: 1)
        }
        let set = RuntimeCommandSpec(
            executable: "tart",
            arguments: ["set", name, "--cpu", "4", "--memory", "8192", "--display", LocalVMManager.defaultMacOSDisplay]
        )
        guard perform(set, id: "tart-set", detail: "Set 4 CPUs, 8 GiB of guest RAM, and 1920x1080 display.", steps: &steps, execute: execute) else {
            return make(status: "failed", platform: "macos", name: name, channel: channel, source: "tart-oci", steps: steps,
                        remediation: "tart set failed.", exitCode: 1)
        }
        let staged = vmRoot.appendingPathComponent("macos/\(name)/guest/faber-macos-guest.swift")
        if execute {
            do {
                try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
                for source in [guestSource, header, object] {
                    let destination = staged.deletingLastPathComponent().appendingPathComponent(source.lastPathComponent)
                    try Data(contentsOf: source).write(to: destination, options: .atomic)
                }
                steps.append(TargetProvisionStep(id: "guest-stage", detail: "Staged the ScreenCaptureKit guest agent.", command: staged.path, state: "done"))
            } catch {
                return make(status: "failed", platform: "macos", name: name, channel: channel, source: "tart-oci", steps: steps,
                            remediation: "Could not stage faber-macos-guest.", exitCode: 1)
            }
        } else {
            steps.append(TargetProvisionStep(id: "guest-stage", detail: "Stage the ScreenCaptureKit guest agent.", command: staged.path, state: "planned"))
        }
        let compile = "swiftc -import-objc-header GuestPolicy.h faber-macos-guest.swift GuestPolicy.o -o \(QualifiedDesktopDrivers.guestBinary)"
        steps.append(TargetProvisionStep(
            id: "guest-compile",
            detail: "Transfer the staged guest directory to Tart and compile there after first boot. Capture uses ScreenCaptureKit.",
            command: compile,
            state: "deferred"
        ))
        return make(
            status: execute ? "provisioned" : "planned",
            platform: "macos", name: name, channel: channel, source: "tart-oci", steps: steps,
            artifact: staged.path, exitCode: 0
        )
    }

    private func provisionWindows(
        name: String,
        channel: String,
        fromLan: String?,
        execute: Bool,
        importURL: URL?
    ) -> TargetProvisionReceipt {
        if let importURL {
            switch validateImport(importURL) {
            case .failure(let failure):
                return failure
            case .success(let pick):
                return finishWindows(pick: pick, name: name, channel: channel, execute: execute, imported: true)
            }
        }
        var rejections: [String] = []
        if let pick = cachedWindowsImage(fromLan: fromLan, rejections: &rejections) {
            return finishWindows(pick: pick, name: name, channel: channel, execute: execute, imported: false)
        }
        if let lanPull = pullWindowsGoldenFromSSH(fromLan: fromLan, name: name, channel: channel, execute: execute, rejections: &rejections) {
            return lanPull
        }
        if !execute {
            var steps = [TargetProvisionStep(
                id: "microsoft-catalog",
                detail: "No local or LAN golden image. Execute resolves the official Eval Center ISO, then the ESD catalog on *.download.prss.microsoft.com or dl.delivery.mp.microsoft.com.",
                command: MicrosoftESDCatalog.officialCatalogURL.absoluteString,
                state: "planned"
            )]
            if virtioDirectory() == nil {
                steps.append(TargetProvisionStep(id: "virtio", detail: "Signed VirtIO ARM64 drivers are required before an ISO install.", state: "blocked"))
                return make(status: "blocked", platform: "windows", name: name, channel: channel, source: "microsoft-catalog",
                            steps: steps, rejections: rejections, remediation: virtioRemediation(), exitCode: 3)
            }
            return make(status: "planned", platform: "windows", name: name, channel: channel, source: "microsoft-catalog",
                        steps: steps, rejections: rejections, exitCode: 0)
        }
        if let official = resolveOfficialWindows(rejections: &rejections) {
            return finishWindows(pick: official, name: name, channel: channel, execute: true, imported: false)
        }
        return make(status: "infra", platform: "windows", name: name, channel: channel, source: "microsoft-catalog",
                    steps: [], rejections: rejections,
                    remediation: "No local, LAN, or official Microsoft ARM64 image was accepted.", exitCode: 3)
    }

    // MARK: - Windows waterfall

    private struct WindowsPick {
        var source: String
        var location: String
        var sha256: String?
        var kind: String
        var needsUnattend: Bool
        var rejections: [String]
    }

    private func cachedWindowsImage(fromLan: String?, rejections: inout [String]) -> WindowsPick? {
        let windowsDir = vmRoot.appendingPathComponent("windows", isDirectory: true)
        let golden = acceptedGolden(in: windowsDir, source: "local-golden", rejections: &rejections)
        let download = golden == nil ? acceptedDownload(rejections: &rejections) : nil
        let lan = golden == nil && download == nil ? acceptedLAN(fromLan: fromLan, rejections: &rejections) : nil
        switch faber_provision_vm_source_v1(golden != nil, download != nil, lan != nil) {
        case 1: return golden
        case 2: return download
        case 3: return lan
        default: return nil
        }
    }

    private func goldenDigest(_ url: URL, rejections: inout [String]) -> String? {
        let link = isSymlink(url)
        let sidecar = link ? nil : readSidecar(for: url)
        let actual = sidecar == nil ? nil : try? Self.sha256File(url)
        switch faber_provision_image_golden_v1(link, sidecar != nil, actual == sidecar) {
        case 0: return actual
        case 1: rejections.append("Refusing symlink \(url.path)")
        case 2: rejections.append("Missing SHA-256 sidecar for \(url.lastPathComponent)")
        default: rejections.append("SHA-256 mismatch for \(url.lastPathComponent)")
        }
        return nil
    }

    private func acceptedGolden(in directory: URL, source: String, rejections: inout [String]) -> WindowsPick? {
        let exact = directory.appendingPathComponent(QualifiedDesktopDrivers.goldenImageName)
        let extras = regularFiles(in: directory).filter {
            $0.lastPathComponent != exact.lastPathComponent && $0.lastPathComponent.lowercased().hasSuffix(".qcow2.zst")
                && isARM64WindowsName($0.lastPathComponent)
        }
        for url in [exact] + extras where FileManager.default.fileExists(atPath: url.path) {
            guard let actual = goldenDigest(url, rejections: &rejections) else { continue }
            return WindowsPick(source: source, location: url.path, sha256: actual, kind: "qcow2.zst", needsUnattend: false, rejections: rejections)
        }
        return nil
    }

    private func acceptedDownload(rejections: inout [String]) -> WindowsPick? {
        let files = regularFiles(in: downloadsDirectory).filter { isARM64WindowsName($0.lastPathComponent) && !isSymlink($0) }
        let goldens = files.filter { $0.lastPathComponent.lowercased().hasSuffix(".qcow2.zst") }
        for url in goldens {
            guard let actual = goldenDigest(url, rejections: &rejections) else { continue }
            return WindowsPick(source: "downloads-golden", location: url.path, sha256: actual, kind: "qcow2.zst", needsUnattend: false, rejections: rejections)
        }
        if let iso = files.first(where: { ["iso", "esd"].contains($0.pathExtension.lowercased()) }) {
            return WindowsPick(source: "downloads", location: iso.path, sha256: try? Self.sha256File(iso), kind: iso.pathExtension.lowercased(), needsUnattend: true, rejections: rejections)
        }
        return nil
    }

    private func resolvedWindowsGoldenInfo() -> (transport: String?, host: String?, path: String, sha256: String?)? {
        let candidateMachinesURL = machinesConfigURL ?? (
            MachinesRegistry.usesMachinesStoreForDefaultRunnersPath()
                && runnersConfigURL.standardizedFileURL == RunnerProfileRegistry.defaultConfigURL.standardizedFileURL
                ? MachinesRegistry.defaultConfigURL
                : nil
        )
        if let mURL = candidateMachinesURL,
           FileManager.default.fileExists(atPath: mURL.path),
           let reg = try? MachinesRegistry.load(from: mURL) {
            let pCfg = reg.document.platformConfig(for: .windows)
            if let gPath = pCfg.provision.goldenCachePath, !gPath.isEmpty {
                let gHost = pCfg.provision.goldenCacheHost ?? reg.document.resolvedSSHHost(for: .windows)
                let transport = pCfg.activeMode == .lanSSH ? "ssh" : (pCfg.activeMode == .localVM ? "vm" : "local")
                return (transport, gHost, gPath, pCfg.provision.goldenSHA256)
            }
        }
        guard let data = try? Data(contentsOf: runnersConfigURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let runners = json["runners"] as? [String: Any],
              let windows = runners["windows"] as? [String: Any],
              let remotePath = windows["goldenCache"] as? String,
              !remotePath.isEmpty else {
            return nil
        }
        return (
            (windows["transport"] as? String)?.lowercased(),
            windows["host"] as? String,
            remotePath,
            windows["goldenSHA256"] as? String
        )
    }

    private func pullWindowsGoldenFromSSH(
        fromLan: String?,
        name: String,
        channel: String,
        execute: Bool,
        rejections: inout [String]
    ) -> TargetProvisionReceipt? {
        guard let golden = resolvedWindowsGoldenInfo(),
              golden.transport == "ssh",
              let host = golden.host,
              !host.isEmpty,
              fromLan == nil || host == fromLan,
              !FileManager.default.fileExists(atPath: golden.path),
              let expectedSHA = golden.sha256?.lowercased(),
              ProvisionText.digest.accepts(expectedSHA) else {
            return nil
        }
        let remotePath = golden.path
        let destination = vmRoot
            .appendingPathComponent("windows", isDirectory: true)
            .appendingPathComponent(URL(fileURLWithPath: remotePath).lastPathComponent, isDirectory: false)
        let puller = LANGoldenCachePuller(executor: executor)
        let source = LANGoldenCacheSource(host: host, remotePath: remotePath, expectedSHA256: expectedSHA)
        do {
            let pulled = try puller.pull(source: source, to: destination, dryRun: !execute)
            guard pulled.ok else {
                rejections.append(pulled.detail)
                return nil
            }
            if !execute {
                let step = TargetProvisionStep(
                    id: "lan-ssh-pull",
                    detail: pulled.detail,
                    command: pulled.command,
                    state: "planned"
                )
                return make(
                    status: "planned", platform: "windows", name: name, channel: channel,
                    source: "lan-ssh-golden", steps: [step], rejections: rejections,
                    artifact: destination.path, sha256: expectedSHA, exitCode: 0
                )
            }
            let pick = WindowsPick(
                source: "lan-ssh-golden", location: destination.path, sha256: pulled.sha256,
                kind: destination.lastPathComponent.lowercased().hasSuffix(".qcow2.zst") ? "qcow2.zst" : "qcow2",
                needsUnattend: false, rejections: rejections
            )
            return finishWindows(pick: pick, name: name, channel: channel, execute: true, imported: false)
        } catch {
            rejections.append("LAN SSH golden pull rejected: \(error.localizedDescription)")
            return nil
        }
    }

    private func acceptedLAN(fromLan: String?, rejections: inout [String]) -> WindowsPick? {
        guard let golden = resolvedWindowsGoldenInfo() else {
            return nil
        }
        let path = golden.path
        let host = golden.host
        let url = URL(fileURLWithPath: path)
        let matchesHost = fromLan == nil || host == fromLan
        let regular = matchesHost && FileManager.default.fileExists(atPath: url.path) && !isSymlink(url)
        let expected = golden.sha256?.lowercased()
        let valid = expected.map(ProvisionText.digest.accepts) ?? false
        let observed = regular && valid ? try? Self.sha256File(url) : nil
        switch faber_provision_lan_golden_v1(matchesHost, regular, valid, observed == expected) {
        case 0: break
        case 1:
            rejections.append("LAN cache host '\(host ?? "none")' does not match --from-lan \(fromLan ?? "")")
            return nil
        case 2:
            rejections.append("LAN golden cache is missing at \(path)")
            return nil
        case 3:
            rejections.append("LAN golden cache has no goldenSHA256")
            return nil
        default:
            rejections.append("SHA-256 mismatch for LAN golden cache")
            return nil
        }
        guard let actual = observed else { return nil }
        return WindowsPick(source: "lan-golden", location: url.path, sha256: actual, kind: "qcow2.zst", needsUnattend: false, rejections: rejections)
    }

    private func resolveOfficialWindows(rejections: inout [String]) -> WindowsPick? {
        let resolve = resolveOfficialISO ?? { try self.windowsISOResolver.resolveOfficialARM64ISO() }
        if let resolution = try? resolve() {
            if let url = URL(string: resolution.downloadURL),
               url.scheme?.lowercased() == "https",
               let host = url.host,
               WindowsISOResolver.isTrustedMicrosoftDownloadHost(host) {
                return WindowsPick(source: "microsoft-iso", location: url.absoluteString, sha256: nil, kind: "iso", needsUnattend: true, rejections: rejections)
            }
            rejections.append("Rejected untrusted Microsoft ISO redirect \(resolution.downloadURL)")
        } else {
            rejections.append("Official Eval Center ISO was not resolved")
        }
        let load = loadESDCatalog ?? { try self.fetchESDCatalog() }
        guard let xml = try? load() else {
            rejections.append("Official ESD catalog was not readable")
            return nil
        }
        let selection = MicrosoftESDCatalog.selectARM64(xml: xml)
        if let host = selection.rejectedHost {
            rejections.append("Rejected untrusted ESD host \(host)")
            return nil
        }
        guard let link = selection.links.first else {
            rejections.append("ESD catalog has no ARM64 Windows link")
            return nil
        }
        return WindowsPick(source: "microsoft-esd", location: link.absoluteString, sha256: nil, kind: "esd", needsUnattend: true, rejections: rejections)
    }

    private func fetchESDCatalog() throws -> String {
        let response = try windowsISOResolver.transport.get(
            url: MicrosoftESDCatalog.officialCatalogURL,
            headers: WindowsISOResolver.defaultRequestHeaders
        )
        guard faber_provision_http_v1(response.statusCode, false), let xml = String(data: response.body, encoding: .utf8) else {
            throw LiveRuntimeError.ioFailed("Official ESD catalog returned HTTP \(response.statusCode).")
        }
        return xml
    }

    private func finishWindows(pick: WindowsPick, name: String, channel: String, execute: Bool, imported: Bool) -> TargetProvisionReceipt {
        var steps: [TargetProvisionStep] = []
        let rejections = pick.rejections
        let state = execute ? "done" : "planned"
        steps.append(TargetProvisionStep(id: "acquire", detail: "Selected \(pick.source) \(pick.kind).", command: pick.location, state: state))
        let phase = faber_provision_image_stage_v1(pick.needsUnattend, pick.location.hasPrefix("https://"),
                                                    pick.kind == "qcow2.zst", pick.kind == "qcow2", execute)
        if phase == 1 || phase == 2 {
            guard let root = sourceRoot, FileManager.default.fileExists(atPath: root.appendingPathComponent("stacks/windows/Autounattend.xml").path) else {
                return make(status: "infra", platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                            rejections: rejections, remediation: "Missing stacks/windows/Autounattend.xml.", exitCode: 3)
            }
            let unattend = root.appendingPathComponent("stacks/windows/Autounattend.xml")
            let text = (try? String(contentsOf: unattend, encoding: .utf8)) ?? ""
            if !faber_provision_image_unattend_v1(text.contains("BypassTPMCheck"), text.contains("HideOnlineAccountScreens"),
                                                   text.contains(">faber<")) {
                return make(status: "blocked", platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                            rejections: rejections, remediation: "Autounattend.xml is missing the unattended faber admin contract.", exitCode: 3)
            }
            guard let virtio = virtioDirectory() else {
                steps.append(TargetProvisionStep(id: "virtio", detail: "Signed VirtIO ARM64 drivers are required.", state: "blocked"))
                return make(status: "blocked", platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                            rejections: rejections, remediation: virtioRemediation(), exitCode: 3)
            }
            let stage = vmRoot.appendingPathComponent("windows/\(name)/unattend")
            steps.append(TargetProvisionStep(id: "autounattend", detail: "Package Autounattend.xml, VirtIO ARM64, and faber-win-agent.", command: stage.path, state: state))
            let iso = vmRoot.appendingPathComponent("windows/\(name)/faber-unattend.iso")
            let hybrid = RuntimeCommandSpec(
                executable: "/usr/bin/hdiutil",
                arguments: ["makehybrid", "-iso", "-joliet", "-default-volume-name", "FABER_UNATTEND", "-o", iso.path, stage.path]
            )
            if execute {
                do {
                    try stageUnattend(from: unattend, virtio: virtio, to: stage, sourceRoot: root)
                } catch {
                    return make(status: "failed", platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                                rejections: rejections, remediation: "Could not stage faber-unattend.", exitCode: 1)
                }
                guard perform(hybrid, id: "unattend-iso", detail: "Build faber-unattend.iso.", steps: &steps, execute: true) else {
                    return make(status: "failed", platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                                rejections: rejections, artifact: iso.path, remediation: "hdiutil makehybrid failed.", exitCode: 1)
                }
            } else {
                steps.append(TargetProvisionStep(id: "unattend-iso", detail: "Build faber-unattend.iso.", command: hybrid.displayString, state: "planned"))
            }
            guard faber_provision_image_produced_v1(execute, FileManager.default.fileExists(atPath: iso.path)) else {
                return make(status: "failed", platform: "windows", name: name, channel: channel, source: pick.source,
                            steps: steps, rejections: rejections, remediation: "Windows driver media was not created.", exitCode: 1)
            }
            if phase == 1 {
                let dest = vmRoot.appendingPathComponent("windows/\(name)/\(sanitizedFileName(pick.location))")
                let curl = RuntimeCommandSpec(
                    executable: "/usr/bin/curl",
                    arguments: ["-fL", "--retry", "3", "-C", "-", "-o", dest.path, pick.location]
                )
                guard perform(curl, id: "download", detail: "Resumable official Microsoft download.", steps: &steps, execute: execute) else {
                    return make(status: "failed", platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                                rejections: rejections, remediation: "Official download failed.", exitCode: 1)
                }
                if !faber_provision_image_produced_v1(execute, FileManager.default.fileExists(atPath: dest.path)) {
                    return make(status: "failed", platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                                rejections: rejections, remediation: "Download command succeeded but the image is missing.", exitCode: 1)
                }
            }
            steps.append(TargetProvisionStep(
                id: "golden-seal",
                detail: "After faber-win-agent /health, seal the golden QCOW2 snapshot.",
                command: "qemu-img snapshot -c golden \(vmRoot.appendingPathComponent("windows/\(name)/disk.qcow2").path)",
                state: "deferred"
            ))
            if execute {
                // The installation media alone cannot attest to an installed OS or a live agent.
                guard let digest = try? Self.sha256File(iso) else {
                    return make(status: "failed", platform: "windows", name: name, channel: channel, source: pick.source,
                                steps: steps, rejections: rejections, remediation: "Could not verify the staged installation medium.", exitCode: 1)
                }
                return make(status: "staged", platform: "windows", name: name, channel: channel, source: pick.source,
                            steps: steps, rejections: rejections, artifact: iso.path, sha256: digest,
                            remediation: "Windows installation media staged. Complete Windows setup, enable OpenSSH, install faber-win-agent.ps1 and verify guest health before starting a session.",
                            exitCode: 3)
            }
        } else if phase == 3 {
            let dest = vmRoot.appendingPathComponent("windows/\(name)/disk.qcow2")
            let unpack = RuntimeCommandSpec(
                executable: "zstd",
                arguments: ["-d", "-f", pick.location, "-o", dest.path]
            )
            guard perform(unpack, id: "unpack-golden", detail: "Unpack the golden QCOW2.", steps: &steps, execute: execute) else {
                return make(status: "failed", platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                            rejections: rejections, remediation: "zstd unpack failed.", exitCode: 1)
            }
            if !faber_provision_image_produced_v1(execute, FileManager.default.fileExists(atPath: dest.path)) {
                return make(status: "failed", platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                            rejections: rejections, remediation: "zstd reported success but the QCOW2 is missing.", exitCode: 1)
            }
        } else {
            let dest = vmRoot.appendingPathComponent("windows/\(name)/\(URL(fileURLWithPath: pick.location).lastPathComponent)")
            if phase == 4 {
                do {
                    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let original = URL(fileURLWithPath: pick.location)
                    let same = original.resolvingSymlinksInPath().path == dest.resolvingSymlinksInPath().path
                    let copy = faber_provision_image_copy_v1(same, FileManager.default.fileExists(atPath: dest.path))
                    if copy == 1 {
                        let temporary = dest.deletingLastPathComponent().appending(path: UUID().uuidString)
                        try FileManager.default.copyItem(at: original, to: temporary)
                        defer { try? FileManager.default.removeItem(at: temporary) }
                        _ = try FileManager.default.replaceItemAt(dest, withItemAt: temporary)
                    } else if copy == 2 {
                        try FileManager.default.copyItem(at: original, to: dest)
                    }
                    steps.append(TargetProvisionStep(id: "register", detail: "Registered the ARM64 QCOW2.", command: dest.path, state: "done"))
                } catch {
                    return make(status: "failed", platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                                rejections: rejections, remediation: "Could not register the QCOW2.", exitCode: 1)
                }
            } else {
                steps.append(TargetProvisionStep(id: "register", detail: "Register the imported ARM64 image.", command: pick.location, state: execute ? "done" : "planned"))
            }
        }
        let status = execute ? (imported ? "imported" : "provisioned") : "planned"
        return make(status: status, platform: "windows", name: name, channel: channel, source: pick.source, steps: steps,
                    rejections: rejections, artifact: pick.location, sha256: pick.sha256, exitCode: 0)
    }

    private enum ImportResult {
        case success(WindowsPick)
        case failure(TargetProvisionReceipt)
    }

    private func validateImport(_ url: URL) -> ImportResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return .failure(make(status: "infra", platform: "windows", name: "faber-windows", channel: "stable", source: "import",
                                 steps: [], remediation: "Image not found at \(url.path).", exitCode: 3))
        }
        let name = url.lastPathComponent
        let source = faber_provision_windows_import_v1(isSymlink(url), isExplicitIntelName(name), true, true)
        if source == 1 {
            return .failure(make(status: "incompatible", platform: "windows", name: "faber-windows", channel: "stable", source: "import",
                                 steps: [], remediation: "Refusing to import a symlink.", exitCode: 5))
        }
        if source == 2 {
            return .failure(make(status: "incompatible", platform: "windows", name: "faber-windows", channel: "stable", source: "import",
                                 steps: [], remediation: "Refusing non-ARM64 Windows image '\(name)'.", exitCode: 5))
        }
        let ext = url.pathExtension.lowercased()
        let kind = faber_provision_image_kind_v1(isDir.boolValue, name.lowercased().hasSuffix(".qcow2.zst"),
                                                 ext == "qcow2", ext == "iso" || ext == "esd")
        if kind == 1 {
            let config = url.appendingPathComponent("config.plist")
            let text = (try? String(contentsOf: config, encoding: .utf8))?.lowercased() ?? ""
            guard faber_provision_windows_name_v1(text, 1) else {
                return .failure(make(status: "incompatible", platform: "windows", name: "faber-windows", channel: "stable", source: "import",
                                     steps: [], remediation: "UTM bundle is not marked ARM64.", exitCode: 5))
            }
            return .success(WindowsPick(source: "import", location: url.path, sha256: nil, kind: "utm", needsUnattend: false, rejections: []))
        }
        let armNamed = faber_provision_windows_name_v1(name, 1)
        if kind == 2 {
            guard faber_provision_windows_import_v1(false, false, armNamed, hasMagic(url, bytes: [0x28, 0xB5, 0x2F, 0xFD])) == 0 else {
                return .failure(make(status: "incompatible", platform: "windows", name: "faber-windows", channel: "stable", source: "import",
                                     steps: [], remediation: "QCOW2.zst is not an ARM64 zstd image.", exitCode: 5))
            }
            return .success(WindowsPick(source: "import", location: url.path, sha256: try? Self.sha256File(url), kind: "qcow2.zst", needsUnattend: false, rejections: []))
        }
        if kind == 3 {
            guard faber_provision_windows_import_v1(false, false, armNamed, hasMagic(url, bytes: [0x51, 0x46, 0x49, 0xFB])) == 0 else {
                return .failure(make(status: "incompatible", platform: "windows", name: "faber-windows", channel: "stable", source: "import",
                                     steps: [], remediation: "QCOW2 is not an ARM64 image.", exitCode: 5))
            }
            return .success(WindowsPick(source: "import", location: url.path, sha256: try? Self.sha256File(url), kind: "qcow2", needsUnattend: false, rejections: []))
        }
        if kind == 4 {
            let decision = faber_provision_windows_import_v1(false, false, armNamed, ext != "iso" || isISO9660(url))
            guard decision != 3 else {
                return .failure(make(status: "incompatible", platform: "windows", name: "faber-windows", channel: "stable", source: "import",
                                     steps: [], remediation: "ISO/ESD name does not identify ARM64.", exitCode: 5))
            }
            if decision == 4 {
                return .failure(make(status: "incompatible", platform: "windows", name: "faber-windows", channel: "stable", source: "import",
                                     steps: [], remediation: "ISO is missing the CD001 volume descriptor.", exitCode: 5))
            }
            return .success(WindowsPick(source: "import", location: url.path, sha256: try? Self.sha256File(url), kind: ext, needsUnattend: true, rejections: []))
        }
        return .failure(make(status: "usage", platform: "windows", name: "faber-windows", channel: "stable", source: "import",
                             steps: [], remediation: "Import accepts an ARM64 iso, esd, qcow2, qcow2.zst, or UTM bundle.", exitCode: 2))
    }

    // MARK: - Shared helpers

    private func headroomReceipt(platform: String, name: String, channel: String, activeHeavyClones: Int) -> TargetProvisionReceipt? {
        let required = Self.requiredHeadroomBytes(platform: platform, activeHeavyClones: activeHeavyClones)
        let available = availableBytes()
        guard faber_provision_disk_admit_v1(available == required, available > required) else {
            return make(
                status: "infra", platform: platform, name: name, channel: channel, source: "disk-gate", steps: [],
                remediation: "APFS headroom \(available) bytes is below the \(required) byte gate (16 GiB plus heavy clone reservations).",
                exitCode: 3
            )
        }
        return nil
    }

    private func perform(
        _ spec: RuntimeCommandSpec,
        id: String,
        detail: String,
        steps: inout [TargetProvisionStep],
        execute: Bool
    ) -> Bool {
        performDetailed(spec, id: id, detail: detail, steps: &steps, execute: execute).ok
    }

    private func performDetailed(
        _ spec: RuntimeCommandSpec,
        id: String,
        detail: String,
        steps: inout [TargetProvisionStep],
        execute: Bool
    ) -> (ok: Bool, stderrTail: String?) {
        if !execute {
            steps.append(TargetProvisionStep(id: id, detail: detail, command: spec.displayString, state: "planned"))
            return (true, nil)
        }
        do {
            let output = try executor.execute(spec)
            let ok = output.exitCode == 0
            let rawErr = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let redacted = (!ok && !rawErr.isEmpty)
                ? String(SafeSubprocess.defaultStderrRedactor(rawErr).prefix(400))
                : nil
            let stepDetail = redacted.map { "\(detail) (exit \(output.exitCode): \($0))" } ?? detail
            steps.append(TargetProvisionStep(id: id, detail: stepDetail, command: spec.displayString, state: ok ? "done" : "failed"))
            return (ok, redacted)
        } catch {
            let redacted = String(SafeSubprocess.defaultStderrRedactor(error.localizedDescription).prefix(400))
            steps.append(TargetProvisionStep(id: id, detail: "\(detail) (\(redacted))", command: spec.displayString, state: "failed"))
            return (false, redacted)
        }
    }

    private func stageUnattend(from unattend: URL, virtio: URL, to stage: URL, sourceRoot: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: stage.path) { try fm.removeItem(at: stage) }
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        try fm.copyItem(at: unattend, to: stage.appendingPathComponent("Autounattend.xml"))
        try copyDirectory(virtio, to: stage.appendingPathComponent("virtio-win-arm64", isDirectory: true))
        // The runtime invokes the PowerShell agent. C# source is not an executable guest agent.
        let script = sourceRoot.appendingPathComponent("tools/faber-win-agent-ps/faber-win-agent.ps1")
        let agent = stage.appendingPathComponent("faber-win-agent", isDirectory: true)
        try fm.createDirectory(at: agent, withIntermediateDirectories: true)
        try fm.copyItem(at: script, to: agent.appendingPathComponent(script.lastPathComponent))
    }

    private func copyDirectory(_ source: URL, to dest: URL) throws {
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let items = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        for item in items where !item.lastPathComponent.hasPrefix(".") {
            try FileManager.default.copyItem(at: item, to: dest.appendingPathComponent(item.lastPathComponent))
        }
    }

    private func virtioDirectory() -> URL? {
        let candidates = [
            vmRoot.appendingPathComponent("windows/virtio-win-arm64"),
            sourceRoot?.appendingPathComponent("stacks/windows/virtio-win-arm64"),
        ].compactMap { $0 }
        return candidates.first { directoryHasFiles($0) }
    }

    private func virtioRemediation() -> String {
        "Place signed VirtIO ARM64 drivers in \(vmRoot.appendingPathComponent("windows/virtio-win-arm64").path). Faber does not fetch third-party driver mirrors."
    }

    private func directoryHasFiles(_ url: URL) -> Bool {
        guard let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) else { return false }
        return items.contains { !$0.lastPathComponent.hasPrefix(".") }
    }

    private func regularFiles(in directory: URL) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return items.filter { url in
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true && !isSymlink(url)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func isSymlink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    private func readSidecar(for url: URL) -> String? {
        let sidecar = URL(fileURLWithPath: url.path + ".sha256")
        guard let text = try? String(contentsOf: sidecar, encoding: .utf8) else { return nil }
        let token = text.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased() ?? ""
        guard token.count == 64, token.allSatisfy(\.isHexDigit) else { return nil }
        return token
    }

    private func isARM64WindowsName(_ name: String) -> Bool {
        faber_provision_windows_name_v1(name, 2)
    }

    private func isExplicitIntelName(_ name: String) -> Bool {
        faber_provision_windows_name_v1(name, 0)
    }

    private func hasMagic(_ url: URL, bytes: [UInt8]) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: bytes.count), data.count == bytes.count else { return false }
        return [UInt8](data) == bytes
    }

    private func isISO9660(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 0x8006), data.count >= 0x8006 else { return false }
        return data[0x8001..<0x8006] == Data("CD001".utf8)
    }

    private func sanitizedFileName(_ urlString: String) -> String {
        let raw = URL(string: urlString)?.lastPathComponent ?? "Win11_ARM64.img"
        let cleaned = raw.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }
        return cleaned.isEmpty ? "Win11_ARM64.img" : cleaned
    }

    private func defaultName(_ platform: String) -> String {
        switch platform {
        case "linux": return LocalVMManager.defaultVMName(for: .linux)
        case "macos": return MacOSLiveAdapter.defaultVMName
        case "windows", "ios", "android", "harmony": return "faber-\(platform)"
        default: return "playwright"
        }
    }

    private func make(
        status: String,
        platform: String,
        name: String,
        channel: String,
        source: String,
        steps: [TargetProvisionStep],
        rejections: [String] = [],
        artifact: String? = nil,
        sha256: String? = nil,
        remediation: String? = nil,
        exitCode: Int
    ) -> TargetProvisionReceipt {
        TargetProvisionReceipt(
            status: status, platform: platform, name: name, channel: channel, source: source,
            steps: steps, rejections: rejections, artifact: artifact, sha256: sha256,
            remediation: remediation, exitCode: exitCode, checkedAt: clock()
        )
    }

    public static func sha256File(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private extension TargetProvisionReceipt {
    func replacing(name: String, checkedAt: String) -> TargetProvisionReceipt {
        TargetProvisionReceipt(
            status: status, platform: platform, name: name, channel: channel, source: source,
            steps: steps, rejections: rejections, artifact: artifact, sha256: sha256,
            remediation: remediation, exitCode: exitCode, checkedAt: checkedAt
        )
    }
}
