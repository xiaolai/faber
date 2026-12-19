import FaberProtocol
import Testing
@testable import FaberCLI

@Test("Cached capabilities require a dated, verified and unquarantined record for every target")
func cachedCapabilityEvidence() {
    let checked = "2026-12-18T22:10:00Z"
    let ready = DaemonRuntimeCapability(status: "VERIFIED", checkedAt: checked)
    let missing = DaemonRuntimeCapability(status: "UNKNOWN")
    let unknownTime = DaemonRuntimeCapability(status: "VERIFIED")
    let invalid = DaemonRuntimeCapability(status: "FAILED", checkedAt: checked)
    let quarantined = DaemonRuntimeCapability(status: "VERIFIED", quarantined: ["boot"], checkedAt: checked)
    #expect(OrthogonalCommands.cachedCapabilityExit([]) == 3)
    #expect(OrthogonalCommands.cachedCapabilityExit([ready, missing]) == 3)
    #expect(OrthogonalCommands.cachedCapabilityExit([unknownTime]) == 3)
    #expect(OrthogonalCommands.cachedCapabilityExit([ready, invalid]) == 1)
    #expect(OrthogonalCommands.cachedCapabilityExit([quarantined]) == 1)
    #expect(OrthogonalCommands.cachedCapabilityExit([ready]) == 0)
}
