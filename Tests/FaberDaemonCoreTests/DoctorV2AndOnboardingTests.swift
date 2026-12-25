import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("P1 Unified 5-Layer Doctor v2 & OnboardingState Contract (#2965)")
struct DoctorV2AndOnboardingTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("faber-p1-\(UUID().uuidString)")
    private var paths: DaemonPaths { DaemonPaths(rootURL: root) }
    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    private struct FakeRemoteProber: RemoteRunnerProber {
        let handler: @Sendable (FaberPlatform, String) -> RemoteRunnerProbeResult
        func probe(platform: FaberPlatform, host: String, timeoutSeconds: TimeInterval) -> RemoteRunnerProbeResult {
            handler(platform, host)
        }
    }

    private struct FakeAIProber: LocalAIProber {
        let servers: [DoctorAIProviderSummary]
        func probeLoopback() -> [DoctorAIProviderSummary] { servers }
    }

    private func writeRunners(macHost: String?, winHost: String? = nil) throws {
        let dir = paths.runnersConfigURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var runners: [String: [String: Any]] = [:]
        if let macHost {
            runners["macos"] = ["transport": "ssh", "host": macHost, "enabled": true]
        }
        if let winHost {
            runners["windows"] = ["transport": "ssh", "host": winHost, "enabled": true]
        }
        let data = try JSONSerialization.data(withJSONObject: ["schemaVersion": "1.0", "runners": runners], options: [.sortedKeys])
        try data.write(to: paths.runnersConfigURL, options: .atomic)
    }

    @Test("Default fast doctor emits all 5 layers read-only in < 3s without booting VMs")
    func fiveLayerFastDoctor() throws {
        defer { cleanup() }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let projectDir = root.appendingPathComponent("mochie-fixture")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let yaml = """
        version: 1
        project: { id: mochie, name: Mochie }
        platforms:
          linux: { gtk: "4.16" }
          web: { baseline: "2025", wcag: "2.2" }
        targets:
          linux-gnome: { platform: linux, app: linux/mochie }
          web: { platform: web, app: "http://127.0.0.1:4173" }
        """
        try Data(yaml.utf8).write(to: projectDir.appendingPathComponent("faber.yaml"))

        let ai = FakeAIProber(servers: [
            DoctorAIProviderSummary(id: "ollama", kind: "ollama", execution: "local_self_hosted", reachable: true, endpoint: "http://127.0.0.1:11434/api/tags", modelCount: 2)
        ])
        let doctor = try RuntimeDoctor(
            paths: paths,
            remoteProber: FakeRemoteProber { _, _ in RemoteRunnerProbeResult(reachable: false) },
            aiProber: ai
        )
        let report = try doctor.diagnose(DoctorOptions(projectDir: projectDir.path))
        #expect(report.schemaVersion == 2)
        #expect(report.mode == "fast")
        #expect(report.durationMs < 3_000)
        #expect(report.layers?.daemonIpcShm != nil)
        #expect(report.layers?.localVmsAndEmulators != nil)
        #expect(report.layers?.lanRunnersAndHelpers != nil)
        #expect(report.layers?.aiProviders?.status == "local_detected")
        #expect(report.layers?.aiProviders?.optional == true)
        #expect(report.layers?.projectAndErrors?.activeProject?.loadStatus == "partial")
        #expect(report.layers?.projectAndErrors?.activeProject?.quarantined == ["linux"])
        #expect(report.recommendedActions.contains { $0.id == "repair-linux" })
    }

    @Test("SSH runner attestation reports VERIFIED_REMOTE with verifiedLocalTeardown=false (never UNKNOWN)")
    func sshVerifiedRemoteAttestation() throws {
        defer { cleanup() }
        try writeRunners(macHost: "lan-mac-mini.local", winHost: "lan-win-box.local")
        let prober = FakeRemoteProber { platform, host in
            if platform == .macos {
                return RemoteRunnerProbeResult(reachable: true, osName: "Darwin", helperVersion: "1.2", latencyMs: 14, consoleUser: "builder")
            }
            return RemoteRunnerProbeResult(reachable: true, osName: "Windows", helperVersion: nil, latencyMs: 22)
        }
        let doctor = try RuntimeDoctor(
            paths: paths,
            remoteProber: prober,
            aiProber: FakeAIProber(servers: [])
        )
        let macReport = try doctor.run(platform: .macos, deep: true)
        #expect(macReport.ok == true)
        #expect(macReport.exitCode == 0)
        #expect(macReport.platforms[0].status == "VERIFIED_REMOTE")
        #expect(macReport.platforms[0].attestationScope == "remoteRunner")
        #expect(macReport.platforms[0].verifiedLocalTeardown == false)
        #expect(macReport.platforms[0].helperVersion == "1.2")
        #expect(macReport.platforms[0].checksPassed == ["ssh", "helper_ping"])

        // Ledger MUST NOT mark VERIFIED_REMOTE as local "VERIFIED"
        let ledger = try SQLiteLedger(url: paths.databaseURL, readOnly: true)
        #expect(try ledger.runtimeCapability(.macos, includePending: true)?.status == "VERIFIED_REMOTE")

        // Reachable SSH without helper reports DEGRADED (not VERIFIED_REMOTE and not local teardown).
        let winReport = try doctor.run(platform: .windows, deep: true)
        #expect(winReport.ok == false)
        #expect(winReport.exitCode == 3)
        #expect(winReport.platforms[0].status == "DEGRADED")
        #expect(winReport.platforms[0].verifiedLocalTeardown == false)
        #expect(winReport.platforms[0].checksPending == ["helper_ping"])
    }

    @Test("Safe --fix creates artifacts dir, backs up polluted temp workbench-state, and clears stale locks")
    func doctorSafeFixes() throws {
        defer { cleanup() }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stateURL = root.appendingPathComponent(WorkbenchStateStore.fileName)
        _ = try WorkbenchStateStore.publish(
            manifestPath: "/var/folders/ab/cd/T/test-run/faber.yaml",
            source: "test",
            to: stateURL
        )
        let staleLock = root.appendingPathComponent("orphan.stale.lock")
        try Data().write(to: staleLock)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-600)],
            ofItemAtPath: staleLock.path
        )

        let doctor = try RuntimeDoctor(
            paths: paths,
            remoteProber: FakeRemoteProber { _, _ in RemoteRunnerProbeResult(reachable: false) },
            aiProber: FakeAIProber(servers: [])
        )
        let before = try doctor.diagnose(DoctorOptions(layer: .daemon))
        #expect(before.layers?.daemonIpcShm?.workbenchStatePolluted == true)
        #expect(before.layers?.daemonIpcShm?.staleLocks == 1)

        let after = try doctor.diagnose(DoctorOptions(layer: .daemon, fix: true))
        #expect(FileManager.default.fileExists(atPath: paths.artifactsURL.path))
        #expect(!FileManager.default.fileExists(atPath: stateURL.path))
        #expect(!FileManager.default.fileExists(atPath: staleLock.path))
        #expect(after.fixesApplied.contains { $0.id == "clear-temp-workbench-state" && $0.applied && $0.backupPath != nil })
        #expect(after.layers?.daemonIpcShm?.workbenchStatePolluted == false)
    }

    @Test("Diagnostic --bundle redacts secrets, Bearer tokens, and private IPs and passes secret regex scan")
    func bundleSecretRedaction() throws {
        defer { cleanup() }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let synthHost = ["mac", "mini"].joined(separator: "-") + ".internal"
        let synthLanA = ["192", "168", "1", "42"].joined(separator: ".")
        let synthLanB = ["10", "0", "0", "9"].joined(separator: ".")
        let synthBearer = "supersecret123456"
        let synthAuthHeader = ["Bearer", synthBearer].joined(separator: " ")
        let synthOpenAIKey = ["sk", "proj1234567890abcdef"].joined(separator: "-")
        let synthGitHubToken = ["ghp", "1234567890abcdefghij"].joined(separator: "_")
        let synthPass = "hunter2"
        let leaky = DoctorReport(
            ok: false,
            exitCode: 3,
            status: "DEGRADED",
            checkedAt: "2026-12-24T01:00:00Z",
            platforms: [
                DoctorPlatformReport(
                    platform: .macos,
                    status: "DEGRADED",
                    transport: "ssh",
                    hostRef: synthHost,
                    attestationScope: "remoteRunner",
                    verifiedLocalTeardown: false,
                    checkedAt: "2026-12-24T01:00:00Z",
                    remediation: "Failed contacting \(synthLanA) with \(synthAuthHeader) and \(synthOpenAIKey) and password=\(synthPass)"
                )
            ],
            transport: "ssh",
            coverage: ["verified": 0, "requested": 1],
            sourceDigests: [:],
            remediation: ["Token \(synthGitHubToken) leaked near \(synthLanB)"],
            findings: []
        )
        let bundleURL = root.appendingPathComponent("bundle.json")
        _ = try DoctorBundleRedactor.writeBundle(leaky, to: bundleURL, anonymize: true)
        let text = try String(contentsOf: bundleURL, encoding: .utf8)
        #expect(!text.contains(synthBearer))
        #expect(!text.contains(synthOpenAIKey))
        #expect(!text.contains(synthGitHubToken))
        #expect(!text.contains(synthPass))
        #expect(!text.contains(synthLanA))
        #expect(!text.contains(synthLanB))
        #expect(!text.contains(synthHost))
        #expect(text.contains("<lan-runner-1>"))
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for regex in DoctorBundleRedactor.secretScanPatterns() {
            #expect(regex.firstMatch(in: text, range: range) == nil, "Unredacted pattern matched: \(regex.pattern)")
        }
    }

    @Test("OnboardingService reuses RuntimeDoctor probes and persists 0600 OnboardingState")
    func onboardingServiceReusesDoctorAndPersists() throws {
        defer { cleanup() }
        let counter = Mutex(0)
        try writeRunners(macHost: "lan-mac.local")
        let prober = FakeRemoteProber { _, _ in
            counter.withLock { $0 += 1 }
            return RemoteRunnerProbeResult(reachable: true, osName: "Darwin", helperVersion: "1.0", latencyMs: 9, consoleUser: "builder")
        }
        let doctor = try RuntimeDoctor(
            paths: paths,
            remoteProber: prober,
            aiProber: FakeAIProber(servers: [])
        )
        let service = try OnboardingService(paths: paths, doctor: doctor, cliVersion: "0.5.4")

        // Dry run must not persist onboarding-state.json
        let dryRun = try service.apply(OnboardApplyRequest(dryRun: true))
        #expect(dryRun.data.state.step(.healthVerify).status == .planned)
        #expect(!FileManager.default.fileExists(atPath: OnboardingStateStore.fileURL(for: paths).path))
        #expect(counter.withLock { $0 } == 1)

        // Real scan persists mode 0600 state reusing same remote prober.
        let scanned = try service.scan(projectDir: nil, includeLAN: true, includeAI: true)
        #expect(scanned.data.doctor.platforms.first(where: { $0.platform == .macos })?.status == "VERIFIED_REMOTE")
        #expect(scanned.readinessTier >= .t2PartialNative)
        #expect(counter.withLock { $0 } == 2)

        let stateURL = OnboardingStateStore.fileURL(for: paths)
        let attrs = try FileManager.default.attributesOfItem(atPath: stateURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
        let loaded = try #require(try OnboardingStateStore.readIfPresent(paths: paths))
        #expect(loaded.schemaVersion == 1)
        #expect(loaded.faberVersion == "0.5.4")
        #expect(loaded.step(.lanRunners).pairedCount == 1)
    }

    @Test("Layer 5 deduplicates identical errors by (platform, code) with counts")
    func projectLayerDeduplicatesErrors() throws {
        defer { cleanup() }
        let wall = LiveWallStateStore(fileURL: root.appendingPathComponent("live-wall-state.json"))
        try wall.update { state in
            state.errorHistory = [
                LiveErrorHistoryEntry(timestamp: "2026-12-24T01:00:01Z", platform: .windows, source: "daemon", action: "capture", message: "Desktop guest command failed (exit 1): Access denied"),
                LiveErrorHistoryEntry(timestamp: "2026-12-24T01:00:05Z", platform: .windows, source: "daemon", action: "capture", message: "Desktop guest command failed (exit 1): Access denied again"),
                LiveErrorHistoryEntry(timestamp: "2026-12-24T01:00:03Z", platform: .web, source: "daemon", action: "open", message: "ERR_CONNECTION_REFUSED http://127.0.0.1:4173"),
            ]
        }
        let doctor = try RuntimeDoctor(
            paths: paths,
            remoteProber: FakeRemoteProber { _, _ in RemoteRunnerProbeResult(reachable: false) },
            aiProber: FakeAIProber(servers: [])
        )
        let report = try doctor.diagnose(DoctorOptions(layer: .project))
        let errors = report.layers?.projectAndErrors?.recentErrors ?? []
        let winError = try #require(errors.first { $0.platform == "windows" })
        #expect(winError.count == 2)
        #expect(winError.lastSeenAt == "2026-12-24T01:00:05Z")
    }

    @Test("RuntimeDoctor.diagnose(fix: true) and deep probes succeed while live faberd holds writer.lock")
    func doctorDiagnoseAndFixWhileDaemonHoldsWriterLease() throws {
        let daemonRoot = URL(fileURLWithPath: "/tmp/faber-doc-lease-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: daemonRoot) }
        let daemonPaths = DaemonPaths(rootURL: daemonRoot)
        let service = try FaberDaemonService(paths: daemonPaths)
        try service.start()
        defer { service.stop() }

        let stateURL = daemonRoot.appendingPathComponent(WorkbenchStateStore.fileName)
        _ = try WorkbenchStateStore.publish(
            manifestPath: "/var/folders/ab/cd/T/polluted-run/faber.yaml",
            source: "test",
            to: stateURL
        )

        let doctor = try RuntimeDoctor(
            paths: daemonPaths,
            remoteProber: FakeRemoteProber { _, _ in RemoteRunnerProbeResult(reachable: false) },
            aiProber: FakeAIProber(servers: [])
        )
        let fast = try doctor.diagnose(DoctorOptions(deep: false, fix: false))
        #expect(fast.layers?.daemonIpcShm?.running == true)
        #expect(fast.layers?.daemonIpcShm?.writerLeaseOwner == "faberd")

        let fixed = try doctor.diagnose(DoctorOptions(deep: false, fix: true))
        #expect(fixed.fixesApplied.contains { $0.id == "clear-temp-workbench-state" && $0.applied })
        #expect(fixed.fixesApplied.contains { $0.id == "preserve-active-daemon-ledger" && $0.applied })
        #expect(!FileManager.default.fileExists(atPath: stateURL.path))

        let deep = try doctor.diagnose(DoctorOptions(platform: .web, deep: true, fix: false))
        #expect(deep.platforms.count == 1)
        #expect(deep.platforms[0].platform == .web)
    }

    @Test("RuntimeDoctor.diagnose(fix: true, deep: true) skips writer.lock cleanly when external lease is held")
    func doctorDiagnoseSkipsContendedWriterLeaseWithoutThrowing() throws {
        defer { cleanup() }
        let lease = try DaemonWriterLease(databaseURL: paths.databaseURL)
        defer { lease.release() }

        let doctor = try RuntimeDoctor(
            paths: paths,
            remoteProber: FakeRemoteProber { _, _ in RemoteRunnerProbeResult(reachable: false) },
            aiProber: FakeAIProber(servers: [])
        )
        let fixed = try doctor.diagnose(DoctorOptions(deep: false, fix: true))
        #expect(fixed.fixesApplied.contains { $0.id == "preserve-active-daemon-ledger" && $0.applied })

        let deepFallback = try doctor.diagnose(DoctorOptions(platform: .web, deep: true, fix: false))
        #expect(deepFallback.findings.contains("daemon.writer_lease_held"))

        let allCases: [SQLiteLedger.Failure] = [
            .sqlite("database is locked"),
            .invalidSession,
            .corruptRecord,
            .readOnly,
            .writerLeaseHeld(path: paths.databaseURL.path),
        ]
        for failure in allCases {
            let localized = failure.localizedDescription
            #expect(!localized.isEmpty)
            #expect(!localized.contains("couldn't be completed"))
            #expect(!localized.contains("SQLiteLedger.Failure error"))
        }
        let desc = SQLiteLedger.Failure.writerLeaseHeld(path: paths.databaseURL.path).localizedDescription
        #expect(desc.contains("writer lease"))
        let catalog = FaberErrorCatalog.describe(SQLiteLedger.Failure.writerLeaseHeld(path: paths.databaseURL.path))
        #expect(catalog.code == "WRITER_LEASE_HELD")
        #expect(catalog.title == "Daemon owns active ledger")
    }

    @Test("DefaultRemoteRunnerProber.probeCommand uses PowerShell EncodedCommand for Windows and probes Linux capture tools")
    func remoteRunnerProbeCommandsForWindowsAndLinux() throws {
        let winCmd = DefaultRemoteRunnerProber.probeCommand(for: .windows)
        let prefix = "powershell.exe -NoProfile -NonInteractive -EncodedCommand "
        #expect(winCmd.hasPrefix(prefix))
        #expect(!winCmd.contains("cmd /c"))

        let encoded = String(winCmd.dropFirst(prefix.count))
        let decoded = try #require(WindowsLiveAdapter.decodePowerShellCommand(encoded))
        #expect(decoded.contains("faber-win-agent.ps1"))
        #expect(decoded.contains("Write-Output 'Windows'"))
        #expect(decoded.contains("helper:1.0"))
        #expect(decoded.contains("helper:missing"))

        let linuxCmd = DefaultRemoteRunnerProber.probeCommand(for: .linux)
        for tool in ["grim", "import", "scrot", "gnome-screenshot", "limactl"] {
            #expect(linuxCmd.contains("command -v \(tool)"))
        }
        #expect(linuxCmd.contains("helper:1.0"))
        #expect(linuxCmd.contains("helper:missing"))
        #expect(!linuxCmd.hasSuffix("&& echo helper:missing"))
    }
}
