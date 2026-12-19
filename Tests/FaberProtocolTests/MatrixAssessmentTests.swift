import FaberProtocol
import Testing

struct MatrixAssessmentTests {
    @Test func contradictoryOrIncompleteReceiptsCannotPass() {
        func verdict(_ raw: String?, legacy: Bool? = true, status: String? = nil,
                     after: Bool = true, capture: Bool = false, gap: String? = nil) -> String {
            ReviewEvidenceAvailability.assess(
                captureOnly: capture, captureStatus: status, verdict: raw, legacy: legacy,
                before: true, after: after, missing: nil, reason: gap
            ).status
        }
        #expect(verdict("PASS") == "pass")
        #expect(verdict(nil) == "pass")
        #expect(verdict("PASS", legacy: false) == "fail")
        #expect(verdict("FAIL") == "fail")
        #expect(verdict("PASS", status: "SKIPPED") == "skipped")
        #expect(verdict("PASS", capture: true) == "observed")
        #expect(verdict("PASS", after: false) == "incomparable")
        #expect(verdict("PASS", gap: "Not verified") == "incomparable")
        #expect(verdict("UNKNOWN") == "incomparable")
        #expect(verdict(nil, legacy: nil) == "incomparable")
    }
}
