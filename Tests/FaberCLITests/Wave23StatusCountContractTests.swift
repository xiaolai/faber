@testable import FaberCLI
import Testing

@Suite("Wave 3 Status Error Count Contract Tests")
struct Wave23StatusCountContractTests {
    @Test("computeStatusActiveErrorCount never double-counts GUI errors included in daemon.health")
    func noDoubleCounting() {
        // Case 1: 2 GUI errors (already inside daemon.health.activeErrorCount) + 0 daemon-only errors => 2 (NOT 4!)
        let guiOnly = OrthogonalCommands.computeStatusActiveErrorCount(
            daemonHealth: ["activeErrorCount": 2, "guiActiveErrorCount": 2],
            wallActiveErrorCount: 2,
            runtimeErrorCount: 2
        )
        #expect(guiOnly == 2)

        // Case 2: 1 GUI error + 2 daemon-only runtime errors => 3 (NOT 4!)
        let mixed = OrthogonalCommands.computeStatusActiveErrorCount(
            daemonHealth: ["activeErrorCount": 3, "guiActiveErrorCount": 1],
            wallActiveErrorCount: 1,
            runtimeErrorCount: 3
        )
        #expect(mixed == 3)

        // Case 3: 0 active errors even when 1h recent logs have errors => 0
        let clean = OrthogonalCommands.computeStatusActiveErrorCount(
            daemonHealth: ["activeErrorCount": 0, "guiActiveErrorCount": 0, "recentErrorCount1h": 42],
            wallActiveErrorCount: 0,
            runtimeErrorCount: 0
        )
        #expect(clean == 0)
    }
}
