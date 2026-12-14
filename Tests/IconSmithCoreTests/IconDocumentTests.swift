import Foundation
import Testing
@testable import IconSmithCore

@Suite("IconDocument Tests")
struct IconDocumentTests {
    @Test("Default document includes all six platforms and validates cleanly")
    func defaultDocumentValidates() throws {
        let doc = IconDocument(name: "IconSmith", bundleIdentifier: "com.xiaolai.iconsmith")
        #expect(doc.schemaVersion == IconDocument.currentSchemaVersion)
        #expect(doc.targets.count == 6)
        #expect(doc.validate().isEmpty)

        let data = try JSONEncoder().encode(doc)
        let decoded = try JSONDecoder().decode(IconDocument.self, from: data)
        #expect(decoded == doc)
    }

    @Test("Validation flags empty name and empty targets")
    func validationDetectsInvalidDocument() {
        let doc = IconDocument(name: "   ", targets: [])
        let issues = doc.validate()
        #expect(issues.count == 2)
    }
}
