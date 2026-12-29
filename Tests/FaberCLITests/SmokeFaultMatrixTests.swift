import FaberCore
@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberCLI

@Suite("Wave 4A Unified Parity Smoke & 18-Path Fault-Injection Suite")
struct SmokeFaultMatrixTests {
    @Test("CLI and MCP parse faber smoke --parity --fault-matrix --json identically")
    func cliAndMCPParityForSmokeMatrix() throws {
        let topLevel = try CLIParser.parse(["smoke", "--parity", "--fault-matrix", "--json"])
        let viaTarget = try CLIParser.parseTarget(["smoke", "--parity", "--fault-matrix", "--json"])
        let viaMCP = try MCPServer.buildTargetCommand(["op": "smoke", "parity": true, "faultMatrix": true])

        #expect(topLevel == .target(.smokeMatrix(parity: true, faultMatrix: true)))
        #expect(viaTarget == topLevel)
        #expect(viaMCP == topLevel)

        let bpTop = try CLIParser.parse(["smoke", "--behavioral-parity", "--json"])
        let bpTarget = try CLIParser.parseTarget(["smoke", "--behavioral-parity", "--json"])
        let bpMCP = try MCPServer.buildTargetCommand(["op": "smoke", "behavioralParity": true])
        #expect(bpTop == .target(.smokeMatrix(parity: false, faultMatrix: false, behavioralParity: true)))
        #expect(bpTarget == bpTop)
        #expect(bpMCP == bpTop)
        #expect(MCPServer.toolDefinitions().count == 20)
    }

    @Test("faber smoke --behavioral-parity --json labels synthetic fixtures SYNTHETIC_ONLY (non-certifying)")
    func behavioralParityCLIGate() throws {
        let output = CLIRunner.run(arguments: ["smoke", "--behavioral-parity", "--json"])
        #expect(output.exitCode == 3, "Expected non-certifying exit 3, got \(output.exitCode): \(output.stdout)\n\(output.stderr)")

        let report = try JSONDecoder().decode(SmokeFaultMatrix.Report.self, from: Data(output.stdout.utf8))
        #expect(report.ok == false)
        #expect(report.verdict == .inconclusive)
        #expect(report.behavioralParityRequested == true)
        #expect(report.behavioralParityStatus == "SYNTHETIC_ONLY")
        let bp = try #require(report.behavioralParity)
        #expect(bp.mode == "SYNTHETIC_FIXTURE_ONLY")
        #expect(bp.verifiedForProduction == false)
        #expect(bp.ok == true)
        #expect(bp.pilotPassedCount == 10)
        #expect(bp.pilotTotalRuns == 10)
        #expect(bp.appFaultFailCount == 5)
        #expect(bp.appFaultTotal == 5)
        #expect(bp.infraFaultInconclusiveCount == 5)
        #expect(bp.infraFaultTotal == 5)
        #expect(bp.exactClassificationCount == 10)
        #expect(bp.falseGreenCount == 0)
        #expect(bp.misclassifiedInfraCount == 0)
        #expect(MCPTransport.toolResult(output)["isError"] as? Bool == true)
    }

    @Test("faber smoke --parity --fault-matrix --json executes full parity chain, 6 taxonomy gates, 18 fault paths, and 14 runtime faults")
    func fullParityAnd18PathFaultMatrix() throws {
        let output = CLIRunner.run(arguments: ["smoke", "--parity", "--fault-matrix", "--json"])
        #expect(output.exitCode == 0, "Expected exit 0, got \(output.exitCode): \(output.stdout)\n\(output.stderr)")

        let report = try JSONDecoder().decode(SmokeFaultMatrix.Report.self, from: Data(output.stdout.utf8))
        #expect(report.ok == true)
        #expect(report.verdict == .pass)
        #expect(report.failedCount == 0, "Failed cases: \(report.errorCodes)")

        // Full 16-stage parity happy path (isolated real faberd Unix sockets + in-memory web driver)
        #expect(report.parityTransport == "daemon-unix-socket-in-memory-web")
        let parity = try #require(report.parityHappyPath)
        #expect(parity.ok == true)
        #expect(parity.verdict == .pass)
        #expect(parity.leakedResources.isEmpty)
        let parityMethods = Set(parity.steps.filter(\.ok).map(\.method))
        for required in [
            "session.start", "media.subscribe", "media.preview",
            "preview.input.mouse", "preview.input.keyboard",
            "target.set", "inspect", "audit.run",
            "overlay.activate", "annotation.create", "overlay.dismiss",
            "target.mutate", "re-inspect", "disconnect", "reconnect",
            "session.stop", "resource.verify",
        ] {
            #expect(parityMethods.contains(required), "Missing required parity stage: \(required)")
        }

        // Honest status taxonomy (anti-fake-green)
        #expect(report.statusTaxonomyChecks.count == 6)
        for check in report.statusTaxonomyChecks {
            #expect(check.ok, "Taxonomy check failed: \(check.id) — \(check.detail)")
        }

        // All 18 fault-injection scenarios
        #expect(report.faultScenarios.count == 18)
        for scenario in report.faultScenarios {
            #expect(scenario.ok, "Fault scenario #\(scenario.index) (\(scenario.id)) failed: \(scenario.detail)")
            #expect(scenario.verdict == .pass)
        }

        // All 14 extended runtime fault checks
        #expect(report.runtimeFaultChecks.count == 14)
        for check in report.runtimeFaultChecks {
            #expect(check.ok, "Runtime fault check \(check.id) failed: \(check.detail)")
        }

        // MCP transport reflects pass cleanly
        #expect(MCPTransport.toolResult(output)["isError"] as? Bool == false)
    }

    @Test("faber smoke --fault-matrix --behavioral-parity --json enforces real 10-fault empirical gate and marks synthetic parity SYNTHETIC_ONLY")
    func empirical10FaultInjectionGate() throws {
        let output = CLIRunner.run(arguments: ["smoke", "--fault-matrix", "--behavioral-parity", "--json"])
        #expect(output.exitCode == 3, "Expected non-certifying exit 3, got \(output.exitCode): \(output.stdout)\n\(output.stderr)")

        let report = try JSONDecoder().decode(SmokeFaultMatrix.Report.self, from: Data(output.stdout.utf8))
        #expect(report.ok == false)
        #expect(report.verdict == .inconclusive)
        #expect(report.behavioralParityStatus == "SYNTHETIC_ONLY")
        #expect(report.statusTaxonomyChecks.count == 6)
        #expect(report.faultScenarios.count == 18)
        #expect(report.runtimeFaultChecks.count == 14)

        let gate = try #require(report.empiricalFaultGate)
        #expect(gate.failExpected == 5)
        #expect(gate.failObserved == 5)
        #expect(gate.inconclusiveExpected == 5)
        #expect(gate.inconclusiveObserved == 5)
        #expect(gate.precisionRecallPass == true)
        #expect(gate.cases.count == 10)

        let failCases = gate.cases.filter { $0.expectedVerdict == .fail }
        let incCases = gate.cases.filter { $0.expectedVerdict == .inconclusive }
        #expect(failCases.count == 5)
        #expect(incCases.count == 5)
        for c in failCases {
            #expect(c.verdict == .fail, "Expected FAIL for \(c.id), got \(c.verdict.rawValue): \(c.detail)")
            #expect(c.errorCode == SmokeFaultMatrix.EmpiricalFaultGate.requiredErrorCodes[c.id], "Unexpected errorCode for \(c.id): \(c.errorCode ?? "nil")")
            #expect(c.ok == true)
        }
        for c in incCases {
            #expect(c.verdict == .inconclusive, "Expected INCONCLUSIVE for \(c.id), got \(c.verdict.rawValue): \(c.detail)")
            #expect(c.errorCode == SmokeFaultMatrix.EmpiricalFaultGate.requiredErrorCodes[c.id], "Unexpected errorCode for \(c.id): \(c.errorCode ?? "nil")")
            #expect(c.ok == true)
        }

        // Verify behavioralParity remains intact alongside empiricalFaultGate (explicitly non-certifying)
        let bp = try #require(report.behavioralParity)
        #expect(bp.mode == "SYNTHETIC_FIXTURE_ONLY")
        #expect(bp.verifiedForProduction == false)
        #expect(bp.ok == true)
        #expect(bp.pilotPassedCount == 10)
        #expect(bp.appFaultFailCount == 5)
        #expect(bp.infraFaultInconclusiveCount == 5)
        #expect(MCPTransport.toolResult(output)["isError"] as? Bool == true)
    }

    @Test("Partial realContractEvaluation never masks a .fail verdict from another case")
    func partialObservationsDoNotMaskFailVerdict() throws {
        let partialJSON = """
        {
          "schemaVersion": 1,
          "mode": "REAL_OBSERVATION",
          "coverageStatus": "PARTIAL",
          "verifiedForProduction": false,
          "requiredContractCount": 10,
          "coveredContractCount": 1,
          "evaluatedCount": 1,
          "passedCount": 1,
          "failedCount": 0,
          "inconclusiveCount": 0,
          "platformsCovered": ["web"],
          "missingRequirements": ["PARTIAL_CONTRACT_COVERAGE"],
          "unknownContractIds": [],
          "entries": []
        }
        """
        let partialEval = try JSONDecoder().decode(RealContractEvaluationReport.self, from: Data(partialJSON.utf8))
        let failingCase = SmokeFaultMatrix.CaseResult(
            index: 1,
            id: "failing_scenario",
            name: "Simulated failure",
            verdict: .fail,
            ok: false,
            expectedFailureObserved: false,
            errorCode: "SIMULATED_FAIL",
            detail: "boom"
        )
        let report = SmokeFaultMatrix.assembleReport(
            parity: true,
            faultMatrix: true,
            behavioralParity: true,
            parityReport: nil,
            behavioralReport: nil,
            realContractEvaluation: partialEval,
            empiricalGate: nil,
            taxonomyChecks: [failingCase],
            scenarios: [],
            runtimeFaults: []
        )
        #expect(report.verdict == .fail)
        #expect(report.ok == false)
    }

    @Test("Mutating or inverting any single empirical fault verdict flips precisionRecallPass and Report.ok to false")
    func mutatedEmpiricalVerdictFailsReport() throws {
        let baseGate = SmokeFaultMatrix.runEmpiricalFaultGate()
        #expect(baseGate.precisionRecallPass == true)
        #expect(baseGate.cases.count == 10)

        // Isolate empiricalFaultGate against an unmodified passing baseline report.
        let baselineReport = SmokeFaultMatrix.assembleReport(
            parity: false,
            faultMatrix: true,
            behavioralParity: false,
            parityReport: nil,
            behavioralReport: nil,
            empiricalGate: baseGate,
            taxonomyChecks: [],
            scenarios: [],
            runtimeFaults: []
        )
        #expect(baselineReport.ok == true)
        #expect(baselineReport.verdict == .pass)
        #expect(baselineReport.errorCodes.isEmpty)

        // Invert every case in turn: FAIL->PASS, FAIL->INCONCLUSIVE, INCONCLUSIVE->FAIL, INCONCLUSIVE->PASS
        for idx in baseGate.cases.indices {
            let original = baseGate.cases[idx]
            let mutatedVerdicts: [SmokeVerdict] = original.expectedVerdict == .fail
                ? [.pass, .inconclusive]
                : [.fail, .pass]
            for wrong in mutatedVerdicts {
                var cases = baseGate.cases
                cases[idx] = SmokeFaultMatrix.EmpiricalCaseResult(
                    index: original.index,
                    id: original.id,
                    name: original.name,
                    category: original.category,
                    expectedVerdict: original.expectedVerdict,
                    verdict: wrong,
                    ok: wrong == original.expectedVerdict,
                    expectedFailureObserved: wrong == original.expectedVerdict,
                    evaluator: original.evaluator,
                    errorCode: original.errorCode,
                    detail: "mutated from \(original.verdict.rawValue) to \(wrong.rawValue)"
                )
                let mutatedGate = SmokeFaultMatrix.EmpiricalFaultGate.evaluate(cases: cases)
                #expect(mutatedGate.precisionRecallPass == false, "Expected false for \(original.id) mutated to \(wrong.rawValue)")

                let report = SmokeFaultMatrix.assembleReport(
                    parity: false,
                    faultMatrix: true,
                    behavioralParity: false,
                    parityReport: nil,
                    behavioralReport: nil,
                    empiricalGate: mutatedGate,
                    taxonomyChecks: [],
                    scenarios: [],
                    runtimeFaults: []
                )
                #expect(report.ok == false)
                #expect(report.verdict == .fail)
                #expect(report.errorCodes.contains("EMPIRICAL_FAULT_GATE_FAILED"))
            }
        }

        // Masking STALE_REF with RPC_TIMEOUT (same INCONCLUSIVE verdict, wrong fault evidence) must fail the gate.
        if let staleIdx = baseGate.cases.firstIndex(where: { $0.id == "emp_inc_04_stale_ref_epoch_mismatch" }) {
            let original = baseGate.cases[staleIdx]
            var maskedCases = baseGate.cases
            maskedCases[staleIdx] = SmokeFaultMatrix.EmpiricalCaseResult(
                index: original.index,
                id: original.id,
                name: original.name,
                category: original.category,
                expectedVerdict: .inconclusive,
                verdict: .inconclusive,
                ok: true,
                expectedFailureObserved: true,
                evaluator: original.evaluator,
                errorCode: "RPC_TIMEOUT",
                detail: "wrong infra fault masquerading as stale ref"
            )
            let maskedGate = SmokeFaultMatrix.EmpiricalFaultGate.evaluate(cases: maskedCases)
            #expect(maskedGate.precisionRecallPass == false)
            #expect(maskedGate.inconclusiveObserved == 4)
            let maskedReport = SmokeFaultMatrix.assembleReport(
                parity: false,
                faultMatrix: true,
                behavioralParity: false,
                parityReport: nil,
                behavioralReport: nil,
                empiricalGate: maskedGate,
                taxonomyChecks: [],
                scenarios: [],
                runtimeFaults: []
            )
            #expect(maskedReport.ok == false)
            #expect(maskedReport.errorCodes.contains("EMPIRICAL_FAULT_GATE_FAILED"))
        }
    }

    @Test("GUI runtime errors in LiveWallStateStore propagate to daemon.health and fail smoke verdict (zero fake-green)")
    func guiErrorsPropagateToDaemonHealthAndSmoke() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-gui-error-parity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = DaemonPaths(rootURL: dir)
        let wall = LiveWallStateStore(fileURL: dir.appendingPathComponent("live-wall-state.json"))
        _ = try wall.update { state in
            state.lastErrorMessage = "GUI preview stream disconnected"
        }

        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let health = try router.handle("daemon.health", nil)
        guard case .object(let fields) = health else {
            Issue.record("Expected object from daemon.health")
            return
        }
        #expect(fields["healthStatus"] == JSONValue.string("FAIL"))
        #expect(fields["verified"] == JSONValue.bool(false))
        #expect(fields["guiActiveErrorCount"] == JSONValue.integer(1))
        if case .array(let runtimeErrors) = fields["runtimeErrors"] {
            #expect(runtimeErrors.contains {
                if case .string(let s) = $0 { return s.contains("GUI preview stream disconnected") }
                return false
            })
        } else {
            Issue.record("Expected runtimeErrors array in daemon.health")
        }

        // Smoke verdict MUST fail when GUI runtime error is present, even if trace steps all passed
        let verdict = WorkbenchSmoke.classifyVerdict(
            traceOK: true,
            scope: .targetSmoke,
            steps: [WorkbenchSmoke.Step(method: "session.start", routeId: nil, ok: true, detail: "ok", nextAction: nil)],
            guiErrorCount: 1,
            runtimeErrors: ["gui.banner: GUI preview stream disconnected"]
        )
        #expect(verdict == .fail)
    }
}
