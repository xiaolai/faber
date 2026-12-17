import FaberProtocol
import Foundation
import Testing

@Suite("YAML manifest syntax")
struct YAMLParserTests {
    @Test func blockAndFlow() throws {
        let source = #"""
        ---
        # YAML 1.2 keeps 'on' and 'yes' as strings.
        on: yes
        items:
          - name: 'A #1''s title' # trailing comment
            options: {url: https://example.com/a#b, "inner": [1, 2.5, null, TRUE, false]}
            args:
              - --path
              - "two\nlines\u0021"
          - {name: "B", args: []}
        ...
        """#
        #expect(try YAMLParser.parse(source) == .object([
            "on": .string("yes"),
            "items": .array([
                .object([
                    "name": .string("A #1's title"),
                    "options": .object([
                        "url": .string("https://example.com/a#b"),
                        "inner": .array([.integer(1), .number(2.5), .null, .bool(true), .bool(false)]),
                    ]),
                    "args": .array([.string("--path"), .string("two\nlines!")]),
                ]),
                .object(["name": .string("B"), "args": .array([])]),
            ]),
        ]))
    }

    @Test func colonsInsideKeys() throws {
        #expect(try YAMLParser.parse("event:id: {https://example.com: ok}") == .object([
            "event:id": .object(["https://example.com": .string("ok")]),
        ]))
    }

    @Test func multilineAndEmptyValues() throws {
        let source = """
        key: [ # broken over lines
          {a: -12, b: 1e-2, c: 0xFF, d: 0o10},
          '~', "false", {}, # trailing comma
        ]
        empty:
        steps:
        - - one
          - two
        """
        #expect(try YAMLParser.parse(source.replacingOccurrences(of: "\n", with: "\r\n")) == .object([
            "key": .array([
                .object(["a": .integer(-12), "b": .number(0.01), "c": .integer(255), "d": .integer(8)]),
                .string("~"), .string("false"), .object([:]),
            ]),
            "empty": .null, "steps": .array([.array([.string("one"), .string("two")])]),
        ]))
    }

    @Test(arguments: [
        ("a:\n\tb: 1", 2, 1),
        ("a:\n  b: 1\n  b: 2", 3, 3),
        ("a: {b: 1, b: 2}", 1, 11),
        ("a: *unknown", 1, 4),
        ("a: [1, &base x]", 1, 8),
        ("a: [1, 2", 1, 9),
        ("a: {b: 2,\n", 2, 1),
        ("a: true\nb: [1,,2]", 2, 7),
        ("a: 'unclosed", 1, 4),
        ("a: \"bad\\q\"", 1, 8),
    ])
    func diagnostics(_ input: (String, Int, Int)) throws {
        let error = try #require(throws: YAMLParseError.self) { try YAMLParser.parse(input.0) }
        #expect(error.line == input.1)
        #expect(error.column == input.2)
        #expect(!error.message.isEmpty)
    }

    @Test(arguments: [
        "[", "{", "]", "}", ",", "a: ,", "a: ]", "a: }", "a: [1,2", "a: nested: mapping", "a: !unsafe 'x'", "a: {x: 1} trailing",
        "a: 1\n  b: 2", "a: 1\n---\nb: 2", "a: [true, 1e999]", "a: [\"x\"#invalid\n]",
        "a: " + String(repeating: "[", count: 256) + String(repeating: "]", count: 256),
    ])
    func rejectMalformed(_ input: String) {
        #expect(throws: YAMLParseError.self) { try YAMLParser.parse(input) }
    }
}
