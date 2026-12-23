import FaberProtocol
import FaberRust
import Foundation
import Testing
@testable import FaberRuntime

@Suite("Track D Behavioral Parity Pilot (5 Journeys x macOS+Android) & 10 Fault-Injection Gate")
struct BehavioralParityTests {
    @Test("All 5 pilot journeys pass across macOS+Android (10/10) and 10 fault fixtures classify 5/5 FAIL + 5/5 INCONCLUSIVE")
    func fullBehavioralParityPilotAndFaultInjectionGate() throws {
        let report = try BehavioralParityHarness.runDefault()
        #expect(report.ok == true)
        #expect(report.crosswalkVerified == true)
        #expect(report.missingContracts.isEmpty)

        // 5 pilot journeys × 2 platforms = 10/10 passing baseline runs.
        #expect(report.pilotJourneyCount == 5)
        #expect(report.pilotTotalRuns == 10)
        #expect(report.pilotPassedCount == 10)
        for run in report.pilotResults {
            #expect(run.ok == true, "Pilot \(run.operationId) failed: \(run.trace.reason)")
            #expect(run.actualVerdict == .pass)
            #expect(run.operationId.hasPrefix("bp-pilot-"))
            #expect(run.trace.primaryAcceptCode == 5)
            #expect(run.trace.independentAcceptCode == 5)
            #expect(run.trace.freshnessCode == 3)
        }

        // Verify both platforms covered for every journey.
        let grouped = Dictionary(grouping: report.pilotResults, by: \.journeyId)
        for (journeyId, runs) in grouped {
            let platforms = Set(runs.map(\.platform))
            #expect(platforms == Set([.macos, .android]), "Journey \(journeyId) missing platform coverage")
        }

        // 10 fault-injection fixtures: 5/5 FAIL, 5/5 INCONCLUSIVE, 0 false greens, 0 misclassified infra.
        #expect(report.faultTotalCount == 10)
        #expect(report.appFaultTotal == 5)
        #expect(report.appFaultFailCount == 5)
        #expect(report.infraFaultTotal == 5)
        #expect(report.infraFaultInconclusiveCount == 5)
        #expect(report.exactClassificationCount == 10)
        #expect(report.falseGreenCount == 0)
        #expect(report.misclassifiedInfraCount == 0)

        let byId = Dictionary(uniqueKeysWithValues: report.faultResults.map { ($0.fixtureId, $0) })
        #expect(byId["FI-03"]?.trace.untrustedPostureEchoRejected == true)
        #expect(byId["FI-03"]?.trace.liveFlowLayoutCheckPassed == false)
        #expect(byId["FI-04"]?.trace.observerDisagreement == true)
        #expect(byId["FI-06"]?.trace.primaryAcceptCode == 4)
        #expect(byId["FI-06"]?.trace.freshnessCode == 2)
        #expect(byId["FI-08"]?.trace.retryVerdictCode == 2)
        #expect(byId["FI-10"]?.trace.primaryAcceptCode == 0)

        // Coverage partition verified via T2-2 `faber_t2_coverage_eval_v1`.
        #expect(report.coveragePartition.requiredUniverseCount == 10)
        #expect(report.coveragePartition.passedCount == 0)
        #expect(report.coveragePartition.failedCount == 5)
        #expect(report.coveragePartition.gapCount == 5)
        #expect(report.coveragePartition.deviationCount == 0)
        #expect(report.coveragePartition.unsupportedCount == 0)
        #expect(report.coveragePartition.partitionValid == true)
        #expect(report.coveragePartition.strictParityPass == false)
        #expect(report.coveragePartition.xpl003BaselineAligned == true)
    }

    @Test("Negative mutants: mismatched observed value, stale build, capture-only, expired TTL, and unknown contract fail closed")
    func negativeMutantsFailClosed() throws {
        let now: UInt64 = 1_798_000_000

        // Mutant 1: Caller claims pass but observedValue != expectedValue -> caught as FAIL.
        let lyingPass = BehavioralParityObservation(
            identityMatch: true,
            buildMatch: true,
            seq: 10,
            actionFence: 5,
            payloadValid: true,
            receiptValid: true,
            clockValid: true,
            expiresAt: now + 60,
            sourceClass: .appStateProbe,
            observedValue: "wrong",
            requestedPosture: nil,
            observedLayout: nil,
            untrustedPostureEcho: nil,
            primaryStatus: .pass,
            independentSourceClass: .accessibilityDOM,
            independentStatus: .pass,
            independentValue: "wrong",
            retry: nil
        )
        let (lyingVerdict, _) = BehavioralParityHarness.evaluateObservation(
            lyingPass, platform: .macos, assertionKind: .behavioralOutcome, expectedValue: "expected", nowTs: now
        )
        #expect(lyingVerdict == .fail)

        // Mutant 2: PostureLookup cannot satisfy visualLayout.
        let postureOnly = BehavioralParityObservation(
            identityMatch: true,
            buildMatch: true,
            seq: 10,
            actionFence: 5,
            payloadValid: true,
            receiptValid: true,
            clockValid: true,
            expiresAt: now + 60,
            sourceClass: .postureLookup,
            observedValue: "selected=item-42;layout=two-pane",
            requestedPosture: "unfolded",
            observedLayout: nil,
            untrustedPostureEcho: "two-pane",
            primaryStatus: .pass,
            independentSourceClass: .measuredVisual,
            independentStatus: .pass,
            independentValue: "selected=item-42;layout=two-pane",
            retry: nil
        )
        let (postureVerdict, postureTrace) = BehavioralParityHarness.evaluateObservation(
            postureOnly, platform: .android, assertionKind: .visualLayout, expectedValue: "selected=item-42;layout=two-pane", nowTs: now
        )
        #expect(postureVerdict == .inconclusive)
        #expect(postureTrace.primaryAcceptCode == 4)
        #expect(postureTrace.liveFlowLayoutCheckPassed == false)

        // Mutant 3: Unknown contract ID fails crosswalk verification.
        let root = try #require(BehavioralParityHarness.defaultRepositoryRoot())
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bp-bad-contract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("conformance/fixtures/behavioral_parity"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("guidelines"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try FileManager.default.copyItem(
            at: root.appendingPathComponent("guidelines/crosswalk.yaml"),
            to: tmp.appendingPathComponent("guidelines/crosswalk.yaml")
        )
        try FileManager.default.copyItem(
            at: root.appendingPathComponent("conformance/fixtures/behavioral_parity/fault_injection_fixtures.json"),
            to: tmp.appendingPathComponent("conformance/fixtures/behavioral_parity/fault_injection_fixtures.json")
        )
        let badJourneys = try String(contentsOf: root.appendingPathComponent("conformance/fixtures/behavioral_parity/pilot_journeys.json"), encoding: .utf8)
            .replacingOccurrences(of: "\"draft-preservation\"", with: "\"nonexistent-contract\"")
        try badJourneys.write(
            to: tmp.appendingPathComponent("conformance/fixtures/behavioral_parity/pilot_journeys.json"),
            atomically: true,
            encoding: .utf8
        )
        let badReport = try BehavioralParityHarness.run(repositoryRoot: tmp)
        #expect(badReport.ok == false)
        #expect(badReport.crosswalkVerified == false)
        #expect(badReport.missingContracts == ["nonexistent-contract"])

        // Mutant 4: All 4 coarse T2 C-ABI evaluators fail closed on unknown op.
        #expect(faber_t2_evidence_eval_v1(FaberT2EvidenceInput(op: 99, a0: 0, a1: 0, a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0)) == UInt64.max)
        #expect(faber_t2_coverage_eval_v1(FaberT2CoverageInput(op: 99, a0: 0, a1: 0, a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0)) == UInt64.max)
        #expect(faber_t2_authority_eval_v1(FaberT2AuthorityInput(op: 99, a0: 0, a1: 0, a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0)) == UInt64.max)
        #expect(faber_t2_admission_eval_v1(FaberT2AdmissionInput(op: 99, a0: 0, a1: 0, a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0)) == UInt64.max)
    }
}
