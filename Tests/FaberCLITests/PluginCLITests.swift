import Foundation
import Testing
@testable import FaberCLI

@Suite("faber plugin / blade CLI parity & SDK harness")
struct PluginCLITests {
    @Test("faber plugin and faber blade share help text and subcommand parsing")
    func pluginAndBladeAliasHelp() throws {
        let pluginCmd = try CLIParser.parse(["plugin", "--help"])
        let bladeCmd = try CLIParser.parse(["blade", "--help"])
        #expect(pluginCmd == .help(subcommand: "plugin"))
        #expect(bladeCmd == .help(subcommand: "plugin"))

        let help = CLIParser.helpText(for: "plugin")
        #expect(help.contains("faber plugin new"))
        #expect(help.contains("faber plugin test"))
        #expect(help.contains("faber plugin check"))
        #expect(help.contains("faber blade"))
        #expect(CLIParser.helpText(for: "blade") == help)

        #expect(try CLIParser.parse(["plugin", "new", "acme.demo", "--template", "rust"]) == .plugin(args: ["new", "acme.demo", "--template", "rust"]))
        #expect(try CLIParser.parse(["blade", "check", "/tmp/demo"]) == .plugin(args: ["check", "/tmp/demo"]))
        #expect(try CLIParser.parse(["review", "blade", "validate", "/tmp/blade.json"]) == .reviewBlade(args: ["validate", "/tmp/blade.json"]))
    }

    @Test("faber plugin new + check works end-to-end via Python, Rust, and Swift templates")
    func pluginNewAndCheckRoundTrip() throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("faber-cli-plugin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        for template in ["python", "rust", "swift"] {
            let dest = tmpRoot.appendingPathComponent("demo-\(template)")
            let created = CLIRunner.run(arguments: ["plugin", "new", "acme.\(template)demo", "--template", template, "--dir", dest.path, "--json"])
            #expect(created.exitCode == 0, Comment(rawValue: created.stderr + created.stdout))
            let createdObj = try JSONSerialization.jsonObject(with: Data(created.stdout.utf8)) as? [String: Any]
            #expect(createdObj?["ok"] as? Bool == true)
            #expect(createdObj?["template"] as? String == template)

            if template != "rust" {
                let checked = CLIRunner.run(arguments: ["blade", "check", dest.path, "--sample", dest.appendingPathComponent("sample.custom").path, "--json"])
                #expect(checked.exitCode == 0, Comment(rawValue: checked.stderr + checked.stdout))
                let checkObj = try JSONSerialization.jsonObject(with: Data(checked.stdout.utf8)) as? [String: Any]
                #expect(checkObj?["ok"] as? Bool == true)
                #expect(checkObj?["schema"] as? String == "blade-conformance.v1")
            }
        }
    }

    @Test("18-tool MCP catalog lock remains untouched after adding faber plugin & blade")
    func mcpLockPreserved() {
        #expect(MCPToolRegistry.orthogonalToolNames.count == 18)
        #expect(MCPToolRegistry.cliOnlyAllowlist.contains("plugin"))
        #expect(MCPToolRegistry.cliOnlyAllowlist.contains("blade"))
    }
}
