import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

struct ScreenSharingCommandTests {
    @Test func explicitDestinations() throws {
        #expect(try CLIParser.parse(["screen-sharing", "--host", "example.invalid", "--json"])
            == .screenSharing(.machine("example.invalid", 5900, json: true)))
        #expect(try CLIParser.parse(["screen-sharing", "--host", "::1", "--port", "6000"])
            == .screenSharing(.machine("::1", 6000, json: false)))
        #expect(try CLIParser.parse(["screen-sharing", "--guest", "linux", "--name", "demo",
                                     "--session", "live", "--epoch", "4", "--json"])
            == .screenSharing(.guest(.linux, "demo", session: "live", epoch: 4, json: true)))
    }

    @Test func ambiguousOrIncomplete() {
        for options in [["--guest", "windows"], ["--host", "x", "--guest", "linux", "--name", "g"],
                        ["--guest", "linux", "--name", "g", "--session", "s"],
                        ["--guest", "linux", "--name", "g", "--epoch", "4"],
                        ["--guest", "ios", "--name", "g"], ["--host", "x", "--port", "0"],
                        ["--host", "x", "--port", "65536"], ["--host", "x", "--host", "y"]] {
            #expect(throws: CLIError.self) { try CLIParser.parse(["screen-sharing"] + options) }
        }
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
}
