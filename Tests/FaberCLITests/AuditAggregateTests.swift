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

@Test("Apple findings share one matching occurrence without delimiter collisions")
func appleAuditOccurrences() throws {
    let mac = [["ruleId": "macos.icon|尺寸", "snippet": " x "]]
    let ios = ["ios.icon", "ios.icon|尺寸", "ios.icon|尺寸"]
        .map { ["ruleId": $0, "snippet": "x"] }
    let flags = try OrthogonalCommands.appleDuplicates(
        mac: mac, macPaths: ["App"], ios: ios, iosPaths: ["尺寸|App", "App", "App"]
    )
    #expect(flags == [0, 1, 0])
    #expect(throws: CLIError.self) {
        try OrthogonalCommands.appleDuplicates(mac: mac, macPaths: [], ios: [], iosPaths: [])
    }
}
