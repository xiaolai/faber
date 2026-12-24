import Darwin
import FaberRuntime
import Foundation
import Synchronization
import Testing

@Suite("P2b LAN/Fleet Discovery & Remote Pairing (#3001)")
struct P2bDiscoveryAndPairingTests {
    private final class StubExecutor: RuntimeCommandExecutor, @unchecked Sendable {
        let handler: @Sendable (RuntimeCommandSpec) -> RuntimeCommandOutput
        private let recorded = Mutex<[RuntimeCommandSpec]>([])

        init(_ handler: @escaping @Sendable (RuntimeCommandSpec) -> RuntimeCommandOutput) {
            self.handler = handler
        }

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            recorded.withLock { $0.append(spec) }
            return handler(spec)
        }

        var calls: [RuntimeCommandSpec] { recorded.withLock { $0 } }
    }

    private struct FakeBonjour: BonjourPeerBrowsing {
        let peers: [DiscoveredPeer]
        func browse(serviceTypes: [String], timeoutSeconds: TimeInterval) -> [DiscoveredPeer] { peers }
    }

    private func tempDir(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p2b-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - SSHConfigParser

    @Test("SSHConfigParser extracts concrete aliases, skips wildcards/Match, and never exposes IdentityFile")
    func sshConfigParserSafety() throws {
        let canaryKeyPath = "/path/to/never-read-secret-key"
        let rfc5737 = ["203", "0", "113", "42"].joined(separator: ".")
        let config = """
        # Global wildcard must be skipped
        Host *
            ServerAliveInterval 60
            IdentityFile \(canaryKeyPath)

        Match host *.internal.example.test
            User ignored

        Host build-a build-b
            HostName peer-a.example.test
            User builder
            Port 2222
            ProxyJump bastion.example.test
            IdentityFile \(canaryKeyPath)
            CertificateFile /path/to/cert.pub

        Host win-box
            HostName=\(rfc5737)
            Port=2200

        Host ?wildcard !negated bad*pattern
            HostName should-not-appear.example.test
        """
        let entries = SSHConfigParser.parse(content: config)
        let aliases = entries.map(\.alias)
        #expect(aliases == ["build-a", "build-b", "win-box"])
        #expect(entries[0].hostName == "peer-a.example.test")
        #expect(entries[0].user == "builder")
        #expect(entries[0].port == 2222)
        #expect(entries[0].proxyJump == "bastion.example.test")
        #expect(entries[1].alias == "build-b")
        #expect(entries[2].port == 2200)

        let encoded = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        #expect(!encoded.contains(canaryKeyPath))
        #expect(!encoded.contains("IdentityFile"))
        #expect(!encoded.contains("CertificateFile"))
    }

    // MARK: - TailscalePeerScanner

    @Test("TailscalePeerScanner skips gracefully when absent and never stores TailscaleIPs")
    func tailscaleScannerGracefulAndZeroIPs() throws {
        let missingExec = StubExecutor { _ in RuntimeCommandOutput(exitCode: 127) }
        #expect(TailscalePeerScanner(executor: missingExec).scanPeers().isEmpty)

        let badExec = StubExecutor { _ in RuntimeCommandOutput(exitCode: 0, stdoutString: "{not-json") }
        #expect(TailscalePeerScanner(executor: badExec).scanPeers().isEmpty)

        let syntheticIP = ["203", "0", "113", "77"].joined(separator: ".")
        let json = """
        {
          "Peer": {
            "node-1": {
              "HostName": "worker-one",
              "DNSName": "worker-one.tailnet.example.test.",
              "OS": "macOS",
              "Online": true,
              "TailscaleIPs": ["\(syntheticIP)"]
            }
          }
        }
        """
        let okExec = StubExecutor { _ in RuntimeCommandOutput(exitCode: 0, stdoutString: json) }
        let peers = TailscalePeerScanner(executor: okExec).scanPeers()
        #expect(peers.count == 1)
        #expect(peers[0].host == "worker-one.tailnet.example.test")
        #expect(peers[0].osHint == "macOS")
        #expect(peers[0].online == true)
        #expect(peers[0].source == .tailscale)

        let encoded = String(decoding: try JSONEncoder().encode(peers), as: UTF8.self)
        #expect(!encoded.contains(syntheticIP))
    }

    // MARK: - LANDiscoveryService

    @Test("LANDiscoveryService merges Bonjour, ssh_config, and Tailscale without auto-connecting")
    func lanDiscoveryAggregation() throws {
        let root = try tempDir("discover")
        defer { try? FileManager.default.removeItem(at: root) }
        let sshConfig = root.appendingPathComponent("config")
        try Data("""
        Host alpha.example.test
            User dev
            Port 2201
            IdentityFile /should/not/be/opened
        """.utf8).write(to: sshConfig)

        let bonjour = FakeBonjour(peers: [
            DiscoveredPeer(id: "bonjour:alpha", displayName: "Alpha", host: "alpha.example.test", source: .bonjour, services: ["_rfb._tcp"]),
            DiscoveredPeer(id: "bonjour:beta", displayName: "Beta", host: "beta.example.test", source: .bonjour, services: ["_ssh._tcp"]),
        ])
        let tsExec = StubExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdoutString: """
            {"Peer":{"n1":{"HostName":"gamma","DNSName":"gamma.example.test.","OS":"linux","Online":true}}}
            """)
        }
        let service = LANDiscoveryService(
            bonjourBrowser: bonjour,
            tailscaleScanner: TailscalePeerScanner(executor: tsExec)
        )
        let report = service.discover(options: LANDiscoveryOptions(
            includeBonjour: true,
            includeSSHConfig: true,
            includeTailscale: true,
            sshConfigURL: sshConfig
        ))

        #expect(report.sourcesQueried == ["ssh_config", "bonjour", "tailscale"])
        #expect(report.peers.count == 3)
        let alpha = try #require(report.peers.first { $0.host == "alpha.example.test" })
        #expect(alpha.source == .sshConfig)
        #expect(alpha.user == "dev")
        #expect(alpha.port == 2201)
        #expect(alpha.services == ["_rfb._tcp", "_ssh._tcp"])
        // Only `tailscale status --json` ran; zero ssh connections!
        #expect(tsExec.calls.allSatisfy { $0.executable == "tailscale" })
    }

    // MARK: - RemotePairingService

    @Test("RemotePairingService dry-run never executes SSH or creates runners.json")
    func pairingDryRunIsPure() throws {
        let root = try tempDir("pair-dry")
        defer { try? FileManager.default.removeItem(at: root) }
        let runners = root.appendingPathComponent("runners.json")
        let executor = StubExecutor { _ in
            Issue.record("Dry-run pair must never execute SSH")
            return RuntimeCommandOutput(exitCode: 1)
        }
        let service = RemotePairingService(executor: executor, runnersConfigURL: runners)
        let report = service.pair(RemotePairingRequest(host: "mini.example.test", platforms: ["macos"], dryRun: true))
        #expect(report.ok == true)
        #expect(report.status == .planned)
        #expect(report.dryRun == true)
        #expect(report.verifiedLocalTeardown == false)
        #expect(report.attestationScope == "remoteRunner")
        #expect(!FileManager.default.fileExists(atPath: runners.path))
        #expect(executor.calls.isEmpty)
    }

    @Test("RemotePairingService probes capabilities, installs helpers, persists 0600 runners.json preserving goldenCache")
    func pairingPersistsAndPreservesGoldenCache() throws {
        let root = try tempDir("pair-full")
        defer { try? FileManager.default.removeItem(at: root) }
        let runners = root.appendingPathComponent("runners.json")
        let existingSHA = String(repeating: "b", count: 64)
        let seed: [String: Any] = [
            "schemaVersion": "1.0",
            "runners": [
                "macos": [
                    "transport": "vm",
                    "vmName": "faber-macos",
                    "goldenCache": "/srv/cache/base.qcow2.zst",
                    "goldenSHA256": existingSHA,
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: seed).write(to: runners)

        let fakeSource = root.appendingPathComponent("src", isDirectory: true)
        let guestDir = fakeSource.appendingPathComponent("tools/faber-macos-guest", isDirectory: true)
        try FileManager.default.createDirectory(at: guestDir, withIntermediateDirectories: true)
        try Data("// stub".utf8).write(to: guestDir.appendingPathComponent("faber-macos-guest.swift"))
        try Data("// hdr".utf8).write(to: guestDir.appendingPathComponent("GuestPolicy.h"))

        let executor = StubExecutor { spec in
            if spec.executable == "/usr/bin/ssh",
               spec.arguments.contains(where: { $0.contains("OS=$(uname -s") }) {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: """
                OS=Darwin
                OSVER=26.2
                ARCH=arm64
                TOOL=tart
                TOOL=xcodebuild
                TOOL=simctl
                HELPER_MACOS=missing
                DISK_FREE_KB=104857600
                MEM_BYTES=34359738368
                """)
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }

        let service = RemotePairingService(
            executor: executor,
            runnersConfigURL: runners,
            sourceRoot: fakeSource,
            clock: { "2026-12-24T06:00:00Z" }
        )
        let report = service.pair(RemotePairingRequest(
            host: "builder.example.test",
            platforms: ["macos", "ios"],
            installHelpers: true,
            dryRun: false
        ))

        #expect(report.ok == true)
        #expect(report.status == .paired)
        #expect(report.attestationStatus == "VERIFIED_REMOTE")
        #expect(report.attestationScope == "remoteRunner")
        #expect(report.verifiedLocalTeardown == false)
        #expect(report.helperResults.contains { $0.platform == "macos" && $0.installed && $0.verified })
        #expect(executor.calls.allSatisfy { !$0.arguments.contains("-o PasswordAuthentication=yes") })

        let loaded = try RunnerProfileRegistry.load(from: runners)
        let macProfile = loaded.profile(for: .macos)
        #expect(macProfile.transport == .ssh)
        #expect(macProfile.host == "builder.example.test")
        #expect(macProfile.goldenCache == "/srv/cache/base.qcow2.zst")
        #expect(macProfile.goldenSHA256 == existingSHA)
        #expect(macProfile.helperVersion == "1.0")
        #expect(macProfile.lastPairedAt == "2026-12-24T06:00:00Z")

        var st = stat()
        #expect(lstat(runners.path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)
    }

    @Test("RemotePairingService maps SSH key rejection and blocks option-injection hosts")
    func pairingAuthFailureAndInjectionGuard() throws {
        let root = try tempDir("pair-err")
        defer { try? FileManager.default.removeItem(at: root) }
        let runners = root.appendingPathComponent("runners.json")

        let authExec = StubExecutor { _ in
            RuntimeCommandOutput(exitCode: 255, stdoutString: "", stderrString: "Permission denied (publickey).")
        }
        let service = RemotePairingService(executor: authExec, runnersConfigURL: runners)
        let authFail = service.pair(RemotePairingRequest(host: "locked.example.test", dryRun: false))
        #expect(authFail.ok == false)
        #expect(authFail.status == .authFailed)
        #expect(authFail.errorCode == "SSH_KEY_NOT_AUTHORIZED")
        #expect(authFail.remediation?.contains("ssh-copy-id locked.example.test") == true)

        let injected = service.pair(RemotePairingRequest(host: "-oProxyCommand=id", dryRun: false))
        #expect(injected.ok == false)
        #expect(injected.errorCode == "SSH_INVALID_HOST")
        #expect(injected.exitCode == 2)
    }
}
