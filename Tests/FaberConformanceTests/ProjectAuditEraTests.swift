import CryptoKit
import FaberSpecRegistry
import Foundation
import Testing
@testable import FaberConformance

@Suite("Project audit era preflight")
struct ProjectAuditEraTests {
    private let harness = """
    version: 1
    project: {id: demo, name: Demo}
    targets: {web: {platform: web}}
    """
    private let eras = "\nplatforms: {web: {baseline: '2026', wcag: '2.2'}, linux: {gtk: '4.16', libadwaita: '1.8'}}"

    @Test func missingEraPinOrRulesNeverPass() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bridge = UnifiedAuditBridge(objects: root.appending(path: "objects"))
        let yaml = root.appending(path: "faber.yaml")
        let lock = root.appending(path: "faber.lock.json")
        try Data(harness.utf8).write(to: yaml)
        let options = UnifiedAuditOptions(targetPath: root)
        let missing = try bridge.run(options: options)
        #expect(missing.exitCode == 3)
        #expect(missing.reason?.contains("platforms") == true)
        try Data((harness + eras).utf8).write(to: yaml)
        let noPin = try bridge.run(options: options)
        #expect(noPin.exitCode == 3)
        #expect(noPin.reason?.contains("faber.lock.json") == true)
        let review = try bridge.run(options: .init(targetPath: root, rubricAudit: true))
        #expect(review.verdict == .skipped && review.exitCode == 0)
        #expect(review.rubric != nil && review.findings.isEmpty)
        #expect(try bridge.run(options: .init(targetPath: root, staticAudit: true, rubricAudit: true)).exitCode == 3)
        try JSONEncoder().encode(FaberSpecRegistry.shared.pin).write(to: lock)
        let policy = try ProjectAuditPolicy.resolve(target: root, platform: .linux, objects: root.appending(path: "objects"))
        #expect(policy?.metadata["linux.adw.window"] != nil)
        #expect(try bridge.run(options: .init(targetPath: root, platform: .ios)).exitCode == 3)
        try FileManager.default.removeItem(at: yaml)
        #expect(try bridge.run(options: options).exitCode == 3)
    }

    #if !FABER_APP_STORE
    @Test func archivedWebRuleChecksTargetBeforeBaseline() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let objects = root.appending(path: "objects")
        try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bridge = UnifiedAuditBridge(objects: objects)
        let yaml = root.appending(path: "faber.yaml")
        let lock = root.appending(path: "faber.lock.json")
        try Data((harness + eras).utf8).write(to: yaml)
        try Data(#"<div onClick="go()">Open</div>"#.utf8).write(to: root.appending(path: "index.html"))
        let current = FaberSpecRegistry.shared
        try JSONEncoder().encode(current.pin).write(to: lock)
        let options = UnifiedAuditOptions(targetPath: root)
        let result = try bridge.run(options: options)
        #expect(result.exitCode == 1, "\(result.reason ?? "No reason")")
        #expect(result.findings.contains { $0.ruleId == "web.a11y.div-click" })

        func archive(_ data: Data) throws -> String {
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            try data.write(to: objects.appending(path: hash))
            return hash
        }
        let bytes = FaberSpecRegistry.bundledObjects
        for data in bytes.values { _ = try archive(data) }
        let aggregate = try #require(bytes[current.pin.guidelinesSHA256])
        @discardableResult
        func pinPack(_ rules: String) throws -> String {
            let digest = try archive(Data(rules.utf8))
            var document = try #require(JSONSerialization.jsonObject(with: aggregate) as? [String: Any])
            var platforms = try #require(document["platforms"] as? [String: [String: Any]])
            platforms["web"]?["rulesSHA256"] = digest
            document["platforms"] = platforms
            document["release"] = "fixture"
            let pin = try GuidelinesPin(guidelinesRelease: "fixture", guidelinesSHA256: archive(JSONSerialization.data(withJSONObject: document)))
            try JSONEncoder().encode(pin).write(to: lock)
            return digest
        }

        // A pack predating a rule has no since/until fields or exclusion for
        // it. Current analyzers must not reintroduce the rule via fallbacks.
        try pinPack("""
        schema_version: "1.0"
        platform: web
        rules:
          - id: web.focus.outline-none
            severity: error
          - id: a11y.name.missing
            severity: error
        """)
        let historic = try bridge.run(options: options)
        #expect(historic.exitCode == 0)
        #expect(historic.findings.isEmpty)
        let css = root.appending(path: "theme.css")
        try Data("button { color: #123456; }\n/* faber-allow: WEB-CLICKABLE-NONSEMANTIC old */".utf8).write(to: css)
        let observation = root.appending(path: "inspect.json")
        try Data("""
        {"platform":"web","consistency":"instrumented","settle":"stable",
         "viewport":{"x":0,"y":0,"width":1280,"height":800},
         "nodes":[{"ref":"@e1","role":"button","name":"","interactive":true,"visible":true,
                   "bounds":{"x":15,"y":15,"width":18,"height":18},"hit":{"x":15,"y":15,"width":18,"height":18}}]}
        """.utf8).write(to: observation)
        let mixed = try bridge.run(options: .init(targetPath: root, inspectJSONURL: observation, liveAudit: true))
        #expect(Set(mixed.findings.map(\.ruleId)) == ["TOK-002", "a11y.name.missing"])
        #expect(mixed.suppressed.isEmpty)
        try FileManager.default.removeItem(at: css)
        let rules = String(decoding: try #require(current.rulePacks[.web]), as: UTF8.self)
            .replacingOccurrences(of: "- id: web.a11y.div-click", with: "- id: web.a11y.div-click\n    since: '2027'\n    until: '2028'")
        let digest = try pinPack(rules)
        let earlier = try bridge.run(options: options)
        #expect(earlier.exitCode == 0, "\(earlier.reason ?? "No reason")")
        #expect(!earlier.findings.contains { $0.ruleId == "web.a11y.div-click" })
        try Data((harness + eras.replacingOccurrences(of: "2026", with: "2028")).utf8).write(to: yaml)
        #expect(try bridge.run(options: options).exitCode == 1)
        try FileManager.default.removeItem(at: objects.appending(path: digest))
        #expect(try bridge.run(options: options).exitCode == 3)
    }
    #endif
}
