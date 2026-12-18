import FaberProtocol
import Foundation
import Testing

@Suite("Synthetic export sheet review pilot")
struct ReviewPilotFixturesTests {
    private struct Fixture: Decodable {
        struct Source: Decodable {
            let manifest: String
            let version: Int
            let project: String
            let target: String
            let route: String
        }

        struct Artifacts: Decodable {
            let format: String
            let sameDimensions: Bool
        }

        struct Scenario: Decodable, Equatable {
            let id: String
            let label: String
            let selectionInImage: [String]
            let expected: Outcome
        }

        enum Outcome: String, Decodable {
            case baseline, candidate, returnForCorrection, visualPassCompanionEvidenceMissing
        }

        let schema: String
        let status: String
        let reviewSchema: String
        let source: Source
        let artifacts: Artifacts
        let prompt: String
        let followUp: String
        let requiredSelection: [String]
        let candidateArrivalOrder: [String]
        let cases: [Scenario]
    }

    private var examples: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("examples")
    }

    private func loadFixture() throws -> Fixture {
        let data = try Data(contentsOf: examples.appendingPathComponent("review-pilot.v1.json"))
        return try JSONDecoder().decode(Fixture.self, from: data)
    }

    @Test func sourceAndContract() throws {
        let fixture = try loadFixture()
        #expect(fixture.schema == "review-pilot.v1")
        #expect(fixture.status == "synthetic")
        #expect(fixture.reviewSchema == ReviewReceipt.descriptionReceipt.schema)
        #expect(fixture.artifacts.format == "png")
        #expect(fixture.artifacts.sameDimensions)

        #expect(fixture.source.manifest == "export-sheet.yaml")
        let scene = try FaberManifest.load(from: examples.appendingPathComponent(fixture.source.manifest))
        #expect(scene.version == fixture.source.version)
        #expect(scene.project.id == fixture.source.project)
        let target = try #require(scene.targets[fixture.source.target])
        let route = try #require(scene.routes[fixture.source.route])
        #expect(route.targets[fixture.source.target]?.open == "icon-studio.export-sheet")
        let args = try #require(target.launchArgs)
        let selectionPosition = try #require(args.firstIndex(of: "--design-fixture-selection"))
        let selection = try #require(args.dropFirst(selectionPosition + 1).first)
        #expect(selection.split(separator: ",").map(String.init) == fixture.requiredSelection)
        #expect(fixture.requiredSelection == ["apple", "web"])
    }

    @Test func controlledScenarios() throws {
        let fixture = try loadFixture()
        #expect(fixture.cases.map(\.id) == ["A", "B", "C", "D", "E"])
        #expect(fixture.cases.allSatisfy { !$0.label.isEmpty })
        #expect(Set(fixture.cases.map(\.label)).count == 5)
        #expect(fixture.candidateArrivalOrder == ["C", "B"])
        #expect(fixture.cases.filter { $0.expected == .baseline }.map(\.id) == ["A"])
        #expect(fixture.cases.filter { $0.expected == .candidate }.map(\.id) == ["B", "C"])
        let loss = try #require(fixture.cases.first { $0.expected == .returnForCorrection })
        #expect(loss.id == "D")
        #expect(Set(loss.selectionInImage) == Set(fixture.requiredSelection + ["android"]))
        let missing = try #require(fixture.cases.first { $0.expected == .visualPassCompanionEvidenceMissing })
        #expect(missing.id == "E")
        #expect(fixture.cases.filter { $0.id != loss.id }.allSatisfy {
            $0.selectionInImage == fixture.requiredSelection
        })

        for (index, note) in [fixture.prompt, fixture.followUp].enumerated() {
            try ReviewRequest(op: .mark, operationId: "mark-\(index)", outputId: "output",
                              revisionId: "revision", note: note).validate()
        }
    }
}
