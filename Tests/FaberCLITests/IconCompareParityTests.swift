import FaberCore
import Foundation
import Testing
@testable import FaberCLI
@testable import FaberPluginIconStudio

struct IconCompareParityTests {
    @Test func usageErrorsDoNotCreateAStateDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("board.json")
        for (action, args) in [("unknown", []), ("snapshot", []), ("add", []), ("pin", ["bad"]),
                               ("clear", ["extra"]), ("layout", ["invalid", "dark"]), ("move", ["bad", "0"])] {
            do {
                _ = try CLIRunner.runIconCompare(action: action, args: args, statePath: file.path, json: true)
                Issue.record("Invalid comparison command was accepted")
            } catch CLIError.usage { }
        }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        do {
            _ = try CLIRunner.runIconCompare(action: "move", args: [UUID().uuidString, "1"],
                                             statePath: file.path, json: true)
            Issue.record("Expected validation failure for unknown UUID")
        } catch CLIError.validationFailed { }
    }

    @Test func comparisonCommandsShareOneBoard() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("board.json")
        let live = IconCompareRecord(title: "Studio", subtitle: "", pixelWidth: 10, pixelHeight: 10, kind: .liveStudio)
        let a = IconCompareRecord(title: "A", subtitle: "", pixelWidth: 10, pixelHeight: 10, kind: .importedFile)
        let b = IconCompareRecord(title: "B", subtitle: "", pixelWidth: 10, pixelHeight: 10, kind: .importedFile)
        try IconComparisonBoard.saveState(.init(items: [live, a, b]), to: url)
        func invoke(_ action: String, _ args: [String]) throws -> IconCompareBoardState {
            let cli = try CLIParser.parseIconCompare([action] + args + ["--json", "--state", url.path])
            let mcp = try MCPServer.buildIconCommand(["op": "compare", "action": action, "args": args, "state": url.path])
            #expect(mcp == cli)
            let result = try CLIRunner.runIconCompare(action: action, args: args, statePath: url.path, json: true)
            let decoded = try JSONDecoder().decode(IconCompareBoardState.self, from: Data(result.stdout.utf8))
            #expect(try IconComparisonBoard.loadState(from: url) == decoded)
            return decoded
        }
        let layout = try invoke("layout", ["compact", "dark"])
        #expect(layout.density == "compact" && layout.backdrop == "dark")
        _ = try invoke("pin", [b.id.uuidString])
        let moved = try invoke("move", [b.id.uuidString, String(Int.min)])
        #expect(moved.items.first?.id == b.id)
        _ = try invoke("select", [a.id.uuidString])
        let cleared = try invoke("clear", [])
        #expect(cleared.items.map(\.id) == [b.id, live.id])
        #expect(cleared.selectedItemID == nil)
        _ = try invoke("remove", [b.id.uuidString])
        #expect(throws: (any Error).self) { _ = try invoke("remove", [live.id.uuidString]) }
        #expect(try invoke("list", []).items == [live])
    }
}
