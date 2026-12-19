import FaberProtocol
import Foundation
import Testing

@Suite("Web Parity v1 wire contract")
struct ParityContractTests {
    @Test func discoveryAndEachOperationRoundTrip() throws {
        let requests: [ParityRequest] = [
            .init(op: .describe), .init(op: .list),
            .init(op: .open, mode: .verify, url: "http://localhost:8080/", width: 320, height: 240,
                  theme: "system", locale: "zh-Hant-TW", operationId: "open-1"),
            .init(op: .status, id: "b"),
            .init(op: .navigate, id: "b", width: 2560, height: 2160, theme: "dark", locale: "en-US"),
            .init(op: .reload, id: "b", browser: .chromium),
            .init(op: .scroll, id: "b", browser: .webkit, scroll: 1),
            .init(op: .capture, id: "b"),
            .init(op: .frame, id: "b", browser: .webkit, revision: "r"),
            .init(op: .mark, id: "b", browser: .firefox, revision: "r", x: 0, y: 1,
                  note: "调整按钮边距。\nKeep the label.", operationId: "note-1"),
            .init(op: .notes, id: "b"), .init(op: .close, id: "b"),
        ]
        #expect(requests.map(\.op) == ParityOp.allCases)
        for request in requests {
            try request.validate()
            let bytes = try JSONEncoder().encode(request)
            #expect(try JSONDecoder().decode(ParityRequest.self, from: bytes) == request)
            var fields = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            for required in request.op.shape.required {
                var missing = fields
                missing[required] = nil
                let invalid = try JSONSerialization.data(withJSONObject: missing)
                #expect(throws: (any Error).self) { try JSONDecoder().decode(ParityRequest.self, from: invalid) }
                missing[required] = NSNull()
                let explicitNull = try JSONSerialization.data(withJSONObject: missing)
                #expect(throws: (any Error).self) { try JSONDecoder().decode(ParityRequest.self, from: explicitNull) }
            }
            fields["unknownField"] = true
            let extra = try JSONSerialization.data(withJSONObject: fields)
            #expect(throws: (any Error).self) { try JSONDecoder().decode(ParityRequest.self, from: extra) }
        }
        let discovery = ParityReceipt.discovery
        #expect(discovery.schema == "parity.v1")
        #expect(discovery.operations == ParityOp.allCases.map(\.shape))
        #expect(try JSONDecoder().decode(ParityReceipt.self, from: JSONEncoder().encode(discovery)) == discovery)
    }

    @Test func modeLabelsDistinguishPreviewFromVerification() {
        #expect(ParityBrowser.allCases.map { $0.title(in: .preview) } == ["WebKit", "Chromium", "Firefox Preview"])
        #expect(ParityBrowser.allCases.map { $0.title(in: .verify) } == ["Safari", "Chrome", "Firefox"])
    }

    @Test func rejectsInvalidTargetsAndSettings() throws {
        let badURLs = ["file:///tmp/index.html", "javascript:void(0)", "data:text/html,hello", "//example.test",
                       "http:///page", "https://user@example.test/", "https://example.test/with space",
                       "https://example.test/" + String(repeating: "x", count: 4096)]
        for url in badURLs {
            #expect(!ParityRequest.validURL(url))
        }
        #expect(ParityRequest.validURL("https://example.test/page?lang=en#preview"))
        let invalid: [ParityRequest] = [
            .init(op: .open, url: "https://example.test/"),
            .init(op: .describe, url: "https://example.test/"),
            .init(op: .open, url: "https://example.test/", width: 400, operationId: "op"),
            .init(op: .navigate, id: "b"),
            .init(op: .navigate, id: "b", width: 319, height: 320),
            .init(op: .navigate, id: "b", width: 320, height: 2161),
            .init(op: .navigate, id: "b", theme: "dark", browser: .webkit),
            .init(op: .navigate, id: "b", theme: "inverted"),
            .init(op: .navigate, id: "b", locale: "en_US"),
            .init(op: .status, id: "b", mode: .verify),
            .init(op: .close, id: "line\nbreak"),
            .init(op: .scroll, id: "b", scroll: -0.01),
            .init(op: .scroll, id: "b", scroll: 1.01),
            .init(op: .mark, id: "b", browser: .firefox, revision: "r", x: 0.5, y: 2, note: "N", operationId: "o"),
            .init(op: .mark, id: "b", browser: .webkit, revision: "r", x: 0, y: 0, note: "  ", operationId: "o"),
            .init(op: .mark, id: "b", browser: .webkit, revision: "r", x: 0, y: 0,
                  note: String(repeating: "界", count: 1366), operationId: "o"),
        ]
        for request in invalid {
            #expect(throws: (any Error).self) { try request.validate() }
            let bytes = try JSONEncoder().encode(request)
            #expect(throws: (any Error).self) { try JSONDecoder().decode(ParityRequest.self, from: bytes) }
        }
    }
}
