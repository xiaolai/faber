import FaberCore
import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI
@testable import FaberIconCore

@Suite("Local review CLI and MCP parity")
struct ReviewParityTests {
    // Keep the acceptance set independent of the production registry and its descriptors.
    private let read = ["describe", "status", "list", "get", "events", "evidence", "context", "export"]
    private let run = ["follow", "unfollow", "stop", "mark", "reply", "claim", "renew", "release", "deliver", "observe"]
    private let humanOnly = ["open", "revokeAccess"]

    @Test("Lease renewal reaches a running MCP handler during a blocked build")
    func renewalDoesNotWaitForBuild() throws {
        let pipe = Pipe()
        let started = DispatchSemaphore(value: 0)
        let renewed = DispatchSemaphore(value: 0)
        let build = #"{"method":"tools/call","params":{"name":"faber_build"}}"#
        let renew = #"{"method":"tools/call","params":{"name":"faber_review_run","arguments":{"op":"renew"}}}"#
        try pipe.fileHandleForWriting.write(contentsOf: Data("\(build)\n\(renew)\n".utf8))
        try pipe.fileHandleForWriting.close()
        MCPTransport.runStdio(input: pipe.fileHandleForReading, output: .nullDevice) { frame in
            if frame == Data(build.utf8) {
                started.signal()
                #expect(renewed.wait(timeout: .now() + 3) == .success)
            } else {
                #expect(started.wait(timeout: .now() + 3) == .success)
                renewed.signal()
            }
            return nil
        }
    }

    @Test("The catalog and dispatch agree on operation names, authority and queue selection")
    func catalog() throws {
        #expect(Set(ReviewOp.allCases.map(\.rawValue)) == Set(read + run + humanOnly))
        let v2Read = ["blades", "packet", "patchPreview", "attention", "trace"]
        let v2Run = ["patch"]
        let tools = MCPServer.toolDefinitions(includeOutputSchema: true)
        let registeredToolCount = MCPToolRegistry.legacyMacToolNames.count
            + MCPToolRegistry.allDesignToolNames.count
            + MCPToolRegistry.reviewToolNames.count
        #expect(registeredToolCount == 20)
        #expect(tools.count == 19)
        for (name, ops, readOnly) in [("faber_review_read", read + v2Read, true), ("faber_review_run", run + v2Run, false)] {
            let tool = try #require(tools.first { $0["name"] as? String == name })
            let annotations = try #require(tool["annotations"] as? [String: Bool])
            #expect(annotations["readOnlyHint"] == readOnly)
            let schema = try #require(tool["inputSchema"] as? [String: Any])
            let props = try #require(schema["properties"] as? [String: [String: Any]])
            if readOnly {
                for key in ["operationId", "traceId", "projectRoot", "viewMode", "path", "patchOp", "baseDigest", "patchParams"] {
                    #expect(props[key] != nil, "Missing faber_review_read property '\(key)'")
                }
            } else {
                for key in [
                    "projectRoot", "kind", "patchOp", "confirm", "baseDigest",
                    "path", "patchParams", "viewMode", "ruleTier", "ruleId", "detect", "rationale",
                ] {
                    #expect(props[key] != nil, "Missing faber_review_run property '\(key)'")
                }
            }
            #expect(Set(props["op"]?["enum"] as? [String] ?? []) == Set(ops))
            let mapped = MCPToolRegistry.cliOpToMCPToolMap.filter { $0.command == "review" && $0.tool == name }
            #expect(Set(mapped.map(\.op)) == Set(ops))
            for op in ops {
                let frame = Data(#"{"method":"tools/call","params":{"name":"\#(name)","arguments":{"op":"\#(op)"}}}"#.utf8)
                let control = readOnly || ["renew", "release", "stop", "unfollow"].contains(op)
                #expect(MCPTransport.isFastControlToolCallFrame(frame) == control)
                let wrongTool = readOnly ? "faber_review_run" : "faber_review_read"
                #expect(try mcp(["op": op], tool: wrongTool).exitCode == 2)
            }
            for profile in [DesignBuildProfile.macDesignDisabled, .offlinePortable] {
                #expect(!MCPToolRegistry.orthogonalToolNames(for: profile).contains(name))
                #expect(try mcp(["op": ops[0]], tool: name, profile: profile).exitCode == 3)
            }
        }
        for op in humanOnly {
            #expect(try mcp(["op": op, "operationId": "no-grant"], tool: "faber_review_run").exitCode == 5)
        }
        // review.v2 accessClass == 0 local-only human ops stay excluded from MCP enums and fail closed (exit 5).
        let v2LocalOnly = ["approve", "requestChanges", "prefer", "promoteScar"]
        for op in v2LocalOnly {
            let rec = try mcp(
                ["schema": "review.v2", "op": op, "operationId": "local-only", "outputId": "out_1"],
                tool: "faber_review_run"
            )
            #expect(rec.exitCode == 5)
            #expect(rec.code == "denied")
        }
        // review.v1 agent ops MUST still reject `path` on both read and run tools.
        #expect(try mcp(["op": "get", "outputId": "out_1", "path": "/tmp/x.png"], tool: "faber_review_read").exitCode == 2)
        #expect(try mcp(["op": "mark", "operationId": "m-path", "outputId": "out_1", "revisionId": "rev_1", "note": "nope", "path": "/tmp/x.png"], tool: "faber_review_run").exitCode == 2)
        // Verify ReviewCommands.decodeV2 accepts review.v2 patchPreview fields on faber_review_read.
        let previewDecoded = try ReviewCommands.decodeV2(
            [
                "schema": "review.v2",
                "op": "patchPreview",
                "path": "/tmp/example.md",
                "patchOp": "replaceNodeText",
                "baseDigest": String(repeating: "a", count: 64),
                "patchParams": ["nodeId": "p-1", "text": "Updated"],
            ],
            tool: "faber_review_read"
        )
        #expect(previewDecoded.op == .patchPreview)
        #expect(previewDecoded.path == "/tmp/example.md")
        #expect(previewDecoded.patchOp == "replaceNodeText")
        #expect(previewDecoded.patchParams?["text"] == .string("Updated"))

        // Verify attention and trace parse cleanly across CLI and MCP `faber_review_read`.
        if case .reviewV2(let attentionReq) = try ReviewCommands.parse(["attention", "--json"]) {
            #expect(attentionReq.op == .attention)
        } else {
            Issue.record("Expected faber review attention to parse as .reviewV2")
        }
        if case .reviewV2(let traceReq) = try ReviewCommands.parse(["trace", "rev_123", "--json"]) {
            #expect(traceReq.op == .trace)
            #expect(traceReq.traceId == "rev_123")
        } else {
            Issue.record("Expected faber review trace <id> to parse as .reviewV2")
        }
        let attentionDecoded = try ReviewCommands.decodeV2(
            ["schema": "review.v2", "op": "attention"],
            tool: "faber_review_read"
        )
        #expect(attentionDecoded.op == .attention)
        let traceDecoded = try ReviewCommands.decodeV2(
            ["schema": "review.v2", "op": "trace", "traceId": "pkt_123"],
            tool: "faber_review_read"
        )
        #expect(traceDecoded.op == .trace)
        #expect(traceDecoded.traceId == "pkt_123")
    }

    @Test("Offline discovery works with a missing daemon, including literal and stdin requests")
    func discovery() throws {
        let client = FaberDaemonClient(paths: .init(rootURL: Self.tempRoot))
        try ReviewCommands.$daemonClientOverride.withValue(client) {
            let offline = CLIRunner.run(arguments: ["review", "describe", "--json"])
            let description = try decode(offline)
            #expect(description.ok)
            #expect(Set(description.humanOnly.map(\.rawValue)) == Set(humanOnly))
            #expect(try mcp(["op": "describe"]) == description)
            #expect(try cli(["op": "describe"], stdin: true) == description)
            let literal = CLIRunner.run(arguments: ["review", "describe", "--request", "{}", "--json"])
            #expect(try decode(literal) == description)
            let gap = try cli(["op": "list"])
            #expect(gap.exitCode == 3)
            #expect(!gap.recovery.isEmpty)
            #expect(try mcp(["op": "list"]) == gap)
            let help = CLIRunner.run(arguments: ["review", "--help"])
            #expect(help.stdout.contains("--request"))
        }
    }

    @Test("Malformed, mismatched, unauthorized and oversized requests fail before dispatch")
    func strictRequests() throws {
        let client = FaberDaemonClient(paths: .init(rootURL: Self.tempRoot))
        try ReviewCommands.$daemonClientOverride.withValue(client) {
            let invalid: [[String: Any]] = [
                ["op": "describe", "unexpected": true],
                ["op": "describe", "path": "/tmp/external.png"],
                ["op": "status", "outputId": 1],
                ["op": "events", "outputId": "a", "after": NSNull()],
                ["op": "events", "outputId": "a", "after": true],
                ["op": "events", "outputId": "a", "after": -1],
                ["op": "mark", "outputId": "a", "revisionId": "r", "note": "missing operation id"],
                ["op": "mark", "operationId": "m", "outputId": "a", "revisionId": "r", "note": "bad point", "x": 2, "y": 1],
                ["op": "reply", "operationId": "r", "note": String(repeating: "a", count: 70_000)],
            ]
            for request in invalid {
                let local = try cli(request)
                #expect(local.exitCode == 2)
                #expect(try mcp(request) == local)
            }
            for args in [
                ["describe", "--request", "[]"],
                ["describe", "--request", #"{"op":"mark"}"#],
                ["describe", "--request", "{}", "--request", "{}"],
                ["open", "relative.png"],
                ["open", "--request", #"{"operationId":"op","path":"relative.png"}"#],
                ["describe", "--unknown"],
            ] {
                let output = CLIRunner.run(arguments: ["review"] + args + ["--json"])
                #expect(try decode(output).exitCode == 2)
            }
        }
    }

    @Test("Review a real PNG, replay agent writes across transports, then revoke access")
    func daemonParity() throws {
        let root = Self.tempRoot
        let paths = DaemonPaths(rootURL: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try FaberDaemonService(paths: paths)
        try service.start()
        defer { service.stop() }
        let file = root.appendingPathComponent("draft.png")
        let png = try MaterialPresets.generatePNGData(preset: .crispWhite, canvasSize: 32)
        try png.write(to: file, options: .atomic)
        let client = FaberDaemonClient(paths: paths, timeout: 5)
        try ReviewCommands.$daemonClientOverride.withValue(client) {
            let grant = try decode(CLIRunner.run(arguments: ["review", "open", file.path, "--json"]))
            let output = try #require(grant.outputId)
            let revision = try #require(grant.revisionId)
            let follow = try write("follow", output: output)
            #expect(follow.outputs.first?.following == true)
            _ = try write("unfollow", output: output)
            let mark = try write("mark", output: output, fields: [
                "revisionId": revision, "note": "Move higher", "x": 0.25, "y": 0.5, "zoom": 2,
            ])
            let issue = try #require(mark.issueId)
            var lease: [String: Any] = ["issueId": issue, "agent": "first"]
            let claim = try write("claim", output: output, fields: lease)
            let generation = try #require(claim.generation)
            lease["generation"] = generation
            _ = try write("renew", output: output, fields: lease)
            var reply = lease
            reply["note"] = "Updated the heading"
            _ = try write("reply", output: output, fields: reply)
            let updated = try MaterialPresets.generatePNGData(preset: .obsidian, canvasSize: 32)
            try updated.write(to: file, options: .atomic)
            let digest = try ReviewPNG.read(file).digest
            var delivery = lease
            delivery["digest"] = digest
            let delivered = try write("deliver", output: output, fields: delivery)
            #expect(delivered.revisionId == nil)
            let observed = try write("observe", output: output, fields: ["digest": digest])
            let newRevision = try #require(observed.revisionId)
            #expect(newRevision != revision)
            _ = try write("release", output: output, fields: lease)
            _ = try write("stop", output: output)
            reply["operationId"] = "stale-reply"
            reply["outputId"] = output
            reply["op"] = "reply"
            let stale = try cli(reply)
            #expect(stale.exitCode == 4)
            #expect(try mcp(reply) == stale)

            for op in read {
                var request: [String: Any] = ["op": op]
                if !["describe", "list"].contains(op) { request["outputId"] = output }
                if op == "evidence" { request["revisionId"] = revision }
                if op == "events" { request["after"] = mark.cursor }
                let receipt = try cli(request)
                #expect(receipt.ok)
                #expect(try mcp(request) == receipt)
                if op == "evidence" { #expect(receipt.data == png) }
                if op == "events" { #expect(receipt.events.first?.op == .claim) }
            }
            let revoked = try cli(["op": "revokeAccess", "operationId": "revoke", "outputId": output])
            #expect(revoked.ok)
            for request in [["op": "get", "outputId": output], ["op": "follow", "operationId": "follow", "outputId": output]] {
                let denied = try cli(request)
                #expect(denied.exitCode == 5)
                #expect(try mcp(request) == denied)
            }
        }
    }

    private func write(_ op: String, output: String, fields: [String: Any] = [:]) throws -> ReviewReceipt {
        var request = fields
        request["op"] = op
        request["operationId"] = op
        request["outputId"] = output
        let first = try cli(request, stdin: true)
        try #require(first.ok, "Review \(op) failed with \(first.message)")
        var expected = first
        expected.replayed = true
        #expect(try mcp(request) == expected)
        return first
    }

    private static var tempRoot: URL {
        URL(fileURLWithPath: "/private/tmp/f-review-\(UUID().uuidString.prefix(12))", isDirectory: true)
    }

    private func decode(_ output: CLIOutput) throws -> ReviewReceipt {
        let receipt = try JSONDecoder().decode(ReviewReceipt.self, from: Data(output.stdout.utf8))
        #expect(receipt.exitCode == output.exitCode)
        return receipt
    }

    private func cli(_ request: [String: Any], stdin: Bool = false) throws -> ReviewReceipt {
        let op = try #require(request["op"] as? String)
        let data = try JSONSerialization.data(withJSONObject: request)
        return try ReviewCommands.$stdinOverride.withValue(stdin ? data : nil) {
            let source = stdin ? "-" : String(decoding: data, as: UTF8.self)
            return try decode(CLIRunner.run(arguments: ["review", op, "--request", source, "--json"]))
        }
    }

    private func mcp(
        _ request: [String: Any],
        tool: String? = nil,
        profile: DesignBuildProfile = .macDesignEnabled
    ) throws -> ReviewReceipt {
        let op = try #require(request["op"] as? String)
        let name = tool ?? (read.contains(op) ? "faber_review_read" : "faber_review_run")
        let result = MCPServer.callTool(name: name, arguments: request, profile: profile, includeStructuredContent: true)
        let object = try #require(result["structuredContent"] as? [String: Any])
        let content = try #require((result["content"] as? [[String: String]])?.first?["text"])
        let receipt = try JSONDecoder().decode(ReviewReceipt.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(try JSONDecoder().decode(ReviewReceipt.self, from: Data(content.utf8)) == receipt)
        #expect(result["isError"] as? Bool == !receipt.ok)
        return receipt
    }
}
