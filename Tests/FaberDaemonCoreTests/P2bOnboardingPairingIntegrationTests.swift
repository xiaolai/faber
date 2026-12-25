import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("P2b OnboardingService Pairing & Unified Doctor Integration (#3001)")
struct P2bOnboardingPairingIntegrationTests {
    private final class StubExecutor: RuntimeCommandExecutor, @unchecked Sendable {
        let handler: @Sendable (RuntimeCommandSpec) -> RuntimeCommandOutput
        init(_ handler: @escaping @Sendable (RuntimeCommandSpec) -> RuntimeCommandOutput) {
            self.handler = handler
        }
        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            handler(spec)
        }
    }

    private struct FakeRemoteProber: RemoteRunnerProber {
        func probe(platform: FaberPlatform, host: String, timeoutSeconds: TimeInterval) -> RemoteRunnerProbeResult {
            RemoteRunnerProbeResult(reachable: true, osName: "Darwin", helperVersion: "1.0", latencyMs: 12, consoleUser: platform == .macos ? "builder" : nil)
        }
    }

    private struct FakeAIProber: LocalAIProber {
        func probeLoopback() -> [DoctorAIProviderSummary] { [] }
    }

    private struct EmptyBonjour: BonjourPeerBrowsing {
        func browse(serviceTypes: [String], timeoutSeconds: TimeInterval) -> [DiscoveredPeer] {
            [DiscoveredPeer(id: "bonjour:mini", displayName: "Mini", host: "mini.example.test", source: .bonjour, services: ["_ssh._tcp"])]
        }
    }

    @Test("OnboardingService.pair writes isolated runners.json and reports VERIFIED_REMOTE via RuntimeDoctor")
    func pairWritesIsolatedAndDoctorVerifiesRemote() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p2b-int-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let paths = DaemonPaths(rootURL: root)
        let runnersURL = OnboardingService.resolvedRunnersConfigURL(for: paths)
        #expect(runnersURL.path.hasPrefix(root.path))

        let doctor = try RuntimeDoctor(
            paths: paths,
            remoteProber: FakeRemoteProber(),
            aiProber: FakeAIProber()
        )
        let discovery = LANDiscoveryService(
            bonjourBrowser: EmptyBonjour(),
            tailscaleScanner: TailscalePeerScanner(executor: StubExecutor { _ in RuntimeCommandOutput(exitCode: 127) })
        )
        let pairing = RemotePairingService(
            executor: StubExecutor { _ in
                RuntimeCommandOutput(exitCode: 0, stdoutString: """
                OS=Darwin
                OSVER=26.2
                ARCH=arm64
                TOOL=tart
                HELPER_MACOS=1.0
                """)
            },
            runnersConfigURL: runnersURL
        )
        let service = try OnboardingService(
            paths: paths,
            doctor: doctor,
            cliVersion: "0.5.4",
            discoveryService: discovery,
            pairingService: pairing
        )

        let emptySSH = root.appendingPathComponent("empty-ssh-config")
        let discovered = try service.pair(
            discover: true,
            host: nil,
            dryRun: true,
            discoveryOptions: LANDiscoveryOptions(includeBonjour: true, includeSSHConfig: false, includeTailscale: true, sshConfigURL: emptySSH)
        )
        #expect(discovered.ok == true)
        #expect(discovered.data.discoveredPeers?.map(\.host) == ["mini.example.test"])
        #expect(!FileManager.default.fileExists(atPath: runnersURL.path))

        let paired = try service.pair(
            discover: false,
            host: "mini.example.test",
            platforms: ["macos"],
            installHelpers: false,
            dryRun: false
        )
        #expect(paired.ok == true)
        #expect(paired.exitCode == 0)
        #expect(paired.data.pairing?.attestationStatus == "VERIFIED_REMOTE")
        #expect(paired.data.pairing?.verifiedLocalTeardown == false)
        #expect(FileManager.default.fileExists(atPath: runnersURL.path))

        let macDoctor = try #require(paired.data.doctor.platforms.first { $0.platform == .macos })
        #expect(macDoctor.status == "VERIFIED_REMOTE")
        #expect(macDoctor.attestationScope == "remoteRunner")
        #expect(macDoctor.verifiedLocalTeardown == false)
    }

    @Test("Bug #2: onboard pair without --platforms preserves local_native ios/web while activating macos lan_ssh")
    func pairWithoutPlatformsPreservesLocalNative() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bug2-pair-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let machinesURL = root.appendingPathComponent("machines.json")
        let initial = MachinesConfigDocument.defaultDocument(now: "2026-12-25T00:00:00Z")
        try MachinesRegistry.saveDocument(initial, to: machinesURL)

        let paths = DaemonPaths(rootURL: root)
        let doctor = try RuntimeDoctor(
            paths: paths,
            remoteProber: FakeRemoteProber(),
            aiProber: FakeAIProber()
        )
        let pairing = RemotePairingService(
            executor: StubExecutor { _ in
                RuntimeCommandOutput(exitCode: 0, stdoutString: """
                OS=Darwin
                OSVER=26.2
                ARCH=arm64
                TOOL=xcodebuild
                TOOL=simctl
                TOOL=node
                TOOL=playwright
                HELPER_MACOS=1.0
                """)
            },
            runnersConfigURL: paths.runnersConfigURL,
            machinesConfigURL: machinesURL
        )
        let service = try OnboardingService(
            paths: paths,
            doctor: doctor,
            cliVersion: "0.5.5",
            pairingService: pairing
        )

        let env = try service.pair(
            discover: false,
            host: "macmini-pair.example.test",
            platforms: [],
            installHelpers: false,
            dryRun: false
        )
        #expect(env.ok == true)
        #expect(env.data.pairing?.activatedPlatforms == ["macos"])
        #expect(Set(env.data.pairing?.preservedPlatforms ?? []) == Set(["ios", "web"]))

        let saved = try MachinesRegistry.load(from: machinesURL)
        #expect(saved.document.platformConfig(for: .macos).activeMode == .lanSSH)
        #expect(saved.document.resolvedSSHHost(for: .macos) == "macmini-pair.example.test")
        #expect(saved.document.platformConfig(for: .ios).activeMode == .localNative)
        #expect(saved.document.platformConfig(for: .ios).selectedMachineId == nil)
        #expect(saved.document.platformConfig(for: .web).activeMode == .localNative)
        #expect(saved.document.platformConfig(for: .web).selectedMachineId == nil)

        let machine = try #require(saved.document.machines.first { $0.host == "macmini-pair.example.test" })
        #expect(Set(machine.platforms) == Set([.ios, .macos, .web]))

        // Explicit --platforms ios,web overrides and switches both to lan_ssh.
        let explicit = try service.pair(
            discover: false,
            host: "macmini-pair.example.test",
            platforms: ["ios", "web"],
            installHelpers: false,
            dryRun: false
        )
        #expect(explicit.ok == true)
        #expect(Set(explicit.data.pairing?.activatedPlatforms ?? []) == Set(["ios", "web"]))
        let afterExplicit = try MachinesRegistry.load(from: machinesURL)
        #expect(afterExplicit.document.platformConfig(for: .ios).activeMode == .lanSSH)
        #expect(afterExplicit.document.platformConfig(for: .web).activeMode == .lanSSH)
    }

    @Test("Bug #3: DoctorLayerProbes reports login_screen_locked instead of VERIFIED_REMOTE")
    func doctorReportsLoginScreenLocked() {
        let report = RuntimeDoctor.makeRemotePlatformReport(
            platform: .macos,
            host: "mac-login.example.test",
            result: RemoteRunnerProbeResult(
                reachable: false,
                osName: "Darwin",
                helperVersion: "1.0",
                latencyMs: 14,
                detail: "at login screen",
                consoleUser: "root",
                atLoginScreen: true
            ),
            checkedAt: "2026-12-25T00:00:00Z"
        )
        #expect(report.status == "login_screen_locked")
        #expect(report.quarantined == ["console_session"])
        #expect(report.remediation?.contains("loginwindow") == true)
        #expect(report.remediation?.contains("mac-login.example.test") == true)

        // Unknown/missing macOS console must NEVER yield VERIFIED_REMOTE.
        let unknownReport = RuntimeDoctor.makeRemotePlatformReport(
            platform: .macos,
            host: "mac-login.example.test",
            result: RemoteRunnerProbeResult(
                reachable: true,
                osName: "Darwin",
                helperVersion: "1.0",
                latencyMs: 12,
                detail: nil,
                consoleUser: "unknown",
                atLoginScreen: false
            ),
            checkedAt: "2026-12-25T00:00:00Z"
        )
        #expect(unknownReport.status == "console_unknown")
        #expect(unknownReport.quarantined == ["console_session"])

        // Local macOS Screen Recording error uses local guidance, not remote switch guidance.
        let presentation = FaberErrorCatalog.describe(
            "macOS cannot capture the display (likely at the login screen / loginwindow or missing Screen Recording permission). Log into a desktop user session and grant Screen Recording permission, then retry.",
            platform: .macos
        )
        #expect(presentation.code == "MACOS_DISPLAY_CAPTURE_UNAVAILABLE")
        #expect(presentation.remediation?.contains("Screen Recording") == true)
        #expect(presentation.remediation?.contains("switch to another Mac") != true)
    }
}
