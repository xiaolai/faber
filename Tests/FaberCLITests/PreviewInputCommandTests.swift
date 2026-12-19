import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

struct PreviewInputCommandTests {
    private let flags = ["--session", "s1", "--epoch", "4", "--width", "720", "--height", "960", "--action"]
    private var arguments: [String: Any] {
        ["op": "input", "session": "s1", "epoch": 4, "width": 720, "height": 960,
         "action": ["op": "tap", "norm": [0.25, 0.5]] as [String: Any]]
    }

    @Test func explicitFrameRequired() throws {
        let action = #"{"op":"tap","norm":[0.25,0.5]}"#
        let cli = try CLIParser.parseTarget(["input"] + flags + [action, "--json"])
        #expect(try MCPServer.buildTargetCommand(arguments) == cli)
        for key in ["session", "epoch", "width", "height", "action"] {
            var missing = arguments
            missing[key] = nil
            #expect(throws: (any Error).self) { try MCPServer.buildTargetCommand(missing) }
            var args = flags + [action]
            let index = try #require(args.firstIndex(of: "--" + key))
            args.removeSubrange(index...(index + 1))
            #expect(throws: (any Error).self) { try PreviewInputCommand.parse(args) }
        }
        for invalid in [true, 2.5, "4", -1] as [Any] {
            var bad = arguments
            bad["epoch"] = invalid
            #expect(throws: (any Error).self) { try MCPServer.buildTargetCommand(bad) }
        }
        #expect(throws: (any Error).self) { try PreviewInputCommand.parse(flags + [action, "--epoch", "6"]) }
        #expect(throws: (any Error).self) { try PreviewInputCommand.parse(flags + [#"{"op":"tap","norm":[2,0]}"#]) }
    }

    @Test(arguments: ["ack", "lost", "malformed", "rpc", "wrongEpoch"])
    func noReplayOrEcho(_ kind: String) throws {
        let raw = #"{"op":"type","text":"sample-private-text"}"#
        #expect(throws: (any Error).self) { try PreviewInputCommand.parse(flags + [raw]) }
        let cli = try PreviewInputCommand.parse(flags + ["-"], stdin: { Data(raw.utf8) })
        var mcp = arguments
        mcp["action"] = ["op": "type", "text": "sample-private-text"]
        #expect(try MCPServer.buildTargetCommand(mcp) == cli)
        guard case .target(.input(let request)) = cli else { Issue.record("Missing input"); return }
        var count = 0
        let output = try PreviewInputCommand.dispatch(request) { method, params in
            count += 1
            #expect(method == "preview.input")
            #expect(try params.decode(PreviewInputRequest.self) == request)
            if kind == "lost" { throw POSIXError(.ECONNRESET) }
            if kind == "rpc" { throw JSONRPCError(code: -32602, message: raw) }
            return .object(["dispatched": .bool(true), "echo": .string(raw),
                            "epoch": .unsigned(kind == "wrongEpoch" ? 5 : 4), "seq": .unsigned(8),
                            "effect": .string(kind == "malformed" ? "verified" : "unverified")])
        }
        #expect(count == 1)
        #expect((output.exitCode == 0) == (kind == "ack"))
        #expect(!output.stdout.contains("sample-private-text"))
        #expect(output.stderr.isEmpty)
        let response = try JSONDecoder().decode([String: JSONValue].self, from: Data(output.stdout.utf8))
        #expect(response["verified"] == .bool(false))
        #expect(response["effect"] == .string("unverified"))
        if kind == "ack" {
            #expect(try response["seq"]?.decode(UInt64.self) == 8)
        } else {
            #expect(response["retryable"] == .bool(false))
            #expect(MCPTransport.toolResult(output)["isError"] as? Bool == true)
        }
    }
}
