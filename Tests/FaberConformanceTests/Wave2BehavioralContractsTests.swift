import FaberConformance
import Foundation
import Testing

@Suite("Wave 2 — Behavioral Contracts & Semantic Tree Snapshots")
struct Wave2BehavioralContractsTests {
    @Test("GuidelinesRegistry loads all behavioral_contracts from guidelines/crosswalk.yaml")
    func loadsAllBehavioralContracts() throws {
        let registry = GuidelinesRegistry()
        let contracts = try registry.loadBehavioralContracts()
        #expect(contracts.count >= 10)

        let selection = try registry.behavioralContract(id: "selection-preservation")
        let resolved = try #require(selection)
        #expect(resolved.oracleVerification == "accessibility_dom")
        #expect(!resolved.sharedInvariants.isEmpty)
        #expect(resolved.platforms["macos"]?.verificationProbe.isEmpty == false)
        #expect(resolved.platforms["web"]?.nativeConstructs.isEmpty == false)

        let unknown = try registry.behavioralContract(id: "nonexistent-contract")
        #expect(unknown == nil)
    }

    @Test("SemanticTreeSnapshot normalizes roles, strips volatile refs, emits YAML, and diffs")
    func semanticTreeRoundTripAndDiff() throws {
        let base = SemanticTreeDocument(
            platform: "macos",
            route: "home",
            state: "populated-light-en",
            children: [
                SemanticTreeNode(
                    role: "AXWindow",
                    name: "  Faber   Studio ",
                    id: "ax-42",
                    boundsBucket: SemanticTreeSnapshot.boundsBucket(x: 0, y: 0, width: 1280, height: 800),
                    children: [
                        SemanticTreeNode(
                            role: "AXButton",
                            name: "Save",
                            id: "faber.save",
                            state: ["disabled", "selected"],
                            boundsBucket: SemanticTreeSnapshot.boundsBucket(x: 100, y: 60, width: 96, height: 32)
                        ),
                    ]
                ),
            ]
        )

        #expect(base.children[0].role == "window")
        #expect(base.children[0].name == "Faber Studio")
        #expect(base.children[0].id == nil)
        #expect(base.children[0].children?[0].state == ["selected", "disabled"])

        let data = try JSONEncoder().encode(base)
        let decoded = try JSONDecoder().decode(SemanticTreeDocument.self, from: data)
        #expect(decoded == base)

        let yaml = SemanticTreeSnapshot.emitYAML(base)
        #expect(yaml.contains("platform: macos"))
        #expect(yaml.contains("state: [selected, disabled]"))
        #expect(!yaml.contains("ax-42"))

        let sameDiff = SemanticTreeSnapshot.diff(expected: base, actual: decoded)
        #expect(sameDiff.matched)
        #expect(sameDiff.entryCount == 0)

        let drifted = SemanticTreeDocument(
            platform: "macos",
            route: "home",
            state: "populated-light-en",
            children: [
                SemanticTreeNode(
                    role: "window",
                    name: "Faber Studio",
                    boundsBucket: "x0_y0_w40_h25",
                    children: [
                        SemanticTreeNode(
                            role: "button",
                            name: "Apply",
                            id: "faber.save",
                            state: ["selected"],
                            boundsBucket: "x3_y2_w3_h1"
                        ),
                        SemanticTreeNode(
                            role: "button",
                            name: "Cancel"
                        ),
                    ]
                ),
            ]
        )

        let diff = SemanticTreeSnapshot.diff(expected: base, actual: drifted)
        #expect(!diff.matched)
        #expect(diff.entries.contains { $0.kind == "changed" && $0.field == "name" })
        #expect(diff.entries.contains { $0.kind == "changed" && $0.field == "state" })
        #expect(diff.entries.contains { $0.kind == "added" })

        let findings = SemanticTreeSnapshot.toFindings(
            diff,
            cellId: "home-populated-light-en",
            snapshotPath: SemanticTreeSnapshot.snapshotURL(
                projectRoot: URL(fileURLWithPath: "/tmp/example-project"),
                platform: "macos",
                route: "home",
                state: "populated-light-en"
            ),
            source: "native-apple"
        )
        #expect(findings.count == 1)
        #expect(findings[0].ruleId == "SEM-TREE-DIFF")
        #expect(findings[0].confidence == "measured")
        #expect(findings[0].path.hasSuffix(".faber/snapshots/macos/home/populated-light-en.tree.yaml"))
    }
}
