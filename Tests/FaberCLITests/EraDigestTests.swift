import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

struct EraDigestTests {
    @Test func reportsTheSameSevenPlatformsAsAtlas() throws {
        let output = CLIRunner.run(arguments: ["hig", "eras", "--json"])
        #expect(output.exitCode == 0)
        let cards = try JSONDecoder().decode([EraRuntimeCard].self, from: Data(output.stdout.utf8))
        #expect(Set(cards.map(\.platformKey)) == ["ios", "macos", "linux", "android", "harmony", "windows", "web"])
        #expect(CLIRunner.run(arguments: ["hig", "eras", "a", "b", "--json"]).exitCode != 0)
    }

    @Test func adoptionRequiresKnownEarlierVersion() {
        for (current, expected) in [("26.0", true), ("27.0", false), ("28.0", false), ("invalid", false)] {
            let yaml = "platforms:\n  ios:\n    targetOS: \(current)\n"
            let cards = FaberEraDigest.cards(guidelinesDirectory: nil, projectYAML: yaml)
            #expect(cards.first { $0.platformKey == "ios" }?.canAdopt == expected)
        }
        #expect(FaberEraDigest.cards(guidelinesDirectory: nil, projectYAML: nil).allSatisfy { !$0.canAdopt })
    }

    @Test func missingOrMalformedEvidenceNeverMeansReady() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "pins.lock.json")
        func cards() -> [EraRuntimeCard] { FaberEraDigest.cards(guidelinesDirectory: dir, projectYAML: nil) }
        #expect(cards().allSatisfy { $0.needsAttention })
        for value in ["invalid", "{}", #"{"platforms":{"ios":{"runtimeImageSHA256":"x"}}}"#] {
            try Data(value.utf8).write(to: url)
            #expect(cards().allSatisfy { $0.needsAttention })
        }
        let data = ["platforms": ["ios": ["runtimeImageSHA256": String(repeating: "a", count: 64)]]]
        try JSONEncoder().encode(data).write(to: url)
        #expect(cards().filter { !$0.needsAttention }.map(\.platformKey) == ["ios"])
        #expect(cards().first { $0.platformKey == "ios" }?.toolsChip == "Tools · Runtime pinned")
    }
}
