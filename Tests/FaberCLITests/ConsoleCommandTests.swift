import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

struct ConsoleCommandTests {
    @Test(arguments: ConsoleOperation.allCases)
    func sameConsole(_ op: ConsoleOperation) throws {
        let request: [String: Any] = ["session": "isolated", "epoch": 3, "x": 0.3, "y": 0.7, "note": "Note"]
        let json = try JSONSerialization.data(withJSONObject: request)
        let cli = try CLIParser.parseTarget([op.rawValue, "--request", String(decoding: json, as: UTF8.self), "--json"])
        #expect(try MCPServer.buildTargetCommand(["op": op.rawValue, "request": request]) == cli)
        let body = String(decoding: json, as: UTF8.self)
        #expect(try MCPServer.buildTargetCommand(["op": op.rawValue, "request": request, "id": NSNull()]) == cli)
        #expect(try CLIParser.parseTarget([op.rawValue, "--json", "--request", body]) == cli)
        #expect(throws: (any Error).self) {
            try MCPServer.buildTargetCommand(["op": op.rawValue, "request": request, "id": "wrong"])
        }
        for invalid in [["--request", body], ["--request", "--json", body], ["--json", "--request", body, "--json"]] {
            #expect(throws: (any Error).self) { try CLIParser.parseTarget([op.rawValue] + invalid) }
        }
        for bad in [#"{"session":"s"}"#, #"{"session":"","epoch":2}"#, #"{"session":"s","epoch":1,"agentOverride":true}"#] {
            #expect(throws: (any Error).self) { try ConsoleCommand.make(op, Data(bad.utf8)) }
        }
    }
}
