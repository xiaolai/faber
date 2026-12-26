import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberCLI

@Suite("faber machines CLI & dedicated faber_onboard MCP tests (#3037)")
struct MachinesCLIMCPTests {
    private func makeIsolatedDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-machines-cli-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func withIsolatedEnv<T>(dir: URL, _ body: () throws -> T) throws -> T {
        let env = FaberEnvironment.resolve(
            profile: .stable,
            environment: [
                "FABER_HOME": dir.path,
                "FABER_MACHINES_CONFIG_PATH": dir.appendingPathComponent("machines.json").path,
            ],
            isTestProcess: true,
            ephemeralRoot: dir
        )
        return try FaberEnvironment.$currentOverride.withValue(env, operation: body)
    }

    @Test("faber machines path/list/add/use/remove --json round-trips cleanly")
    func cliMachinesRoundTrip() throws {
        let dir = try makeIsolatedDir("cli")
        defer { try? FileManager.default.removeItem(at: dir) }

        try withIsolatedEnv(dir: dir) {
            let pathOut = CLIRunner.run(arguments: ["machines", "path", "--json"])
            #expect(pathOut.exitCode == 0)
            let pathReport = try JSONDecoder().decode(MachinesPathReport.self, from: Data(pathOut.stdout.utf8))
            #expect(pathReport.configPath == dir.appendingPathComponent("machines.json").standardizedFileURL.path)

            let addOut = CLIRunner.run(arguments: [
                "machines", "add",
                "--id", "mini-test",
                "--kind", "lan_ssh",
                "--platforms", "macos,ios",
                "--host", "mini-test.example.test",
                "--notes", "Synthetic test peer",
                "--set-active",
                "--json",
            ])
            #expect(addOut.exitCode == 0, "stderr=\(addOut.stderr) stdout=\(addOut.stdout)")
            let addReport = try JSONDecoder().decode(MachinesListReport.self, from: Data(addOut.stdout.utf8))
            #expect(addReport.platforms["macos"]?.activeMode == .lanSSH)
            #expect(addReport.platforms["ios"]?.activeMode == .lanSSH)
            #expect(addReport.machines.contains { $0.id == "mini-test" && $0.host == "mini-test.example.test" })

            let useLocal = CLIRunner.run(arguments: [
                "machines", "use", "macos",
                "--mode", "local_vm",
                "--vm", "faber-macos-local",
                "--json",
            ])
            #expect(useLocal.exitCode == 0)
            let localReport = try JSONDecoder().decode(MachinesListReport.self, from: Data(useLocal.stdout.utf8))
            #expect(localReport.platforms["macos"]?.activeMode == .localVM)
            #expect(localReport.platforms["macos"]?.provision.vmName == "faber-macos-local")

            let listOut = CLIRunner.run(arguments: ["machines", "list", "--json"])
            #expect(listOut.exitCode == 0)
            let listReport = try JSONDecoder().decode(MachinesListReport.self, from: Data(listOut.stdout.utf8))
            #expect(listReport.configExists == true)
            #expect(listReport.source == "file")

            let rmOut = CLIRunner.run(arguments: ["machines", "remove", "mini-test", "--json"])
            #expect(rmOut.exitCode == 0)
            let rmReport = try JSONDecoder().decode(MachinesListReport.self, from: Data(rmOut.stdout.utf8))
            #expect(!rmReport.machines.contains { $0.id == "mini-test" })
            #expect(rmReport.platforms["ios"]?.activeMode == .localNative)
        }
    }

    @Test("Dedicated faber_onboard MCP tool exposes all 16 ops and dispatches cleanly")
    func mcpOnboardToolDispatch() throws {
        let dir = try makeIsolatedDir("mcp")
        defer { try? FileManager.default.removeItem(at: dir) }

        let tools = MCPToolRegistry.toolDefinitions()
        #expect(tools.count == 19)
        let onboard = try #require(tools.first { $0["name"] as? String == "faber_onboard" })
        let props = try #require((onboard["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]])
        let ops = try #require(props["op"]?["enum"] as? [String])
        let expected = [
            "status", "scan", "plan", "apply", "pair", "ai", "project", "verify",
            "machines.list", "machines.path", "machines.discover_devices", "machines.use", "machines.add", "machines.remove", "machines.test", "machines.provision",
        ]
        #expect(Set(ops) == Set(expected))

        try withIsolatedEnv(dir: dir) {
            let addRes = MCPServer.callTool(name: "faber_onboard", arguments: [
                "op": "machines.add",
                "id": "win-mcp-test",
                "machineKind": "lan_ssh",
                "platforms": ["windows"],
                "host": "win-mcp.example.test",
                "setActive": true,
            ])
            #expect(addRes["isError"] as? Bool == false)

            let listRes = MCPServer.callTool(name: "faber_onboard", arguments: ["op": "machines.list"])
            #expect(listRes["isError"] as? Bool == false)
            let text = ((listRes["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            #expect(text.contains("win-mcp.example.test"))

            let useRes = MCPServer.callTool(name: "faber_onboard", arguments: [
                "op": "machines.use",
                "platform": "windows",
                "mode": "local_vm",
            ])
            #expect(useRes["isError"] as? Bool == false)

            let provDry = MCPServer.callTool(name: "faber_onboard", arguments: [
                "op": "machines.provision",
                "platform": "windows",
                "imageRef": "https://example.test/win11.iso",
                "virtioDriversPath": "/tmp/virtio.iso",
                "dryRun": true,
            ])
            #expect(provDry["isError"] as? Bool == false || ((provDry["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("windows") == true)

            let rmRes = MCPServer.callTool(name: "faber_onboard", arguments: [
                "op": "machines.remove",
                "id": "win-mcp-test",
            ])
            #expect(rmRes["isError"] as? Bool == false)

            let discoverCLI = CLIRunner.run(arguments: ["machines", "discover-devices", "--json"])
            #expect(discoverCLI.exitCode == 0)
            let discoverReport = try JSONDecoder().decode(PhysicalDevicesDiscoveryReport.self, from: Data(discoverCLI.stdout.utf8))
            #expect(discoverReport.ok == true)

            let discoverMCP = MCPServer.callTool(name: "faber_onboard", arguments: ["op": "machines.discover_devices"])
            #expect(discoverMCP["isError"] as? Bool == false)

            let physOut = CLIRunner.run(arguments: [
                "machines", "use", "android",
                "--mode", "physical_device",
                "--serial", "R5CT99999XX",
                "--transport", "usb",
                "--json",
            ])
            #expect(physOut.exitCode == 0)
            let physReport = try JSONDecoder().decode(MachinesListReport.self, from: Data(physOut.stdout.utf8))
            #expect(physReport.platforms["android"]?.activeMode == .physicalDevice)
            #expect(physReport.platforms["android"]?.deviceTransport == .usb)
            #expect(physReport.platforms["android"]?.device == "R5CT99999XX")

            let linuxBare = CLIRunner.run(arguments: [
                "machines", "use", "linux",
                "--mode", "lan_ssh",
                "--host", "linux-pc.example.test",
                "--linux-remote-kind", "bare_metal_ssh",
                "--json",
            ])
            #expect(linuxBare.exitCode == 0)
            let linuxReport = try JSONDecoder().decode(MachinesListReport.self, from: Data(linuxBare.stdout.utf8))
            #expect(linuxReport.machines.first { $0.host == "linux-pc.example.test" }?.linuxRemoteKind == .bareMetalSSH)

            let webURL = CLIRunner.run(arguments: [
                "machines", "use", "web",
                "--mode", "lan_ssh",
                "--host", "web-lan.example.test",
                "--web-remote-kind", "remote_url",
                "--json",
            ])
            #expect(webURL.exitCode == 0)
            let webReport = try JSONDecoder().decode(MachinesListReport.self, from: Data(webURL.stdout.utf8))
            #expect(webReport.machines.first { $0.host == "web-lan.example.test" }?.webRemoteKind == .remoteURL)

            // Invalid enum strings for sub-kind fields must fail closed in MCP dispatch instead of silently dropping.
            for (field, bad) in [
                ("deviceTransport", "bluetooth_magic"),
                ("linuxRemoteKind", "telepathy_ssh"),
                ("webRemoteKind", "carrier_pigeon"),
            ] {
                let badUse = MCPServer.callTool(name: "faber_onboard", arguments: [
                    "op": "machines.use",
                    "platform": "android",
                    "mode": "physical_device",
                    "deviceSerial": "R5CT99999XX",
                    field: bad,
                ])
                #expect(badUse["isError"] as? Bool == true)
                let badAdd = MCPServer.callTool(name: "faber_onboard", arguments: [
                    "op": "machines.add",
                    "id": "bad-\(field)",
                    "machineKind": "physical_device",
                    "platforms": ["android"],
                    "deviceSerial": "R5CT99999XX",
                    field: bad,
                ])
                #expect(badAdd["isError"] as? Bool == true)
            }
        }
    }

    @Test("Help output documents both faber onboard and faber machines")
    func helpDocumentsOnboardAndMachines() {
        let topHelp = CLIParser.helpText(for: nil)
        #expect(topHelp.contains("faber onboard"))
        #expect(topHelp.contains("faber machines"))
        let machinesHelp = CLIParser.helpText(for: "machines")
        #expect(machinesHelp.contains("machines.json"))
        #expect(machinesHelp.contains("faber machines provision"))
        #expect(machinesHelp.contains("physical_device"))
        #expect(machinesHelp.contains("discover-devices"))
        #expect(machinesHelp.contains("--linux-remote-kind"))
        #expect(machinesHelp.contains("--web-remote-kind"))
    }
}
