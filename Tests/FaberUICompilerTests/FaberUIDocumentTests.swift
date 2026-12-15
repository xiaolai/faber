import FaberSpecRegistry
import FaberTokens
import Foundation
import Testing
@testable import FaberUICompiler

@Suite("FaberUIDocument Schema v1 Tests")
struct FaberUIDocumentTests {

    @Test("All 4 closed archetypes round-trip through canonical JSON")
    func roundTripAllFourArchetypes() throws {
        #expect(UIArchetype.allCases.count == 4)
        for archetype in UIArchetype.allCases {
            let doc = try FaberUIDocument.starter(archetype: archetype)
            let json = try doc.canonicalJSONString()
            let reparsed = try FaberUIDocument(jsonString: json)
            #expect(reparsed == doc)
            #expect(reparsed.states.count == 7)
            #expect((8...10).contains(reparsed.fixtures.count))
            #expect(reparsed.symbolTable.symbol(for: "action.compose")?.sfSymbol == "square.and.pencil")
        }
    }

    @Test("Rejects raw numeric literal in layout/spacing/region properties")
    func rejectsRawNumericLiterals() throws {
        let doc = try FaberUIDocument.starter(archetype: .studioThreePane)
        var json = try doc.canonicalJSONString()
        // Inject a raw numeric literal into paddingToken
        json = json.replacingOccurrences(of: "\"paddingToken\" : \"space.md\"", with: "\"paddingToken\" : 16")

        do {
            _ = try FaberUIDocument(jsonString: json)
            Issue.record("Expected FaberUIError.rawNumericLiteral to be thrown")
        } catch let error as FaberUIError {
            if case .rawNumericLiteral(let path, _) = error {
                #expect(path.contains("paddingToken"))
            } else {
                Issue.record("Expected rawNumericLiteral, got \(error)")
            }
        }
    }

    @Test("Rejects unknown top-level property (additionalProperties: false)")
    func rejectsUnknownTopLevelProperty() throws {
        let doc = try FaberUIDocument.starter(archetype: .listDetail)
        var obj = try JSONSerialization.jsonObject(with: Data(doc.canonicalJSONString().utf8)) as! [String: Any]
        obj["customHack"] = "forbidden"
        let data = try JSONSerialization.data(withJSONObject: obj)

        do {
            _ = try FaberUIDocument(jsonData: data)
            Issue.record("Expected FaberUIError.unknownProperty to be thrown")
        } catch let error as FaberUIError {
            #expect(error == .unknownProperty(path: "$", key: "customHack"))
        }
    }

    @Test("Rejects unknown nested property (additionalProperties: false)")
    func rejectsUnknownNestedProperty() throws {
        let doc = try FaberUIDocument.starter(archetype: .settingsGrouped)
        var obj = try JSONSerialization.jsonObject(with: Data(doc.canonicalJSONString().utf8)) as! [String: Any]
        var foldable = obj["foldablePolicy"] as! [String: Any]
        foldable["extraPosture"] = "invalid"
        obj["foldablePolicy"] = foldable
        let data = try JSONSerialization.data(withJSONObject: obj)

        do {
            _ = try FaberUIDocument(jsonData: data)
            Issue.record("Expected FaberUIError.unknownProperty to be thrown")
        } catch let error as FaberUIError {
            #expect(error == .unknownProperty(path: "$.foldablePolicy", key: "extraPosture"))
        }
    }

    @Test("Rejects invalid archetype outside closed 4-archetype enum")
    func rejectsInvalidArchetype() throws {
        let doc = try FaberUIDocument.starter(archetype: .studioThreePane)
        var obj = try JSONSerialization.jsonObject(with: Data(doc.canonicalJSONString().utf8)) as! [String: Any]
        obj["archetype"] = "dashboard.custom-grid"
        let data = try JSONSerialization.data(withJSONObject: obj)

        do {
            _ = try FaberUIDocument(jsonData: data)
            Issue.record("Expected FaberUIError.invalidArchetype to be thrown")
        } catch let error as FaberUIError {
            #expect(error == .invalidArchetype("dashboard.custom-grid"))
        }
    }

    @Test("Rejects utility.menu-bar targeting Web in faber.ui.json")
    func rejectsMenuBarOnWebInDocument() throws {
        do {
            _ = try FaberUIDocument.starter(archetype: .utilityMenuBar, targets: [.macos, .web])
            Issue.record("Expected FaberUIError.unsupportedArchetypeForPlatform")
        } catch let error as FaberUIError {
            #expect(error == .unsupportedArchetypeForPlatform(archetype: .utilityMenuBar, platform: .web))
        }
    }

    @Test("Rejects incomplete Calm 7-State contract")
    func rejectsIncompleteCalmStates() throws {
        let doc = try FaberUIDocument.starter(archetype: .listDetail)
        var obj = try JSONSerialization.jsonObject(with: Data(doc.canonicalJSONString().utf8)) as! [String: Any]
        obj["states"] = ["resting", "active"]
        let data = try JSONSerialization.data(withJSONObject: obj)

        do {
            _ = try FaberUIDocument(jsonData: data)
            Issue.record("Expected FaberUIError.invalidStateContract")
        } catch let error as FaberUIError {
            if case .invalidStateContract = error {
                // expected
            } else {
                Issue.record("Expected invalidStateContract, got \(error)")
            }
        }
    }

    @Test("Rejects sparse fixture matrix outside 8-10 cells")
    func rejectsInvalidFixtureCount() throws {
        let doc = try FaberUIDocument.starter(archetype: .listDetail)
        var obj = try JSONSerialization.jsonObject(with: Data(doc.canonicalJSONString().utf8)) as! [String: Any]
        let fixtures = obj["fixtures"] as! [[String: Any]]
        obj["fixtures"] = Array(fixtures.prefix(3))
        let data = try JSONSerialization.data(withJSONObject: obj)

        do {
            _ = try FaberUIDocument(jsonData: data)
            Issue.record("Expected FaberUIError.invalidFixtureMatrix")
        } catch let error as FaberUIError {
            if case .invalidFixtureMatrix = error {
                // expected
            } else {
                Issue.record("Expected invalidFixtureMatrix, got \(error)")
            }
        }
    }
}
