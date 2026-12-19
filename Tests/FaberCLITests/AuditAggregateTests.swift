import FaberConformance
import Testing
@testable import FaberCLI

@Test("Missing or unreviewed evidence never produces a verified aggregate")
func auditAggregateEvidence() {
    let examples: [([AuditVerdict], AuditVerdict, Int32)] = [
        ([], .skipped, 3), ([.skipped], .skipped, 0),
        ([.pass, .skipped], .skipped, 3), ([.skipped, .pass], .skipped, 3),
        ([.pass, .pass], .pass, 0), ([.reviewRequired], .reviewRequired, 1),
        ([.infraError, .skipped], .infraError, 1), ([.infraError, .fail], .fail, 1),
    ]
    for (input, expected, exit) in examples {
        let (verdict, code) = GateAuditCommands.aggregateAuditVerdict(input)
        #expect(verdict == expected)
        #expect(code == exit)
    }
}
