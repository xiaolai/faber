import Darwin
@testable import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

struct ScreenSharingCommandTests {
    @Test func explicitDestinations() throws {
        #expect(try CLIParser.parse(["screen-sharing", "--host", "example.invalid", "--json"])
            == .screenSharing(.machine("example.invalid", nil, sshTunnel: false, sshPort: nil, proto: .auto, probeOnly: false, username: nil, json: true)))
        #expect(try CLIParser.parse(["screen-sharing", "--host", "::1", "--port", "6000"])
            == .screenSharing(.machine("::1", 6000, sshTunnel: false, sshPort: nil, proto: .auto, probeOnly: false, username: nil, json: false)))
        #expect(try CLIParser.parse(["screen-sharing", "--machine", "windows", "--protocol", "rdp", "--ssh-tunnel", "--probe", "--json"])
            == .screenSharing(.savedMachine("windows", remotePortOverride: nil, sshTunnel: true, sshPort: nil, proto: .rdp, probeOnly: true, username: nil, json: true)))
        #expect(try CLIParser.parse(["screen-sharing", "--host", "win-alias", "--ssh-tunnel", "--remote-port", "5905", "--protocol", "vnc", "--ssh-port", "2222", "--username", "alice"])
            == .screenSharing(.machine("win-alias", 5905, sshTunnel: true, sshPort: 2222, proto: .vnc, probeOnly: false, username: "alice", json: false)))
        #expect(try CLIParser.parse(["screen-sharing", "--guest", "linux", "--name", "demo",
                                     "--session", "live", "--epoch", "4", "--json"])
            == .screenSharing(.guest(.linux, "demo", session: "live", epoch: 4, json: true)))
    }

    @Test func ambiguousOrIncomplete() {
        for options in [
            ["--guest", "windows"],
            ["--host", "x", "--guest", "linux", "--name", "g"],
            ["--machine", "windows", "--host", "x"],
            ["--machine", "windows", "--guest", "windows", "--name", "g"],
            ["--guest", "linux", "--name", "g", "--session", "s"],
            ["--guest", "linux", "--name", "g", "--epoch", "4"],
            ["--guest", "linux", "--name", "g", "--ssh-tunnel"],
            ["--guest", "linux", "--name", "g", "--protocol", "rdp"],
            ["--guest", "ios", "--name", "g"],
            ["--host", "x", "--port", "0"],
            ["--host", "x", "--port", "65536"],
            ["--host", "x", "--remote-port", "0"],
            ["--host", "x", "--protocol", "spice"],
            ["--host", "x", "--host", "y"],
        ] {
            #expect(throws: CLIError.self) { try CLIParser.parse(["screen-sharing"] + options) }
        }
    }

    @Test("ScreenSharingMachineResolver resolves host, vncPort, and rdpPort from machines.json document")
    func machineResolverReadsConfiguredPorts() throws {
        let doc = MachinesConfigDocument(
            platforms: [
                "windows": MachinePlatformConfig(activeMode: .lanSSH, selectedMachineId: "win-lan"),
            ],
            machines: [
                MachineEntry(
                    id: "win-lan",
                    name: "Windows Workstation",
                    kind: .lanSSH,
                    platforms: [.windows],
                    host: "win-alias.example.invalid",
                    transport: "ssh",
                    vncPort: 5902,
                    rdpPort: 3392
                ),
            ]
        )
        let byPlatform = try ScreenSharingMachineResolver.resolve(identifier: "windows", in: doc)
        #expect(byPlatform.id == "win-lan")
        #expect(byPlatform.host == "win-alias.example.invalid")
        #expect(byPlatform.vncPort == 5902)
        #expect(byPlatform.rdpPort == 3392)
        #expect(byPlatform.platform == .windows)

        let byID = try ScreenSharingMachineResolver.resolve(identifier: "win-lan", in: doc)
        #expect(byID == byPlatform)
    }

    @Test func overlayRefusal() throws {
        let output = try ConsoleCommand.dispatch(.activate, .init(session: "demo", epoch: 1)) { _, _ in
            throw JSONRPCError(code: -32602, message: "private-detail")
        }
        #expect(output.exitCode != 0)
        let result = try JSONDecoder().decode([String: JSONValue].self, from: Data(output.stdout.utf8))
        #expect(result["ok"] == .bool(false))
        #expect(output.stdout.contains("-32602") && output.stdout.contains("Disconnect Screen Sharing"))
        #expect(!output.stdout.contains("private-detail") && output.stderr.isEmpty)
    }

    @Test func noSecretInDiagnostics() {
        let output = CLIRunner.run(arguments: ["screen-sharing", "--host", "user:fake-password@example.invalid", "--json"])
        #expect(output.exitCode != 0)
        #expect(!output.stdout.contains("fake-password") && !output.stderr.contains("fake-password"))
    }

    @Test func readSingleChunkReturnsImmediatelyOnReturnWithoutEOF() throws {
        var fds: [Int32] = [-1, -1]
        try #require(pipe(&fds) == 0)
        defer {
            Darwin.close(fds[0])
            Darwin.close(fds[1])
        }
        var newline: UInt8 = 0x0A
        let written = Darwin.write(fds[1], &newline, 1)
        #expect(written == 1)
        // Must return immediately after 1 byte without waiting for 4096 bytes or EOF.
        let count = ScreenSharingCommand.readSingleChunk(fd: fds[0])
        #expect(count == 1)
    }

    @Test("RDP --probe returns ok=false (exit 3) when Windows App is missing, ok=true when installed")
    func rdpProbeHonorsInstalledApp() throws {
        let missing = try ScreenSharingCommand.executeRemote(
            host: "127.0.0.1",
            machineId: nil,
            kind: nil,
            platform: .windows,
            vncPort: 5900,
            rdpPort: 3389,
            sshTunnel: false,
            sshPort: nil,
            proto: .rdp,
            probeOnly: true,
            username: nil,
            json: true,
            findRDPApp: { nil },
            probeRDP: { _, _, _ in true }
        )
        #expect(missing.exitCode == 3)
        let missingJSON = try JSONDecoder().decode([String: JSONValue].self, from: Data(missing.stdout.utf8))
        #expect(missingJSON["ok"] == .bool(false))
        #expect(missingJSON["rdpPortOpen"] == .bool(true))
        #expect(missingJSON["rdpAppInstalled"] == .bool(false))

        let missingText = try ScreenSharingCommand.executeRemote(
            host: "127.0.0.1",
            machineId: nil,
            kind: nil,
            platform: .windows,
            vncPort: 5900,
            rdpPort: 3389,
            sshTunnel: false,
            sshPort: nil,
            proto: .rdp,
            probeOnly: true,
            username: nil,
            json: false,
            findRDPApp: { nil },
            probeRDP: { _, _, _ in true }
        )
        #expect(missingText.exitCode == 3)
        #expect(missingText.stderr.contains("Windows App"))

        let installed = try ScreenSharingCommand.executeRemote(
            host: "127.0.0.1",
            machineId: nil,
            kind: nil,
            platform: .windows,
            vncPort: 5900,
            rdpPort: 3389,
            sshTunnel: false,
            sshPort: nil,
            proto: .rdp,
            probeOnly: true,
            username: nil,
            json: true,
            findRDPApp: { URL(fileURLWithPath: "/Applications/Windows App.app") },
            probeRDP: { _, _, _ in true }
        )
        #expect(installed.exitCode == 0)
        let installedJSON = try JSONDecoder().decode([String: JSONValue].self, from: Data(installed.stdout.utf8))
        #expect(installedJSON["ok"] == .bool(true))
    }

    @Test("Auto --probe returns ok=false (exit 3) when RDP-only and Windows App is missing; ok=true when installed")
    func autoProbeHonorsInstalledRDPApp() throws {
        let closedVNCPort = 5900

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-auto-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let mockSSH = tempDir.appendingPathComponent("mock-ssh.py")
        let script = """
        #!/usr/bin/env python3
        import signal, socket, sys, time
        args = sys.argv[1:]
        port = None
        for i, a in enumerate(args):
            if a == "-L" and i + 1 < len(args):
                port = int(args[i + 1].split(":")[1])
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", port))
        s.listen(4)
        stop = False
        def handle(_sig, _frame):
            global stop
            stop = True
        signal.signal(signal.SIGTERM, handle)
        s.settimeout(0.1)
        while not stop:
            try:
                c, _ = s.accept()
                c.close()
            except socket.timeout:
                pass
        s.close()
        """
        try Data(script.utf8).write(to: mockSSH)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockSSH.path)

        let missing = try ScreenSharingCommand.executeRemote(
            host: "win-alias",
            machineId: "win-1",
            kind: "lan_ssh",
            platform: .windows,
            vncPort: closedVNCPort,
            rdpPort: 3389,
            sshTunnel: true,
            sshPort: nil,
            proto: .auto,
            probeOnly: true,
            username: nil,
            json: true,
            findRDPApp: { nil },
            openTunnel: { host, remotePort, sshPort, timeout in
                try SSHPortTunnelLease.open(host: host, remotePort: remotePort, sshPort: sshPort, startupTimeout: timeout, executablePath: mockSSH.path)
            },
            probeRDP: { _, _, _ in true }
        )
        #expect(missing.exitCode == 3)
        let missingJSON = try JSONDecoder().decode([String: JSONValue].self, from: Data(missing.stdout.utf8))
        #expect(missingJSON["ok"] == .bool(false))
        #expect(missingJSON["rdpAppInstalled"] == .bool(false))
        let missingRemediation: String? = missingJSON["remediation"].flatMap {
            if case .string(let s) = $0 { return s }
            return nil
        }
        #expect(missingRemediation?.contains("Windows App") == true)

        let missingText = try ScreenSharingCommand.executeRemote(
            host: "win-alias",
            machineId: "win-1",
            kind: "lan_ssh",
            platform: .windows,
            vncPort: closedVNCPort,
            rdpPort: 3389,
            sshTunnel: true,
            sshPort: nil,
            proto: .auto,
            probeOnly: true,
            username: nil,
            json: false,
            findRDPApp: { nil },
            openTunnel: { host, remotePort, sshPort, timeout in
                try SSHPortTunnelLease.open(host: host, remotePort: remotePort, sshPort: sshPort, startupTimeout: timeout, executablePath: mockSSH.path)
            },
            probeRDP: { _, _, _ in true }
        )
        #expect(missingText.exitCode == 3)
        #expect(missingText.stderr.contains("Windows App"))

        let installed = try ScreenSharingCommand.executeRemote(
            host: "win-alias",
            machineId: "win-1",
            kind: "lan_ssh",
            platform: .windows,
            vncPort: closedVNCPort,
            rdpPort: 3389,
            sshTunnel: true,
            sshPort: nil,
            proto: .auto,
            probeOnly: true,
            username: nil,
            json: true,
            findRDPApp: { URL(fileURLWithPath: "/Applications/Windows App.app") },
            openTunnel: { host, remotePort, sshPort, timeout in
                try SSHPortTunnelLease.open(host: host, remotePort: remotePort, sshPort: sshPort, startupTimeout: timeout, executablePath: mockSSH.path)
            },
            probeRDP: { _, _, _ in true }
        )
        #expect(installed.exitCode == 0)
        let installedJSON = try JSONDecoder().decode([String: JSONValue].self, from: Data(installed.stdout.utf8))
        #expect(installedJSON["ok"] == .bool(true))
    }

    @Test("Auto --ssh-tunnel reuses the injected RDP tunnel lease opened during rdpOnly probe (2 opener calls, never 3)")
    func autoSSHTunnelReusesRDPLease() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-reuse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mockSSH = tempDir.appendingPathComponent("mock-ssh.py")
        let script = """
        #!/usr/bin/env python3
        import signal, socket, sys, time
        args = sys.argv[1:]
        port = None
        for i, a in enumerate(args):
            if a == "-L" and i + 1 < len(args):
                port = int(args[i + 1].split(":")[1])
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", port))
        s.listen(4)
        deadline = time.monotonic() + 1.5
        stop = False
        def handle(_sig, _frame):
            global stop
            stop = True
        signal.signal(signal.SIGTERM, handle)
        s.settimeout(0.1)
        while not stop and time.monotonic() < deadline:
            try:
                c, _ = s.accept()
                c.close()
            except socket.timeout:
                pass
        s.close()
        """
        try Data(script.utf8).write(to: mockSSH)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockSSH.path)

        var openedPorts: [Int] = []
        var openedLeases: [SSHPortTunnelLease] = []
        var launchedPort: Int?
        var launchedHost: String?
        let out = try ScreenSharingCommand.executeRemote(
            host: "win-alias",
            machineId: "win-1",
            kind: "lan_ssh",
            platform: .windows,
            vncPort: 5900,
            rdpPort: 3389,
            sshTunnel: true,
            sshPort: 2222,
            proto: .auto,
            probeOnly: false,
            username: "alice",
            json: true,
            findRDPApp: { URL(fileURLWithPath: "/Applications/Windows App.app") },
            openTunnel: { host, remotePort, sshPort, timeout in
                #expect(host == "win-alias:2222")
                #expect(sshPort == 2222)
                openedPorts.append(remotePort)
                let lease = try SSHPortTunnelLease.open(
                    host: host,
                    remotePort: remotePort,
                    sshPort: sshPort,
                    startupTimeout: timeout,
                    executablePath: mockSSH.path
                )
                openedLeases.append(lease)
                return lease
            },
            probeRDP: { host, port, _ in
                #expect(host == "127.0.0.1")
                #expect(port == openedLeases.last?.localPort)
                return true
            },
            launchRDP: { host, port, username, _ in
                launchedHost = host
                launchedPort = port
                #expect(username == "alice")
                let reused = try #require(openedLeases.last)
                #expect(reused.isActive)
                #expect(SSHPortTunnelLease.isLoopbackTCPPortOwnedByPID(pid: reused.pid, port: port))
                // Close the reused lease right after asserting ownership so waitForDisconnect exits deterministically.
                reused.close()
                return tempDir.appendingPathComponent("dummy.rdp")
            }
        )
        #expect(out.exitCode == 0)
        // Exactly 2 injected tunnel opener calls (1 VNC + 1 RDP reused), NEVER 3.
        #expect(openedPorts == [5900, 3389])
        try #require(openedLeases.count == 2)
        #expect(launchedHost == "127.0.0.1")
        #expect(launchedPort == openedLeases[1].localPort)
        #expect(openedLeases.allSatisfy { !$0.isActive })
    }
}
