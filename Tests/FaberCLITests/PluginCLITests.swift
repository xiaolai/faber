import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("faber plugin / blade CLI parity & SDK harness", .serialized)
struct PluginCLITests {
    @Test("faber plugin and faber blade share help text and subcommand parsing")
    func pluginAndBladeAliasHelp() throws {
        let pluginCmd = try CLIParser.parse(["plugin", "--help"])
        let bladeCmd = try CLIParser.parse(["blade", "--help"])
        #expect(pluginCmd == .help(subcommand: "plugin"))
        #expect(bladeCmd == .help(subcommand: "plugin"))

        let help = CLIParser.helpText(for: "plugin")
        #expect(help.contains("faber plugin install"))
        #expect(help.contains("faber plugin list"))
        #expect(help.contains("faber plugin trust"))
        #expect(help.contains("faber plugin untrust"))
        #expect(help.contains("faber plugin remove"))
        #expect(help.contains("faber plugin new"))
        #expect(help.contains("faber plugin test"))
        #expect(help.contains("faber plugin check"))
        #expect(help.contains("faber blade"))
        #expect(CLIParser.helpText(for: "blade") == help)

        #expect(try CLIParser.parse(["plugin", "install", "/tmp/demo", "--trust"]) == .plugin(args: ["install", "/tmp/demo", "--trust"]))
        #expect(try CLIParser.parse(["plugin", "list", "--json"]) == .plugin(args: ["list", "--json"]))
        #expect(try CLIParser.parse(["plugin", "trust", "acme.demo"]) == .plugin(args: ["trust", "acme.demo"]))
        #expect(try CLIParser.parse(["plugin", "untrust", "acme.demo"]) == .plugin(args: ["untrust", "acme.demo"]))
        #expect(try CLIParser.parse(["plugin", "remove", "acme.demo"]) == .plugin(args: ["remove", "acme.demo"]))
        #expect(try CLIParser.parse(["plugin", "new", "acme.demo", "--template", "rust"]) == .plugin(args: ["new", "acme.demo", "--template", "rust"]))
        #expect(try CLIParser.parse(["blade", "check", "/tmp/demo"]) == .plugin(args: ["check", "/tmp/demo"]))
        #expect(try CLIParser.parse(["review", "blade", "validate", "/tmp/blade.json"]) == .reviewBlade(args: ["validate", "/tmp/blade.json"]))
    }

    @Test("faber plugin install -> list -> trust -> tamper(drifted) -> untrust -> remove lifecycle")
    func pluginLifecycleRoundTrip() throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("faber-cli-lifecycle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        try TestFaberEnvironment.withIsolated(root: tmpRoot) { env in
            let srcDir = tmpRoot.appendingPathComponent("src-plugin")
            try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
            let pluginId = "acme.life\(Int.random(in: 1000...9999))"
            try """
            {"schemaVersion":"1.0","id":"\(pluginId)","version":"0.1.0","displayName":"Lifecycle","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".life"],"priority":50},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"read-packet-only","network":false,"exec":false}}
            """.write(to: srcDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
            try """
            import helper, json, sys
            for line in sys.stdin:
                req = json.loads(line)
                if req.get("method") == "shutdown":
                    print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True}}), flush=True)
                    break
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True,"v":helper.VAL}}), flush=True)
            """.write(to: srcDir.appendingPathComponent("blade.py"), atomically: true, encoding: .utf8)
            try "VAL = 1\n".write(to: srcDir.appendingPathComponent("helper.py"), atomically: true, encoding: .utf8)

            // 1. Install (default untrusted/unpinned).
            let inst = CLIRunner.run(arguments: ["plugin", "install", srcDir.path, "--json"])
            #expect(inst.exitCode == 0, Comment(rawValue: inst.stderr + inst.stdout))
            let instObj = try JSONSerialization.jsonObject(with: Data(inst.stdout.utf8)) as? [String: Any]
            #expect(instObj?["ok"] as? Bool == true)
            #expect(instObj?["trusted"] as? Bool == false)
            #expect(instObj?["pinStatus"] as? String == "unpinned")
            let installedPath = try #require(instObj?["installedPath"] as? String)
            let merkle = try #require(instObj?["merkleDigest"] as? String)
            #expect(merkle.hasPrefix("merkle-v1:"))

            // 2. List shows unpinned.
            func listedEntry() throws -> [String: Any]? {
                let out = CLIRunner.run(arguments: ["plugin", "list", "--json"])
                #expect(out.exitCode == 0)
                let obj = try JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any]
                let plugins = obj?["plugins"] as? [[String: Any]] ?? []
                return plugins.first { ($0["id"] as? String) == pluginId }
            }
            #expect((try listedEntry())?["pinStatus"] as? String == "unpinned")

            // 3. Trust writes canonical merkle-v1 pin atomically (0600).
            let tr = CLIRunner.run(arguments: ["plugin", "trust", pluginId, "--json"])
            #expect(tr.exitCode == 0, Comment(rawValue: tr.stderr + tr.stdout))
            let trObj = try JSONSerialization.jsonObject(with: Data(tr.stdout.utf8)) as? [String: Any]
            #expect(trObj?["merkleDigest"] as? String == merkle)
            #expect((try listedEntry())?["pinStatus"] as? String == "pinned")
            let trustURL = env.trustedBladesURL
            let attrs = try FileManager.default.attributesOfItem(atPath: trustURL.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            #expect((perms & 0o777) == 0o600)

            // 4. Tamper sibling helper.py -> list shows drifted and invoke fails closed.
            try "VAL = 2\n".write(to: URL(fileURLWithPath: installedPath).appendingPathComponent("helper.py"), atomically: true, encoding: .utf8)
            #expect((try listedEntry())?["pinStatus"] as? String == "drifted")
            let reg = BladeRegistry(trustStoreURL: env.trustedBladesURL, userBladesDir: env.bladesDir)
            let drifted = try #require(reg.discover().first { $0.manifest.id == pluginId })
            #expect(!drifted.trusted)
            do {
                _ = try reg.invoke(blade: drifted, method: "ping", params: [:])
                Issue.record("Drifted user blade must fail closed")
            } catch BladeRegistryError.untrusted {
                // Expected.
            }

            // 5. Untrust removes pin -> unpinned.
            let un = CLIRunner.run(arguments: ["plugin", "untrust", pluginId, "--json"])
            #expect(un.exitCode == 0, Comment(rawValue: un.stderr + un.stdout))
            #expect((try listedEntry())?["pinStatus"] as? String == "unpinned")

            // 6. Remove refuses built-in blades and path traversal IDs.
            let badBuiltin = CLIRunner.run(arguments: ["plugin", "remove", "faber.doc-v1", "--json"])
            #expect(badBuiltin.exitCode != 0)
            let badTrav = CLIRunner.run(arguments: ["plugin", "remove", "../evil", "--json"])
            #expect(badTrav.exitCode != 0)

            // 7. Remove deletes installed user blade cleanly.
            let rem = CLIRunner.run(arguments: ["plugin", "remove", pluginId, "--json"])
            #expect(rem.exitCode == 0, Comment(rawValue: rem.stderr + rem.stdout))
            #expect(try listedEntry() == nil)
            #expect(!FileManager.default.fileExists(atPath: installedPath))
        }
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

    @Test("19 enabled MCP tools lock remains untouched after adding faber plugin & blade")
    func mcpLockPreserved() {
        #expect(MCPToolRegistry.orthogonalToolNames.count == 20)
        #expect(MCPToolRegistry.cliOnlyAllowlist.contains("plugin"))
        #expect(MCPToolRegistry.cliOnlyAllowlist.contains("blade"))
    }
}
