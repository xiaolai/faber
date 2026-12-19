import Foundation
import FaberProtocol
import Testing

@Suite("Project parsing through the protocol boundary")
struct ProjectBoundaryTests {
    @Test func scalarsAndLocations() throws {
        #expect(try YAMLParser.parse(#"[0o20, 16.0, "\0", 9223372036854775807]"#)
            == .array([.integer(16), .number(16), .string("\0"), .integer(.max)]))
        #expect(throws: YAMLParseError.self) { try YAMLParser.parse("é: one\ne\u{301}: two") }
        do {
            _ = try YAMLParser.parse("a: 1\r\n🧑‍💻: .inf")
            Issue.record("Infinite number accepted")
        } catch let error as YAMLParseError {
            #expect(error.line == 2)
            #expect(error.column == 4)
        }
    }

    @Test func flowArgumentsAndTargetScopedBindings() throws {
        let yaml = """
        version: 1
        project: {id: test, name: Test}
        targets: {a: {platform: web}, b: {platform: ios}}
        fixtures: {seed: {b: {ready: home}}}
        routes: {home: {title: Inbox, a: {open: /}, b: {open: /}}}
        flows: {f: [{from: home, to: detail, action: {op: swipe, x: 1, y: 2, endX: 3, endY: 4}}]}
        matrix: {m: {target: b, route: home, fixture: seed}}
        """
        _ = try FaberManifest.parse(yaml: yaml)
        for bad in [yaml.replacingOccurrences(of: ", endY: 4", with: ""),
                    yaml.replacingOccurrences(of: "target: b", with: "target: a"),
                    yaml.replacingOccurrences(of: "target: b", with: "target: title")] {
            #expect(throws: ManifestError.self) { try FaberManifest.parse(yaml: bad) }
        }
    }
}
