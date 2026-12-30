import FaberDaemonCore
@testable import FaberPluginUICraft
import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("P3 Health & Doctor Onboarding Model")
@MainActor
struct HealthDoctorOnboardingTests {
    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p3-ui-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated private static func sampleReport(
        tier: ReadinessTier = .t1WebFast,
        webStatus: String = AttestationStatus.verifiedLocal.rawValue,
        macStatus: String = AttestationStatus.verifiedRemote.rawValue,
        windowsStatus: String = AttestationStatus.needsSetup.rawValue,
        linuxStatus: String = AttestationStatus.configError.rawValue,
        quarantined: [String] = ["linux"]
    ) -> DoctorReport {
        let now = "2026-12-24T06:00:00Z"
        let platforms: [DoctorPlatformReport] = [
            DoctorPlatformReport(platform: .web, status: webStatus, checkedAt: now, passed: ["browser_revision", "verified_stop"]),
            DoctorPlatformReport(platform: .macos, status: macStatus, transport: "ssh", hostRef: "macmini-runner", attestationScope: "remoteRunner", verifiedLocalTeardown: false, helperVersion: "1.0", checkedAt: now, passed: ["ssh", "helper_ping"]),
            DoctorPlatformReport(platform: .ios, status: AttestationStatus.verifiedLocal.rawValue, checkedAt: now),
            DoctorPlatformReport(platform: .android, status: AttestationStatus.needsSetup.rawValue, checkedAt: now, remediation: "Run faber target provision android"),
            DoctorPlatformReport(platform: .windows, status: windowsStatus, checkedAt: now, remediation: "Run faber target provision windows"),
            DoctorPlatformReport(platform: .linux, status: linuxStatus, checkedAt: now, remediation: "Add libadwaita: \"1.5\""),
            DoctorPlatformReport(platform: .harmony, status: AttestationStatus.incompatible.rawValue, checkedAt: now, remediation: "Upgrade DevEco Studio to 6.1+"),
        ]
        let layers = DoctorLayers(
            daemonIpcShm: DoctorDaemonLayer(
                running: true,
                mode: "daemon",
                cliVersion: "0.5.17",
                daemonVersion: "0.5.17",
                versionDrift: false,
                socketHealthy: true,
                mediaSocketHealthy: true,
                shmHealthy: true,
                reviewShmOrphans: 0,
                writerLeaseOwner: "faberd",
                workbenchStatePolluted: false,
                staleLocks: 0,
                artifactsDirExists: true
            ),
            localVmsAndEmulators: DoctorLocalVMsLayer(
                hostArch: "arm64",
                diskFreeBytes: 80 * 1_073_741_824,
                memoryCeilingBytes: 24 * 1_073_741_824,
                activeVMs: 0,
                verifiedLocal: ["web", "ios"],
                needsSetup: ["android", "windows"],
                detectedTools: ["xcodebuild", "node"]
            ),
            lanRunnersAndHelpers: DoctorLANRunnersLayer(
                configPath: "~/.config/faber/runners.json",
                configExists: true,
                configValid: true,
                configured: 1,
                reachable: 1,
                warmHelpers: [DoctorWarmHelperSummary(platform: "macos", status: "ready", hostRef: "macmini-runner", version: "1.0", latencyMs: 12)]
            ),
            aiProviders: DoctorAILayer(configured: 0, optional: true, status: "not_configured"),
            projectAndErrors: DoctorProjectErrorsLayer(
                activeProject: DoctorActiveProjectSummary(
                    path: "/tmp/sample/faber.yaml",
                    projectId: "sample",
                    projectName: "Sample",
                    loadStatus: quarantined.isEmpty ? "ok" : "partial",
                    readyTargets: 6,
                    declaredPlatforms: ["macos", "ios", "android", "windows", "linux", "harmony", "web"],
                    quarantined: quarantined,
                    warnings: ["web_port_mismatch"]
                ),
                recentErrors: [
                    DoctorDedupedError(
                        fingerprint: "win-exit-1",
                        code: "-32003",
                        count: 3,
                        title: "Windows helper exited",
                        summary: "Access denied loading UIAutomation assembly.",
                        lastSeenAt: "2026-12-24T05:59:00Z",
                        platform: "windows"
                    ),
                ]
            )
        )
        return DoctorReport(
            ok: false,
            exitCode: 3,
            status: "DEGRADED",
            readinessTier: tier,
            checkedAt: now,
            layers: layers,
            platforms: platforms,
            transport: "local",
            coverage: ["verified": 3, "requested": 7],
            sourceDigests: [:],
            remediation: [],
            findings: ["CONFIG_LINUX_MISSING_LIBADWAITA"]
        )
    }

    @Test("Quick check pills and Host Window safety indicator reflect live state")
    func quickCheckAndHostWindowPill() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let report = Self.sampleReport()
        let model = HealthDoctorModel(
            daemonPaths: DaemonPaths(rootURL: dir),
            initialReport: report,
            allowHostWindow: false,
            isFixtureBacked: true
        )
        let pills = model.quickCheckPills
        #expect(pills.count == 3)
        #expect(pills[0].label == "Web" && pills[0].detail == "Ready" && pills[0].tone == .ready)
        #expect(pills[1].label == "Local Runtimes" && pills[1].detail == "2 ready")
        #expect(pills[2].label == "LAN Fleet" && pills[2].detail == "1/1 online" && pills[2].tone == .remote)
        #expect(model.toolbarLabel == "2 Issues")
        #expect(model.shouldShowChecklistBanner == true)

        model.allowHostWindow = true
        #expect(model.toolbarLabel == "Host Window")
        #expect(model.toolbarTone == .warning)

        model.dismissChecklistBanner()
        #expect(model.shouldShowChecklistBanner == false)

        let unscanned = HealthDoctorModel(
            daemonPaths: DaemonPaths(rootURL: dir),
            initialReport: nil,
            allowHostWindow: false,
            isFixtureBacked: true
        )
        #expect(unscanned.toolbarLabel == "Setup & Health")
    }

    @Test("Target readiness mapping separates remote, setup, config warning, degraded, and incompatible")
    func targetReadinessMapping() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let report = Self.sampleReport()
        let quarantined: [FaberPlatform: ManifestDiagnostic] = [
            .linux: ManifestDiagnostic(
                code: "CONFIG_LINUX_MISSING_LIBADWAITA",
                platform: .linux,
                message: "Missing libadwaita.",
                remediation: "Add libadwaita: \"1.5\""
            ),
        ]

        func target(_ id: String, _ platform: FaberPlatform, session: String? = nil, runtime: String? = nil) -> WorkbenchTargetState {
            WorkbenchTargetState(
                id: id,
                platform: platform,
                deviceClass: .desktop,
                posture: nil,
                declaredFoldablePostures: [],
                viewport: [1280, 800],
                sessionId: session,
                epoch: 0,
                captureKind: .continuousVideo,
                statusWord: session == nil ? .offline : .live,
                isApplying: false,
                isAsleep: false,
                lastGoodFrame: nil,
                fallbackImagePath: nil,
                frameGeneration: 0,
                frameSeq: 0,
                latestObservation: nil,
                contrastReport: nil,
                auditReceipt: nil,
                runtimeStatus: runtime
            )
        }

        #expect(HealthDoctorModel.readinessKind(for: target("web", .web, session: "s-1"), quarantined: quarantined, doctorReport: report) == .live)
        #expect(HealthDoctorModel.readinessKind(for: target("web", .web), quarantined: quarantined, doctorReport: report) == .ready)
        #expect(HealthDoctorModel.readinessKind(for: target("mac", .macos), quarantined: quarantined, doctorReport: report) == .remoteReady)
        #expect(HealthDoctorModel.readinessKind(for: target("win", .windows), quarantined: quarantined, doctorReport: report) == .needsSetup)
        #expect(HealthDoctorModel.readinessKind(for: target("linux", .linux), quarantined: quarantined, doctorReport: report) == .configWarning)
        #expect(HealthDoctorModel.readinessKind(for: target("harmony", .harmony), quarantined: quarantined, doctorReport: report) == .incompatible)
        #expect(HealthDoctorModel.readinessKind(for: target("android", .android, runtime: "DEGRADED"), quarantined: quarantined, doctorReport: report) == .degraded)
        #expect(HealthDoctorModel.readinessKind(for: target("unknown", .android), quarantined: [:], doctorReport: nil) == .offline)
    }

    @Test("Cloud AI save stores key strictly in Keychain and clears plaintext input")
    func cloudAIKeychainIsolation() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let keychainBackend = InMemoryFaberKeychainBackend()
        let keychain = FaberKeychainStore(backend: keychainBackend)
        let configURL = dir.appendingPathComponent("ai-providers.json")
        let aiService = AIProviderService(
            daemonRoot: dir,
            store: AIProviderStore(fileURL: configURL),
            scanner: AIProviderScanner(endpoints: [], cliBinaries: []),
            keychain: keychain
        )
        let model = HealthDoctorModel(
            daemonPaths: DaemonPaths(rootURL: dir),
            aiService: aiService,
            isFixtureBacked: true
        )
        let fakeSecret = ["sk", "unit", "placeholder", "0123456789abcdef"].joined(separator: "-")
        model.allowCloudAI = true
        model.cloudKind = .anthropic
        model.cloudProviderID = "my-claude"
        model.cloudAPIKey = fakeSecret
        await model.saveCloudAIProvider()

        #expect(model.cloudAPIKey.isEmpty)
        #expect(model.aiConfigured.count == 1)
        #expect(model.aiConfigured[0].keychainRef == "ai.my-claude")
        let rawJSON = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!rawJSON.contains(fakeSecret))
        #expect(keychainBackend.storedAccounts(for: FaberKeychainStore.aiServiceName) == ["ai.my-claude"])
    }

    @Test("Project safe fix triggers repair runner and reload callback")
    func projectSafeFixReload() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var calls: [(String, Bool)] = []
            func record(_ path: String, _ repair: Bool) {
                lock.withLock { calls.append((path, repair)) }
            }
            func snapshot() -> [(String, Bool)] {
                lock.withLock { calls }
            }
        }
        let recorder = Recorder()
        let model = HealthDoctorModel(
            daemonPaths: DaemonPaths(rootURL: dir),
            doctorRunner: { _ in Self.sampleReport(tier: .t2PartialNative, linuxStatus: AttestationStatus.verifiedLocal.rawValue, quarantined: []) },
            environmentRunner: { EnvironmentScanReport(hostArch: "arm64", diskFreeBytes: 0, memoryCeilingBytes: 0, virtualizationSupported: true, artifacts: [], readyPlatforms: [], partialPlatforms: [], missingPlatforms: [], totalEstimatedDownloadBytes: 0, scannedAt: "2026-12-24T06:00:00Z") },
            projectRunner: { path, repair in
                recorder.record(path, repair)
                return ProjectOnboardReport(
                    repoPath: path,
                    faberYamlPath: "\(path)/faber.yaml",
                    exists: true,
                    loadStatus: repair ? "ok" : "partial",
                    quarantinedPlatforms: repair ? [] : ["linux"],
                    findings: [],
                    discoveredTargets: [],
                    hasChanges: !repair,
                    diffPreview: repair ? "" : "+ libadwaita: \"1.5\"",
                    proposedYaml: "platforms:\n  linux:\n    gtk: \"4.16\"\n    libadwaita: \"1.5\"\n",
                    wroteFile: repair,
                    backupPath: repair ? "\(path)/.backup" : nil,
                    currentYaml: "platforms:\n  linux:\n    gtk: \"4.16\"\n"
                )
            },
            isFixtureBacked: true
        )
        var reloaded = false
        model.onProjectFixed = { reloaded = true }
        await model.applyProjectSafeFix(at: "/tmp/demo-repo")

        #expect(reloaded == true)
        let calls = recorder.snapshot()
        #expect(calls.count == 1)
        #expect(calls[0].0 == "/tmp/demo-repo")
        #expect(calls[0].1 == true)
        #expect(model.projectReport?.wroteFile == true)
    }

    @Test("HealthDoctorModel switches connection modes, manages LAN machines, and saves provision settings")
    func machinesManagementAndProvisionPersistence() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let machinesURL = dir.appendingPathComponent("machines.json")
        let model = HealthDoctorModel(
            daemonPaths: DaemonPaths(rootURL: dir),
            machinesConfigURL: machinesURL,
            initialReport: Self.sampleReport(),
            isFixtureBacked: true
        )

        model.newMachineID = "mini-gui-test"
        model.newMachineName = "GUI Test Mini"
        model.newMachineHost = "mini-gui.example.test"
        model.newMachinePlatforms = [.macos, .ios]
        model.newMachineSetActive = true
        await model.addLANMachine()

        #expect(model.allLANMachines.contains { $0.id == "mini-gui-test" })
        #expect(model.machinesDocument.platformConfig(for: .macos).activeMode == .lanSSH)
        #expect(model.machinesDocument.resolvedSSHHost(for: .macos) == "mini-gui.example.test")

        model.setPlatformMode(.macos, mode: .localVM, vmName: "faber-macos-ui")
        #expect(model.machinesDocument.platformConfig(for: .macos).activeMode == .localVM)
        #expect(model.machinesDocument.platformConfig(for: .macos).provision.vmName == "faber-macos-ui")

        model.updateProvisionDraft(for: .windows) { draft in
            draft.virtioDriversPath = "/drivers/virtio-arm64.iso"
            draft.goldenCacheHost = "cache.example.test"
            draft.cpuCores = 6
        }
        model.saveProvisionSettings(for: .windows)

        let reloaded = try MachinesRegistry.load(from: machinesURL)
        #expect(reloaded.document.platformConfig(for: .windows).provision.virtioDriversPath == "/drivers/virtio-arm64.iso")
        #expect(reloaded.document.platformConfig(for: .windows).provision.goldenCacheHost == "cache.example.test")
        #expect(reloaded.document.platformConfig(for: .windows).provision.cpuCores == 6)

        model.removeMachine(id: "mini-gui-test")
        #expect(model.allLANMachines.isEmpty)
        #expect(model.machinesDocument.platformConfig(for: .ios).activeMode == .localNative)
    }

    private nonisolated static func emptyScanReport() -> EnvironmentScanReport {
        EnvironmentScanReport(
            hostArch: "arm64",
            diskFreeBytes: 100_000_000_000,
            memoryCeilingBytes: 16_000_000_000,
            virtualizationSupported: true,
            artifacts: [],
            readyPlatforms: [],
            partialPlatforms: [],
            missingPlatforms: [],
            totalEstimatedDownloadBytes: 0,
            scannedAt: "2026-12-24T00:00:00Z"
        )
    }

    @Test("HealthDoctorModel refreshFast and runSafeFixes succeed while live faberd holds writer.lock")
    func healthDoctorModelSucceedsWhileDaemonHoldsWriterLease() async throws {
        let daemonRoot = URL(fileURLWithPath: "/tmp/faber-hdm-lease-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: daemonRoot) }
        let daemonPaths = DaemonPaths(rootURL: daemonRoot)
        let service = try FaberDaemonService(paths: daemonPaths)
        try service.start()
        defer { service.stop() }

        let model = HealthDoctorModel(
            daemonPaths: daemonPaths,
            environmentRunner: { Self.emptyScanReport() },
            isFixtureBacked: true
        )

        await model.refreshFast()
        #expect(model.errorMessage == nil)
        #expect(model.doctorReport?.layers?.daemonIpcShm?.running == true)
        #expect(model.doctorReport?.layers?.daemonIpcShm?.writerLeaseOwner == "faberd")

        await model.runSafeFixes()
        #expect(model.errorMessage == nil)
        #expect(model.doctorReport?.fixesApplied.contains { $0.id == "preserve-active-daemon-ledger" && $0.applied } == true)

        await model.verifyPlatform(.web)
        #expect(model.errorMessage == nil)
        #expect(model.doctorReport?.platforms.contains { $0.platform == .web } == true)
    }

    @Test("HealthDoctorModel routes thrown Errors through FaberErrorCatalog in plain English")
    func healthDoctorModelFormatsErrorsViaCatalog() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = HealthDoctorModel(
            daemonPaths: DaemonPaths(rootURL: dir),
            doctorRunner: { _ in
                throw SQLiteLedger.Failure.writerLeaseHeld(path: dir.appendingPathComponent("faber.db").path)
            },
            environmentRunner: { Self.emptyScanReport() },
            isFixtureBacked: true
        )

        await model.runSafeFixes()
        let err = try #require(model.errorMessage)
        #expect(!err.contains("couldn't be completed"))
        #expect(err.contains("faberd"))
    }

    @Test("Transient environment.scan failure banner clears on subsequent successful refresh without clobbering unrelated messages")
    func transientEnvironmentScanFailureClearsOnRetry() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        final class ToggleBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _shouldFail = true
            var shouldFail: Bool {
                get { lock.withLock { _shouldFail } }
                set { lock.withLock { _shouldFail = newValue } }
            }
        }
        let toggle = ToggleBox()
        let model = HealthDoctorModel(
            daemonPaths: DaemonPaths(rootURL: dir),
            doctorRunner: { _ in Self.sampleReport(tier: .t1WebFast, linuxStatus: AttestationStatus.needsSetup.rawValue, quarantined: []) },
            environmentRunner: { toggle.shouldFail ? nil : Self.emptyScanReport() },
            isFixtureBacked: true
        )

        // First refresh fails environment.scan -> sets unavailable banner & keeps environmentScan nil.
        await model.refreshFast()
        #expect(model.environmentScan == nil)
        #expect(model.statusMessage == HealthDoctorModel.environmentScanUnavailableMessage)

        // Subsequent successful refresh clears the stale unavailable banner and populates environmentScan.
        toggle.shouldFail = false
        await model.refreshFast()
        #expect(model.environmentScan != nil)
        #expect(model.statusMessage == nil)

        // Unrelated status message stays intact across successful environment.scan refresh.
        model.statusMessage = "Unrelated operator note."
        await model.refreshFast()
        #expect(model.statusMessage == "Unrelated operator note.")
    }
}
