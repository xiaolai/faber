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
}
