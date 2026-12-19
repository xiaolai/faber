import FaberProtocol
import Testing

@Suite("Inspect observation eligibility")
struct ObservationGradabilityTests {
    @Test(arguments: [ActReceipt.Settle.stable, .timeout],
          [InspectObservation.Consistency.instrumented, .bracketed, .unstable])
    func gradabilityMatrix(settle: ActReceipt.Settle, consistency: InspectObservation.Consistency) throws {
        let value = try InspectObservation(
            session: "session", epoch: 1, snapshot: "shot", revision: 7, platform: .web,
            frame: InspectFrame(
                clean: InspectImage(image: "frame.clean.png", px: [780, 1688]),
                som: InspectImage(image: "frame.som.png", px: [780, 1688]),
                unit: .csspx, toPx: [2, 0, 0, 2, 0, 0], captureKind: .settledStill
            ),
            nodes: [], consistency: consistency, settle: settle,
            skewBoundMs: consistency == .bracketed ? 6 : nil
        )
        switch (settle, consistency) {
        case (.stable, .instrumented), (.stable, .bracketed):
            #expect(value.isGradable)
        case (.stable, .unstable), (.timeout, _):
            #expect(!value.isGradable)
        }
    }
}
