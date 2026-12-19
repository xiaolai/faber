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
        for bad in [#"{"session":"s"}"#, #"{"session":"","epoch":2}"#, #"{"session":"s","epoch":1,"agentOverride":true}"#] {
            #expect(throws: (any Error).self) { try ConsoleCommand.make(op, Data(bad.utf8)) }
        }
    }
}
