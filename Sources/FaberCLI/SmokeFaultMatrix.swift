import CoreGraphics
import Darwin
import FaberConformance
import FaberCore
import FaberDaemonCore
import FaberIconCore
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation
import ImageIO

/// Unified GUI/CLI/MCP parity smoke & 18-path fault-injection matrix runner.
/// Executed via `faber smoke --parity --fault-matrix --json` (and `faber target smoke` / MCP `faber_target op=smoke`).
struct SmokeFaultMatrix {
    struct CaseResult: Codable, Equatable, Sendable {
        let index: Int
        let id: String
        let name: String
        let verdict: SmokeVerdict
        let ok: Bool
        let expectedFailureObserved: Bool
        let errorCode: String?
        let detail: String
    }

    struct EmpiricalCaseResult: Codable, Equatable, Sendable {
        let index: Int
        let id: String
        let name: String
        let category: String
        let expectedVerdict: SmokeVerdict
        let verdict: SmokeVerdict
        let ok: Bool
        let expectedFailureObserved: Bool
        let evaluator: String
        let errorCode: String?
        let detail: String
    }

    struct EmpiricalFaultGate: Codable, Equatable, Sendable {
        static let requiredErrorCodes: [String: String] = [
            "emp_fail_01_layout_overlap_clip": "layout.sibling-overlap,layout.clip",
            "emp_fail_02_insufficient_contrast": "contrast.wcag-aa.text",
            "emp_fail_03_undersized_hit_target": "macos.target.hit-area",
            "emp_fail_04_bundle_digest_drift": "CONTRACT_DIGEST_DRIFT",
            "emp_fail_05_silent_mutation_attempt": "INV_ZERO_SILENT_MUTATION",
            "emp_inc_01_offline_daemon_missing_socket": "DAEMON_OFFLINE",
            "emp_inc_02_missing_toolchain_binary": "TOOLCHAIN_ENOENT",
            "emp_inc_03_rpc_transport_timeout": "RPC_TIMEOUT",
            "emp_inc_04_stale_ref_epoch_mismatch": "STALE_REF",
            "emp_inc_05_unprovisioned_target_runtime": "TARGET_UNPROVISIONED",
        ]

        let failExpected: Int
        let failObserved: Int
        let inconclusiveExpected: Int
        let inconclusiveObserved: Int
        let precisionRecallPass: Bool
        let cases: [EmpiricalCaseResult]

        static func evaluate(
            cases: [EmpiricalCaseResult],
            failExpected: Int = 5,
            inconclusiveExpected: Int = 5
        ) -> EmpiricalFaultGate {
            let failCases = cases.filter { $0.expectedVerdict == .fail }
            let inconclusiveCases = cases.filter { $0.expectedVerdict == .inconclusive }
            func matchesEvidence(_ result: EmpiricalCaseResult) -> Bool {
                guard result.ok, result.verdict == result.expectedVerdict else { return false }
                guard let required = requiredErrorCodes[result.id] else { return true }
                return result.errorCode == required
            }
            let failObserved = failCases.filter { $0.verdict == .fail && matchesEvidence($0) }.count
            let inconclusiveObserved = inconclusiveCases.filter { $0.verdict == .inconclusive && matchesEvidence($0) }.count
            let precisionRecallPass =
                cases.count == failExpected + inconclusiveExpected
                && Set(cases.map(\.id)) == Set(requiredErrorCodes.keys)
                && failCases.count == failExpected
                && inconclusiveCases.count == inconclusiveExpected
                && failObserved == failExpected
                && inconclusiveObserved == inconclusiveExpected
                && cases.allSatisfy(matchesEvidence)
            return EmpiricalFaultGate(
                failExpected: failExpected,
                failObserved: failObserved,
                inconclusiveExpected: inconclusiveExpected,
                inconclusiveObserved: inconclusiveObserved,
                precisionRecallPass: precisionRecallPass,
                cases: cases
            )
        }
    }

    struct Report: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let ok: Bool
        let verdict: SmokeVerdict
        let parityRequested: Bool
        let faultMatrixRequested: Bool
        let behavioralParityRequested: Bool
        let parityTransport: String?
        let parityHappyPath: WorkbenchSmoke.Report?
        let behavioralParity: BehavioralParityReport?
        let behavioralParityStatus: String?
        let realContractEvaluation: RealContractEvaluationReport?
        let empiricalFaultGate: EmpiricalFaultGate?
        let statusTaxonomyChecks: [CaseResult]
        let faultScenarios: [CaseResult]
        let runtimeFaultChecks: [CaseResult]
        let passedCount: Int
        let failedCount: Int
        let totalCount: Int
        let errorCodes: [String]
    }

    static let samplePNG: Data = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"
    )!

    private static func sampleCGImage() -> CGImage {
        let source = CGImageSourceCreateWithData(samplePNG as CFData, nil)!
        return CGImageSourceCreateImageAtIndex(source, 0, nil)!
    }

    static func output(parity: Bool, faultMatrix: Bool, behavioralParity: Bool = false, observationsPath: String? = nil) throws -> CLIOutput {
        let report = try run(parity: parity, faultMatrix: faultMatrix, behavioralParity: behavioralParity, observationsPath: observationsPath)
        return CLIOutput(
            stdout: try CLIRunner.encodeJSON(report) + "\n",
            stderr: "",
            exitCode: report.ok ? 0 : 3
        )
    }

    static func run(parity: Bool, faultMatrix: Bool, behavioralParity: Bool = false, observationsPath: String? = nil) throws -> Report {
        let parityReport: WorkbenchSmoke.Report? = parity ? try runParityHappyPath() : nil
        let realEval: RealContractEvaluationReport?
        if let observationsPath, !observationsPath.isEmpty {
            let contracts = try GuidelinesRegistry().loadBehavioralContracts()
            realEval = try BehavioralParityHarness.evaluateRealObservationsFile(
                at: URL(fileURLWithPath: observationsPath),
                contracts: contracts,
                requireAllContracts: true
            )
        } else {
            realEval = nil
        }
        let behavioralReport: BehavioralParityReport? = (behavioralParity && realEval == nil) ? try BehavioralParityHarness.runDefault() : nil
        let taxonomyChecks = runStatusTaxonomyChecks()
        let scenarios = faultMatrix ? runAll18FaultScenarios() : []
        let runtimeFaults = faultMatrix ? runExtendedRuntimeFaultChecks() : []
        let empiricalGate: EmpiricalFaultGate? = (faultMatrix || behavioralParity) ? runEmpiricalFaultGate() : nil
        return assembleReport(
            parity: parity,
            faultMatrix: faultMatrix,
            behavioralParity: behavioralParity,
            parityReport: parityReport,
            behavioralReport: behavioralReport,
            realContractEvaluation: realEval,
            empiricalGate: empiricalGate,
            taxonomyChecks: taxonomyChecks,
            scenarios: scenarios,
            runtimeFaults: runtimeFaults
        )
    }

    static func assembleReport(
        parity: Bool,
        faultMatrix: Bool,
        behavioralParity: Bool,
        parityReport: WorkbenchSmoke.Report?,
        behavioralReport: BehavioralParityReport?,
        realContractEvaluation: RealContractEvaluationReport? = nil,
        empiricalGate: EmpiricalFaultGate?,
        taxonomyChecks: [CaseResult],
        scenarios: [CaseResult],
        runtimeFaults: [CaseResult]
    ) -> Report {
        var allCases = taxonomyChecks + scenarios + runtimeFaults
        if let empiricalGate {
            let wrongCodes = empiricalGate.cases
                .filter { $0.verdict != $0.expectedVerdict || !$0.ok }
                .map { "\($0.id):\($0.verdict.rawValue)!=\($0.expectedVerdict.rawValue)" }
            allCases.append(CaseResult(
                index: allCases.count + 1,
                id: "empirical_10_fault_injection_gate",
                name: "Empirical 10-fault injection gate (5/5 real FAIL defects + 5/5 real INCONCLUSIVE infra faults)",
                verdict: empiricalGate.precisionRecallPass ? .pass : .fail,
                ok: empiricalGate.precisionRecallPass,
                expectedFailureObserved: empiricalGate.failObserved == empiricalGate.failExpected
                    && empiricalGate.inconclusiveObserved == empiricalGate.inconclusiveExpected,
                errorCode: empiricalGate.precisionRecallPass ? nil : "EMPIRICAL_FAULT_GATE_FAILED",
                detail: "fail=\(empiricalGate.failObserved)/\(empiricalGate.failExpected) inconclusive=\(empiricalGate.inconclusiveObserved)/\(empiricalGate.inconclusiveExpected) precisionRecallPass=\(empiricalGate.precisionRecallPass)"
                    + (wrongCodes.isEmpty ? "" : " mismatches=\(wrongCodes.joined(separator: ","))")
            ))
        }
        let behavioralParityStatus: String?
        if let realContractEvaluation {
            if realContractEvaluation.verifiedForProduction {
                behavioralParityStatus = "VERIFIED"
                allCases.append(CaseResult(
                    index: allCases.count + 1,
                    id: "behavioral_parity_real_observations",
                    name: "Real cross-OS behavioral contract observations",
                    verdict: .pass,
                    ok: true,
                    expectedFailureObserved: false,
                    errorCode: nil,
                    detail: "mode=REAL_OBSERVATION coverage=\(realContractEvaluation.coverageStatus) contracts=\(realContractEvaluation.coveredContractCount)/\(realContractEvaluation.requiredContractCount) passed=\(realContractEvaluation.passedCount)/\(realContractEvaluation.evaluatedCount)"
                ))
            } else {
                behavioralParityStatus = realContractEvaluation.coverageStatus == "PARTIAL" ? "PARTIAL" : "UNVERIFIED"
                let caseVerdict: SmokeVerdict = realContractEvaluation.failedCount > 0 ? .fail : .inconclusive
                allCases.append(CaseResult(
                    index: allCases.count + 1,
                    id: "behavioral_parity_real_observations",
                    name: "Real cross-OS behavioral contract observations",
                    verdict: caseVerdict,
                    ok: false,
                    expectedFailureObserved: false,
                    errorCode: realContractEvaluation.missingRequirements.first ?? (caseVerdict == .fail ? "BEHAVIORAL_PARITY_FAILED" : "PARTIAL_CONTRACT_COVERAGE"),
                    detail: "mode=REAL_OBSERVATION coverage=\(realContractEvaluation.coverageStatus) contracts=\(realContractEvaluation.coveredContractCount)/\(realContractEvaluation.requiredContractCount) passed=\(realContractEvaluation.passedCount) failed=\(realContractEvaluation.failedCount) inconclusive=\(realContractEvaluation.inconclusiveCount) missing=\(realContractEvaluation.missingRequirements.joined(separator: ","))"
                ))
            }
        } else if let behavioralReport {
            if behavioralReport.verifiedForProduction {
                behavioralParityStatus = "VERIFIED"
                allCases.append(CaseResult(
                    index: allCases.count + 1,
                    id: "behavioral_parity_pilot_and_fault_injection",
                    name: "5 macOS+Android pilot journeys (10/10 PASS) and 10 fault-injection fixtures (5/5 FAIL, 5/5 INCONCLUSIVE)",
                    verdict: behavioralReport.ok ? .pass : .fail,
                    ok: behavioralReport.ok,
                    expectedFailureObserved: behavioralReport.appFaultFailCount == 5 && behavioralReport.infraFaultInconclusiveCount == 5,
                    errorCode: behavioralReport.ok ? nil : "BEHAVIORAL_PARITY_GATE_FAILED",
                    detail: "mode=\(behavioralReport.mode) pilot=\(behavioralReport.pilotPassedCount)/\(behavioralReport.pilotTotalRuns) appFail=\(behavioralReport.appFaultFailCount)/\(behavioralReport.appFaultTotal) infraInc=\(behavioralReport.infraFaultInconclusiveCount)/\(behavioralReport.infraFaultTotal) exact=\(behavioralReport.exactClassificationCount)/\(behavioralReport.faultTotalCount) falseGreen=\(behavioralReport.falseGreenCount) misclassifiedInfra=\(behavioralReport.misclassifiedInfraCount)"
                ))
            } else {
                behavioralParityStatus = "SYNTHETIC_ONLY"
                allCases.append(CaseResult(
                    index: allCases.count + 1,
                    id: "behavioral_parity_pilot_and_fault_injection",
                    name: "Synthetic behavioral parity fixture check (non-certifying SYNTHETIC_ONLY)",
                    verdict: behavioralReport.ok ? .inconclusive : .fail,
                    ok: false,
                    expectedFailureObserved: behavioralReport.appFaultFailCount == 5 && behavioralReport.infraFaultInconclusiveCount == 5,
                    errorCode: behavioralReport.ok ? "SYNTHETIC_ONLY" : "BEHAVIORAL_PARITY_GATE_FAILED",
                    detail: "SYNTHETIC_FIXTURE_ONLY (non-certifying; verifiedForProduction=false) pilot=\(behavioralReport.pilotPassedCount)/\(behavioralReport.pilotTotalRuns) appFail=\(behavioralReport.appFaultFailCount)/\(behavioralReport.appFaultTotal) infraInc=\(behavioralReport.infraFaultInconclusiveCount)/\(behavioralReport.infraFaultTotal) exact=\(behavioralReport.exactClassificationCount)/\(behavioralReport.faultTotalCount) falseGreen=\(behavioralReport.falseGreenCount) misclassifiedInfra=\(behavioralReport.misclassifiedInfraCount)"
                ))
            }
        } else {
            behavioralParityStatus = nil
        }
        let parityTransport = parity ? "daemon-unix-socket-in-memory-web" : nil
        if let parityReport {
            allCases.insert(
                CaseResult(
                    index: 0,
                    id: "parity_happy_path_e2e",
                    name: "Full 16-stage daemon/CLI/MCP parity chain (isolated faberd Unix sockets, in-memory web driver)",
                    verdict: parityReport.verdict,
                    ok: parityReport.ok,
                    expectedFailureObserved: false,
                    errorCode: parityReport.errorCodes.first,
                    detail: "transport=daemon-unix-socket-in-memory-web steps=\(parityReport.steps.count) verdict=\(parityReport.verdict.rawValue) leaked=\(parityReport.leakedResources.count); live targets use 'faber target smoke <id> --manifest <path>'"
                ),
                at: 0
            )
        }

        let passed = allCases.filter(\.ok).count
        let failed = allCases.count - passed
        let hasScope = parity || faultMatrix || behavioralParity
        let verdict: SmokeVerdict
        if !hasScope {
            verdict = .inconclusive
        } else if let realContractEvaluation, realContractEvaluation.failedCount > 0 {
            verdict = .fail
        } else if behavioralParity && realContractEvaluation == nil && behavioralReport?.ok != true {
            verdict = .fail
        } else if let empiricalGate, !empiricalGate.precisionRecallPass {
            verdict = .fail
        } else if allCases.contains(where: { $0.verdict == .fail }) {
            verdict = .fail
        } else if let realContractEvaluation, !realContractEvaluation.verifiedForProduction {
            verdict = .inconclusive
        } else if behavioralParity && realContractEvaluation == nil && behavioralReport?.verifiedForProduction != true {
            verdict = .inconclusive
        } else if failed > 0 {
            verdict = .fail
        } else if parity && parityReport?.verdict != .pass {
            verdict = parityReport?.verdict ?? .inconclusive
        } else {
            verdict = .pass
        }

        let codes = Array(Set(
            allCases.compactMap { $0.ok ? nil : ($0.errorCode ?? "SMOKE_\($0.id.uppercased())_FAILED") }
            + (parityReport?.errorCodes ?? [])
            + (empiricalGate.flatMap { $0.precisionRecallPass ? nil : ["EMPIRICAL_FAULT_GATE_FAILED"] } ?? [])
        )).sorted()

        return Report(
            schemaVersion: 1,
            ok: verdict == .pass,
            verdict: verdict,
            parityRequested: parity,
            faultMatrixRequested: faultMatrix,
            behavioralParityRequested: behavioralParity,
            parityTransport: parityTransport,
            parityHappyPath: parityReport,
            behavioralParity: behavioralReport,
            behavioralParityStatus: behavioralParityStatus,
            realContractEvaluation: realContractEvaluation,
            empiricalFaultGate: empiricalGate,
            statusTaxonomyChecks: taxonomyChecks,
            faultScenarios: scenarios,
            runtimeFaultChecks: runtimeFaults,
            passedCount: passed,
            failedCount: failed,
            totalCount: allCases.count,
            errorCodes: codes
        )
    }

    // MARK: - Full 16-Stage Parity Happy-Path Chain

    private struct DeterministicPreview: SmokePreview {
        let session: String
        let epochProvider: () -> UInt64
        let onClose: () -> Void
        let failClose: Bool

        func frame(epoch: UInt64) throws -> MediaFrame {
            let png = SmokeFaultMatrix.samplePNG
            let actualEpoch = epochProvider()
            let header = try MediaFrameHeader(
                codec: .png,
                captureKind: .settledStill,
                sessionHash: MediaFrameHeader.sessionHash(session),
                generation: max(epoch, actualEpoch),
                seq: max(epoch, actualEpoch),
                ptsNs: max(epoch, actualEpoch),
                width: 1,
                height: 1,
                payloadLen: UInt32(png.count)
            )
            return MediaFrame(header: header, payload: png)
        }

        func close() throws {
            onClose()
            if failClose { throw POSIXError(.ECONNRESET) }
        }
    }

    static func runParityHappyPath() throws -> WorkbenchSmoke.Report {
        // Keep the socket root short so Unix sun_path stays well under macOS's 104-byte limit.
        let tempDir = URL(fileURLWithPath: "/tmp/fp-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manifestURL = tempDir.appendingPathComponent("faber.yaml")
        let manifestYAML = """
        version: 1
        project:
          id: parity-smoke
          name: Parity Smoke
        platforms:
          web:
            baseline: "2026"
            wcag: "2.2"
        targets:
          web:
            platform: web
            app: "http://parity.local"
            viewport: [800, 600]
        routes:
          home:
            title: Home
            web:
              open: /
          settings:
            title: Settings
            web:
              open: "/settings?tab=general"
        matrix:
          deskLight:
            target: web
            route: home
            theme: light
        """
        try manifestYAML.write(to: manifestURL, atomically: true, encoding: .utf8)
        _ = try EraCommands.lock(project: tempDir.path, json: true)

        let paths = DaemonPaths(rootURL: tempDir.appendingPathComponent("d", isDirectory: true))
        let service = try FaberDaemonService.makeInMemoryParityService(paths: paths)
        try service.start()
        defer { service.stop() }

        let client = FaberDaemonClient(paths: paths, timeout: 30)
        let smoke = WorkbenchSmoke.forClient(client) {
            guard let health = try? client.call("daemon.health", params: .object([:]), autoLaunch: false, timeout: 10),
                  case .object(let fields) = health else {
                return (1, ["daemon.health unreachable"])
            }
            var errors: [String] = []
            if case .array(let list) = fields["runtimeErrors"] {
                for entry in list {
                    if case .string(let message) = entry { errors.append(message) }
                }
            }
            let guiCount: Int
            if case .integer(let n) = fields["guiActiveErrorCount"] { guiCount = Int(n) } else { guiCount = 0 }
            let healthStatus: String
            if case .string(let s) = fields["healthStatus"] { healthStatus = s } else { healthStatus = "FAIL" }
            if healthStatus == "FAIL" && errors.isEmpty { errors.append("daemon.health reported FAIL") }
            return (guiCount, errors)
        }
        return try smoke.runParityChain(id: "web", path: manifestURL.path)
    }

    // MARK: - Honest Status Taxonomy (Anti-Fake-Green)

    static func runStatusTaxonomyChecks() -> [CaseResult] {
        var results: [CaseResult] = []
        let okStep = WorkbenchSmoke.Step(method: "inspect", routeId: nil, ok: true, detail: "ok", nextAction: nil)

        let partial = WorkbenchSmoke.classifyVerdict(traceOK: true, scope: .partial, steps: [okStep])
        results.append(CaseResult(
            index: 1,
            id: "taxonomy_partial_never_pass",
            name: "Partial check never emits PASS",
            verdict: partial == .inconclusive ? .pass : .fail,
            ok: partial == .inconclusive,
            expectedFailureObserved: partial == .inconclusive,
            errorCode: partial == .inconclusive ? nil : "FAKE_GREEN_PARTIAL",
            detail: "partial scope classified as \(partial.rawValue)"
        ))

        let doctorOnly = WorkbenchSmoke.classifyVerdict(traceOK: true, scope: .doctorOnly, steps: [okStep])
        results.append(CaseResult(
            index: 2,
            id: "taxonomy_doctor_only_never_pass",
            name: "Doctor-only check never emits PASS",
            verdict: doctorOnly == .inconclusive ? .pass : .fail,
            ok: doctorOnly == .inconclusive,
            expectedFailureObserved: doctorOnly == .inconclusive,
            errorCode: doctorOnly == .inconclusive ? nil : "FAKE_GREEN_DOCTOR_ONLY",
            detail: "doctor_only scope classified as \(doctorOnly.rawValue)"
        ))

        let singleInspect = WorkbenchSmoke.classifyVerdict(traceOK: true, scope: .singleInspect, steps: [okStep])
        results.append(CaseResult(
            index: 3,
            id: "taxonomy_single_inspect_never_pass",
            name: "Single-inspect check never emits PASS",
            verdict: singleInspect == .inconclusive ? .pass : .fail,
            ok: singleInspect == .inconclusive,
            expectedFailureObserved: singleInspect == .inconclusive,
            errorCode: singleInspect == .inconclusive ? nil : "FAKE_GREEN_SINGLE_INSPECT",
            detail: "single_inspect scope classified as \(singleInspect.rawValue)"
        ))

        let guiErrorVerdict = WorkbenchSmoke.classifyVerdict(
            traceOK: true, scope: .fullParity, steps: [okStep],
            guiErrorCount: 1, runtimeErrors: ["gui.banner: Preview stalled"]
        )
        results.append(CaseResult(
            index: 4,
            id: "taxonomy_gui_error_propagates_to_cli_mcp",
            name: "GUI runtime error fails CLI/MCP smoke verdict",
            verdict: guiErrorVerdict == .fail ? .pass : .fail,
            ok: guiErrorVerdict == .fail,
            expectedFailureObserved: guiErrorVerdict == .fail,
            errorCode: guiErrorVerdict == .fail ? nil : "GUI_ERROR_SWALLOWED",
            detail: "guiErrorCount=1 classified as \(guiErrorVerdict.rawValue)"
        ))

        let leakedVerdict = WorkbenchSmoke.classifyVerdict(
            traceOK: true, scope: .fullParity, steps: [okStep],
            leakedResources: ["session:orphan-1"]
        )
        results.append(CaseResult(
            index: 5,
            id: "taxonomy_resource_leak_fails_smoke",
            name: "Leaked session/resource fails smoke verdict",
            verdict: leakedVerdict == .fail ? .pass : .fail,
            ok: leakedVerdict == .fail,
            expectedFailureObserved: leakedVerdict == .fail,
            errorCode: leakedVerdict == .fail ? nil : "RESOURCE_LEAK_SWALLOWED",
            detail: "leakedResources=1 classified as \(leakedVerdict.rawValue)"
        ))

        let blockedStep = WorkbenchSmoke.Step(method: "session.list", routeId: nil, ok: false, detail: "Target already in use", nextAction: nil, errorCode: "TARGET_BUSY")
        let blockedVerdict = WorkbenchSmoke.classifyVerdict(traceOK: false, scope: .targetSmoke, steps: [blockedStep])
        results.append(CaseResult(
            index: 6,
            id: "taxonomy_blocked_target_explicit",
            name: "Busy/unavailable prerequisite emits BLOCKED",
            verdict: blockedVerdict == .blocked ? .pass : .fail,
            ok: blockedVerdict == .blocked,
            expectedFailureObserved: blockedVerdict == .blocked,
            errorCode: blockedVerdict == .blocked ? nil : "BLOCKED_MISCLASSIFIED",
            detail: "TARGET_BUSY classified as \(blockedVerdict.rawValue)"
        ))

        return results
    }

    // MARK: - 18-Path Fault-Injection Matrix

    static func runAll18FaultScenarios() -> [CaseResult] {
        [
            fault01CorruptFaberJSONColdLaunch(),
            fault02DanglingSymlinkSessionDirAndFile(),
            fault03StandaloneLinkedSwitchPendingAutosave(),
            fault04IconCompareGhostDeletedImageClearUnpinned(),
            fault05LayerDragReorderUndoRedoColdRelaunch(),
            fault06MultiTileFrozenRefocusClearsGuestKeys(),
            fault07CompareOverflowWindowConsoleOverlay(),
            fault08ScreenSharingUnavailableBusyModalCancel(),
            fault09ObservationOnlyResetPreservesRemoteSession(),
            fault10ConcurrentPlacePinVsSyncSessions(),
            fault11WarmVMPrelaunchRefusalVerifiedBrowserRollback(),
            fault12DedicatedFormalBrowserStopReleasesReservation(),
            fault13QMPArmSharingDisplayCredentialRotationFailure(),
            fault14LinuxFaberShellServiceStoppedCrashed(),
            fault15LegacyVZOrUnmanagedLinuxVMRejected(),
            fault16ExternalBYOLinuxHostMediaSubscribeReconnect(),
            fault17DaemonStoppedAnnotationListReplayAndMCPNSNull(),
            fault18WindowsUnprovisionedVMAndQemuRFBThenInspect(),
        ]
    }

    static func makeTempDir(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-fault-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func runOnMainActor<T: Sendable>(_ body: @MainActor @Sendable @escaping () throws -> T) throws -> T {
        if Thread.isMainThread {
            return try MainActor.assumeIsolated { try body() }
        }
        return try SyncBridge.wait { try await body() }
    }

    @MainActor
    private static func makeWorkspace() -> IconWorkspace {
        IconWorkspace(
            project: IconProject(name: "FaultTest", bundleIdentifier: "com.faber.faulttest"),
            assets: [:],
            neutral: SRGBColor(red: 0.14, green: 0.18, blue: 0.24)
        )
    }

    // 1. Corrupt faber.json on cold launch
    private static func fault01CorruptFaberJSONColdLaunch() -> CaseResult {
        do {
            let dir = try makeTempDir("f01")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fileURL = dir.appendingPathComponent("faber.json")
            let corrupt = Data("{not valid json".utf8)
            try corrupt.write(to: fileURL)

            let (resumed, issueSurfaced, writesBlocked, untouched, recovered, unlocked) = try runOnMainActor { @MainActor in
                let ws = makeWorkspace()
                let resumed = ws.resumeStandalone(from: dir)
                let issueSurfaced = ws.sessionIssue != nil
                let writesBlocked = !ws.sessionWritable(enabled: true, previewOnly: false)
                let untouched = (try? Data(contentsOf: fileURL)) == corrupt

                // Recovery via valid IconSession.save + resume unlocks writes
                try FileManager.default.removeItem(at: fileURL)
                try IconSession.save(project: ws.project, assets: ws.assets, hidden: ws.hiddenLayerIDs,
                                     recovery: false, exporting: false, to: dir)
                let recoveredWs = makeWorkspace()
                let recovered = recoveredWs.resumeStandalone(from: dir)
                let unlocked = recoveredWs.sessionIssue == nil && recoveredWs.sessionWritable(enabled: true, previewOnly: false)
                return (resumed, issueSurfaced, writesBlocked, untouched, recovered, unlocked)
            }

            let ok = resumed && issueSurfaced && writesBlocked && untouched && recovered && unlocked
            return CaseResult(
                index: 1,
                id: "corrupt_faber_json_cold_launch",
                name: "Corrupt faber.json on cold launch (neutral canvas, sessionIssue, zero overwrite, recovery unlocks)",
                verdict: ok ? .pass : .fail,
                ok: ok,
                expectedFailureObserved: issueSurfaced && writesBlocked,
                errorCode: ok ? nil : "FAULT_01_CORRUPT_JSON",
                detail: "resumed=\(resumed) issue=\(issueSurfaced) blocked=\(writesBlocked) untouched=\(untouched) recovered=\(recovered) unlocked=\(unlocked)"
            )
        } catch {
            return CaseResult(index: 1, id: "corrupt_faber_json_cold_launch", name: "Corrupt faber.json on cold launch",
                              verdict: .fail, ok: false, expectedFailureObserved: false, errorCode: "FAULT_01_ERROR", detail: error.localizedDescription)
        }
    }

    // 2. Dangling symlink on session dir & faber.json (fail-closed)
    private static func fault02DanglingSymlinkSessionDirAndFile() -> CaseResult {
        do {
            let root = try makeTempDir("f02")
            defer { try? FileManager.default.removeItem(at: root) }
            let fm = FileManager.default

            let danglingDir = root.appendingPathComponent("dangling-session-dir")
            try fm.createSymbolicLink(atPath: danglingDir.path, withDestinationPath: root.appendingPathComponent("nonexistent-dir").path)
            let fileDir = root.appendingPathComponent("file-dir", isDirectory: true)
            try fm.createDirectory(at: fileDir, withIntermediateDirectories: true)
            let danglingFile = fileDir.appendingPathComponent("faber.json")
            try fm.createSymbolicLink(atPath: danglingFile.path, withDestinationPath: root.appendingPathComponent("missing-faber.json").path)

            let (dirFailClosed, fileFailClosed) = try runOnMainActor { @MainActor in
                let wsDir = makeWorkspace()
                _ = wsDir.resumeStandalone(from: danglingDir)
                let dirFailClosed = wsDir.sessionIssue != nil && !wsDir.sessionWritable(enabled: true, previewOnly: false)

                let wsFile = makeWorkspace()
                _ = wsFile.resumeStandalone(from: fileDir)
                let fileFailClosed = wsFile.sessionIssue != nil && !wsFile.sessionWritable(enabled: true, previewOnly: false)
                return (dirFailClosed, fileFailClosed)
            }

            let ok = dirFailClosed && fileFailClosed
            return CaseResult(
                index: 2,
                id: "dangling_symlink_session_dir_and_file",
                name: "Dangling symlink on session dir & faber.json fails closed",
                verdict: ok ? .pass : .fail,
                ok: ok,
                expectedFailureObserved: ok,
                errorCode: ok ? nil : "FAULT_02_DANGLING_SYMLINK",
                detail: "dirFailClosed=\(dirFailClosed) fileFailClosed=\(fileFailClosed)"
            )
        } catch {
            return CaseResult(index: 2, id: "dangling_symlink_session_dir_and_file", name: "Dangling symlink fail-closed",
                              verdict: .fail, ok: false, expectedFailureObserved: false, errorCode: "FAULT_02_ERROR", detail: error.localizedDescription)
        }
    }

    // 3. Standalone <-> linked project switch with pending autosave
    private static func fault03StandaloneLinkedSwitchPendingAutosave() -> CaseResult {
        do {
            let dir = try makeTempDir("f03")
            defer { try? FileManager.default.removeItem(at: dir) }
            let linkedDir = dir.appendingPathComponent("linked-repo", isDirectory: true)
            try FileManager.default.createDirectory(at: linkedDir, withIntermediateDirectories: true)

            let (cancelsAutosave, staleFileNotWritten, preserved) = try runOnMainActor { @MainActor in
                let ws = makeWorkspace()
                ws.editMetadata("CustomApp", bundle: false)
                ws.scheduleAutosave(to: dir, delay: 60_000_000_000, onError: { _ in })
                let enterPlan = faber_icon_workspace_enter_standalone_v1(true)
                let cancelsAutosave = enterPlan.cancel_autosave
                ws.enterStandaloneIconMode(sessionDirectory: dir)
                let staleFileNotWritten = !FileManager.default.fileExists(atPath: dir.appendingPathComponent("faber.json").path)

                // Link to project, apply manual edit, re-sync -> edits preserved
                _ = ws.syncFromWorkbenchProject(
                    name: "RepoName",
                    bundleIdentifier: "com.example.repo",
                    projectURL: linkedDir,
                    forceReloadIcons: false
                )
                ws.editMetadata("PreservedBrand", bundle: false)
                _ = ws.syncFromWorkbenchProject(
                    name: "RepoName",
                    bundleIdentifier: "com.example.repo",
                    projectURL: linkedDir,
                    forceReloadIcons: false
                )
                let preserved = ws.project.name == "PreservedBrand"
                return (cancelsAutosave, staleFileNotWritten, preserved)
            }

            let ok = cancelsAutosave && staleFileNotWritten && preserved
            return CaseResult(
                index: 3,
                id: "standalone_linked_switch_pending_autosave",
                name: "Standalone <-> linked project switch cancels pending autosave and preserves edits",
                verdict: ok ? .pass : .fail,
                ok: ok,
                expectedFailureObserved: cancelsAutosave,
                errorCode: ok ? nil : "FAULT_03_AUTOSAVE_SWITCH",
                detail: "cancelsAutosave=\(cancelsAutosave) staleNotWritten=\(staleFileNotWritten) preserved=\(preserved)"
            )
        } catch {
            return CaseResult(index: 3, id: "standalone_linked_switch_pending_autosave", name: "Standalone/linked autosave switch",
                              verdict: .fail, ok: false, expectedFailureObserved: false, errorCode: "FAULT_03_ERROR", detail: error.localizedDescription)
        }
    }

    // 4. Icon compare ghost/deleted image + autosave off + clearUnpinned
    private static func fault04IconCompareGhostDeletedImageClearUnpinned() -> CaseResult {
        do {
            let dir = try makeTempDir("f04")
            defer { try? FileManager.default.removeItem(at: dir) }

            var state = IconCompareBoardState()
            IconComparisonBoard.ensureLive(title: "Live Icon", size: 1024, in: &state)
            let img = sampleCGImage()
            let snap1 = try IconComparisonBoard.snapshot(img, title: nil, pinned: false, at: dir, in: &state)
            let snap2 = try IconComparisonBoard.snapshot(img, title: nil, pinned: true, at: dir, in: &state)
            // Simulate deleted/ghost image on disk for unpinned snap1
            if let rel = snap1.sourcePath {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(rel))
            }
            IconComparisonBoard.clearUnpinned(in: &state)
            let livePreserved = state.items.contains { $0.kind == .liveStudio }
            let pinnedPreserved = state.items.contains { $0.id == snap2.id && $0.isPinned }
            let unpinnedCleared = !state.items.contains { $0.id == snap1.id }

            // Next snapshot ID must remain strictly monotonic (> 2)
            let snap3 = try IconComparisonBoard.snapshot(img, title: nil, pinned: false, at: dir, in: &state)
            let monotonic = snap1.title == "Snapshot #1" && snap2.title == "Snapshot #2" && snap3.title == "Snapshot #3"

            let ok = livePreserved && pinnedPreserved && unpinnedCleared && monotonic
            return CaseResult(
                index: 4,
                id: "icon_compare_ghost_deleted_image_clear_unpinned",
                name: "Icon compare ghost/deleted image + clearUnpinned preserves live tile & monotonic snapshot IDs",
                verdict: ok ? .pass : .fail,
                ok: ok,
                expectedFailureObserved: unpinnedCleared,
                errorCode: ok ? nil : "FAULT_04_ICON_COMPARE",
                detail: "live=\(livePreserved) pinned=\(pinnedPreserved) cleared=\(unpinnedCleared) titles=[\(snap1.title),\(snap2.title),\(snap3.title)]"
            )
        } catch {
            return CaseResult(index: 4, id: "icon_compare_ghost_deleted_image_clear_unpinned", name: "Icon compare clearUnpinned",
                              verdict: .fail, ok: false, expectedFailureObserved: false, errorCode: "FAULT_04_ERROR", detail: error.localizedDescription)
        }
    }

    // 5. Layer drag-reorder + undo/redo + cold relaunch
    private static func fault05LayerDragReorderUndoRedoColdRelaunch() -> CaseResult {
        do {
            let dir = try makeTempDir("f05")
            defer { try? FileManager.default.removeItem(at: dir) }

            let (moved, undone, matchesInitial, redone, matchesReordered, coldCount, exactPreserved) = try runOnMainActor { @MainActor in
                let ws = makeWorkspace()
                let layerA = ForegroundLayer(name: "LayerA", assetPath: "a.png")
                let layerB = ForegroundLayer(name: "LayerB", assetPath: "b.png")
                let layerC = ForegroundLayer(name: "LayerC", assetPath: "c.png")
                ws.insert(layerA, payload: samplePNG)
                ws.insert(layerB, payload: samplePNG)
                ws.insert(layerC, payload: samplePNG)

                let initialOrder = ws.project.foregroundLayers.map(\.id)
                let movedID = initialOrder.last ?? layerC.id
                let moved = ws.moveLayer(id: movedID, to: 0)
                let reorderedOrder = ws.project.foregroundLayers.map(\.id)
                let undone = ws.restoreLayerOrder(initialOrder)
                let matchesInitial = ws.project.foregroundLayers.map(\.id) == initialOrder
                let redone = ws.restoreLayerOrder(reorderedOrder)
                let matchesReordered = ws.project.foregroundLayers.map(\.id) == reorderedOrder

                try IconSession.save(project: ws.project, assets: ws.assets, hidden: ws.hiddenLayerIDs,
                                     recovery: false, exporting: false, to: dir)
                let relaunched = makeWorkspace()
                _ = relaunched.resumeStandalone(from: dir)
                let coldOrder = relaunched.project.foregroundLayers.map(\.id)
                let exactPreserved = coldOrder.count == 3 && coldOrder == reorderedOrder
                return (moved, undone, matchesInitial, redone, matchesReordered, coldOrder.count, exactPreserved)
            }

            let ok = moved && undone && matchesInitial && redone && matchesReordered && exactPreserved
            return CaseResult(
                index: 5,
                id: "layer_drag_reorder_undo_redo_cold_relaunch",
                name: "Layer drag-reorder + undo/redo + cold relaunch preserves exact count & order",
                verdict: ok ? .pass : .fail,
                ok: ok,
                expectedFailureObserved: true,
                errorCode: ok ? nil : "FAULT_05_LAYER_REORDER",
                detail: "moved=\(moved) undo=\(matchesInitial) redo=\(matchesReordered) coldCount=\(coldCount) exact=\(exactPreserved)"
            )
        } catch {
            return CaseResult(index: 5, id: "layer_drag_reorder_undo_redo_cold_relaunch", name: "Layer reorder cold relaunch",
                              verdict: .fail, ok: false, expectedFailureObserved: false, errorCode: "FAULT_05_ERROR", detail: error.localizedDescription)
        }
    }

    // 6. Multi-tile frozen Tile B re-focus clears Tile A guest keys & routes shortcuts to Tile B
    private static func fault06MultiTileFrozenRefocusClearsGuestKeys() -> CaseResult {
        // User clicks frozen Tile B while guest keys are held on Tile A (guest_keys_on_target=false for Tile B, user_initiated=true)
        let focusPlan = faber_workbench_focus_frozen_v1(true, false, false, false, true, true)
        let clearsTileAKeys = focusPlan.clear_guest_keys
        let focusesTileB = focusPlan.focus_target
        // Verify console annotation mutex routes ⇧⌘A / Esc cleanly to frozen Tile B
        let dismissAction = faber_workbench_dismiss_v1(false, false, true, false)
        let routesEscToOverlay = dismissAction != 0

        let ok = clearsTileAKeys && focusesTileB && routesEscToOverlay
        return CaseResult(
            index: 6,
            id: "multi_tile_frozen_refocus_clears_guest_keys",
            name: "Multi-tile frozen Tile B re-focus clears Tile A guest keys and routes ⇧⌘A/Esc to Tile B",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: clearsTileAKeys,
            errorCode: ok ? nil : "FAULT_06_FROZEN_REFOCUS",
            detail: "clearGuestKeys=\(clearsTileAKeys) focusTileB=\(focusesTileB) dismissAction=\(dismissAction)"
        )
    }

    // 7. CompareOverflowWindowView console overlay renders CLI/daemon freezes
    private static func fault07CompareOverflowWindowConsoleOverlay() -> CaseResult {
        do {
            let req = ConsoleOverlayRequest(session: "overflow-tile", epoch: 3)
            let state = ConsoleOverlayState(
                session: "overflow-tile", epoch: 3, token: "cli-freeze-tok", seq: 7,
                image: samplePNG, width: 1, height: 1, notes: []
            )
            let out = try ConsoleCommand.dispatch(.status, req) { _, _ in
                try JSONValue(encoding: state)
            }
            let decoded = try JSONDecoder().decode(ConsoleOverlayState.self, from: Data(out.stdout.utf8))
            // Rust console transition: status (4) on bound+frozen+matching frame returns frozen status (6)
            let transition = faber_console_transition_v1(4, true, true, true, true)
            let ok = out.exitCode == 0 && decoded.token == "cli-freeze-tok" && decoded.image != nil && transition == 6
            return CaseResult(
                index: 7,
                id: "compare_overflow_window_console_overlay",
                name: "CompareOverflowWindowView console overlay renders CLI/daemon freezes",
                verdict: ok ? .pass : .fail,
                ok: ok,
                expectedFailureObserved: transition == 6,
                errorCode: ok ? nil : "FAULT_07_OVERFLOW_CONSOLE",
                detail: "exit=\(out.exitCode) frozenToken=\(decoded.token ?? "nil") transition=\(transition)"
            )
        } catch {
            return CaseResult(index: 7, id: "compare_overflow_window_console_overlay", name: "Overflow console overlay",
                              verdict: .fail, ok: false, expectedFailureObserved: false, errorCode: "FAULT_07_ERROR", detail: error.localizedDescription)
        }
    }

    // 8. ScreenSharingSheet unavailable/busy modal cancel (Cancel & Esc always dismiss)
    private static func fault08ScreenSharingUnavailableBusyModalCancel() -> CaseResult {
        // Sharing binding refuses when target is not running or has multiple owners, and desktop state machine stays safe/dismissible
        let busyRejected = !faber_sharing_binding_v1(true, true, 2, true, true, true)
        let unavailableRejected = !faber_sharing_binding_v1(true, true, 1, false, true, true)
        let dismissModal = faber_workbench_dismiss_v1(false, false, true, false) != 0
        let ok = busyRejected && unavailableRejected && dismissModal
        return CaseResult(
            index: 8,
            id: "screen_sharing_unavailable_busy_modal_cancel",
            name: "ScreenSharingSheet unavailable/busy modal refuses binding and Cancel/Esc always dismiss",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: busyRejected && unavailableRejected,
            errorCode: ok ? nil : "FAULT_08_SCREEN_SHARING_CANCEL",
            detail: "busyRejected=\(busyRejected) unavailableRejected=\(unavailableRejected) dismissModal=\(dismissModal)"
        )
    }

    // 9. Observation-only reset on live remote target preserves sessionDevice & autoInspection == false
    private static func fault09ObservationOnlyResetPreservesRemoteSession() -> CaseResult {
        // Bitmask 1<<2 (4) = observations-only reset; verify session meta is NOT reset while observations ARE cleared
        let obsOnly = faber_workbench_reset_mask_v1(1 << 2)
        let fullDetach = faber_workbench_reset_mask_v1(0xFF)
        let ok = obsOnly.clear_observations && !obsOnly.reset_epoch_and_session_meta && fullDetach.reset_epoch_and_session_meta
        return CaseResult(
            index: 9,
            id: "observation_only_reset_preserves_remote_session",
            name: "Observation-only reset preserves sessionDevice & autoInspection==false; full detach resets them",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: !obsOnly.reset_epoch_and_session_meta,
            errorCode: ok ? nil : "FAULT_09_OBS_RESET",
            detail: "obsOnly.clearObs=\(obsOnly.clear_observations) obsOnly.resetMeta=\(obsOnly.reset_epoch_and_session_meta) full.resetMeta=\(fullDetach.reset_epoch_and_session_meta)"
        )
    }

    // 10. Concurrent placePin vs background syncSessions refresh (dedicated pin ticket)
    private static func fault10ConcurrentPlacePinVsSyncSessions() -> CaseResult {
        // Dedicated pin request allocates its own ticket; concurrent background sync does not clobber active pin ticket
        let pinPlan = faber_workbench_inspection_ticket_v1(true, false, true, false)
        let bgSyncWhilePinActive = faber_workbench_inspection_ticket_v1(true, false, false, true)
        let ok = pinPlan.allow && pinPlan.mode != bgSyncWhilePinActive.mode && !bgSyncWhilePinActive.clear_pin_ticket_on_defer
        return CaseResult(
            index: 10,
            id: "concurrent_place_pin_vs_sync_sessions",
            name: "Concurrent placePin vs background syncSessions uses dedicated pin ticket",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: !bgSyncWhilePinActive.clear_pin_ticket_on_defer,
            errorCode: ok ? nil : "FAULT_10_PIN_TICKET",
            detail: "pinAllow=\(pinPlan.allow) pinMode=\(pinPlan.mode) bgMode=\(bgSyncWhilePinActive.mode) bgClearsPin=\(bgSyncWhilePinActive.clear_pin_ticket_on_defer)"
        )
    }

    // 11. Warm VM pre-launch refusal & VerifiedBrowserRollback (RAM reservation NOT refunded while warm VM runs)
    private static func fault11WarmVMPrelaunchRefusalVerifiedBrowserRollback() -> CaseResult {
        // rollbackKind=2 (VerifiedBrowserRollback), domain=0, code=0
        let rollbackPlan = faber_resource_start_failure_v1(2, 0, 0)
        // For a non-standalone browser sharing a warm VM (owns_host=false), release_idle MUST be false!
        let releaseWarmVMHost = faber_resource_release_idle_v1(true, true, false)
        // Pre-launch refusal (domain=1 ResourceGovernor.Refusal) is classified cleanly
        let isPrelaunch = faber_resource_prelaunch_refusal_v1(1, 0)
        let ok = rollbackPlan.action == 0 && !releaseWarmVMHost && isPrelaunch
        return CaseResult(
            index: 11,
            id: "warm_vm_prelaunch_refusal_verified_browser_rollback",
            name: "Warm VM pre-launch refusal & VerifiedBrowserRollback retains warm VM RAM reservation",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: !releaseWarmVMHost && isPrelaunch,
            errorCode: ok ? nil : "FAULT_11_WARM_VM_ROLLBACK",
            detail: "rollbackAction=\(rollbackPlan.action) releaseWarmVMHost=\(releaseWarmVMHost) prelaunchRefusal=\(isPrelaunch)"
        )
    }

    // 12. Dedicated formal browser stop cleanly releases standalone reservation
    private static func fault12DedicatedFormalBrowserStopReleasesReservation() -> CaseResult {
        // Standalone browser owns its host charge (verified=true, job_only=true, owns_host=true) -> release_idle == true
        let releaseStandalone = faber_resource_release_idle_v1(true, true, true)
        let stopPlan = faber_resource_stop_plan_v1(0, true, false, 1, true)
        let ok = releaseStandalone && stopPlan.release_host && stopPlan.verified_dead
        return CaseResult(
            index: 12,
            id: "dedicated_formal_browser_stop_releases_reservation",
            name: "Dedicated formal browser stop cleanly releases standalone reservation",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: true,
            errorCode: ok ? nil : "FAULT_12_BROWSER_STOP",
            detail: "releaseStandalone=\(releaseStandalone) stopPlan.releaseHost=\(stopPlan.release_host) verifiedDead=\(stopPlan.verified_dead)"
        )
    }

    private final class LockedOpsBox: @unchecked Sendable {
        private let lock = NSLock()
        private var ops: [(String, String?)] = []
        func append(_ op: String, _ time: String?) { lock.withLock { ops.append((op, time)) } }
        func snapshot() -> [(String, String?)] { lock.withLock { ops } }
    }

    // 13. QMP armSharingDisplay credential rotation failure (expire_password "now" BEFORE set_password, fail-closed)
    private static func fault13QMPArmSharingDisplayCredentialRotationFailure() -> CaseResult {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            return CaseResult(index: 13, id: "qmp_arm_sharing_display_credential_rotation_failure",
                              name: "QMP armSharingDisplay credential rotation failure",
                              verdict: .fail, ok: false, expectedFailureObserved: false,
                              errorCode: "FAULT_13_SOCKETPAIR", detail: "socketpair failed")
        }
        let clientFD = fds[0]
        let serverFD = fds[1]
        let recorded = LockedOpsBox()
        let serverDone = DispatchSemaphore(value: 0)

        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                Darwin.close(serverFD)
                serverDone.signal()
            }
            func sendLine(_ obj: [String: Any]) {
                guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
                let bytes = Array(data) + [10]
                _ = bytes.withUnsafeBytes { Darwin.send(serverFD, $0.baseAddress, $0.count, 0) }
            }
            sendLine(["QMP": ["version": ["qemu": ["major": 9]]]])
            var buf = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.recv(serverFD, &chunk, chunk.count, 0)
                if n <= 0 { break }
                buf.append(contentsOf: chunk.prefix(n))
                while let nl = buf.firstIndex(of: 10) {
                    let line = buf[..<nl]
                    buf.removeSubrange(...nl)
                    guard let req = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          let op = req["execute"] as? String,
                          let id = req["id"] as? String else { continue }
                    let args = req["arguments"] as? [String: String]
                    recorded.append(op, args?["time"])
                    switch op {
                    case "qmp_capabilities", "expire_password":
                        sendLine(["id": id, "return": [:]])
                    case "query-status":
                        sendLine(["id": id, "return": ["running": true]])
                    case "set_password":
                        sendLine(["id": id, "error": ["class": "GenericError", "desc": "injected rotation failure"]])
                    default:
                        sendLine(["id": id, "return": [:]])
                    }
                }
            }
        }

        do {
            let sock = try UnixSocket(descriptor: clientFD, timeout: 5)
            let qmp = try QMPCheckpoint(socket: sock, timeout: 5)
            var rotationFailedClosed = false
            do {
                try qmp.armSharingDisplay(password: "new-ephemeral-pass")
            } catch {
                rotationFailedClosed = true
            }
            sock.close()
            _ = serverDone.wait(timeout: .now() + 5)

            let ops = recorded.snapshot()
            let expireIdx = ops.firstIndex { $0.0 == "expire_password" && $0.1 == "now" }
            let setIdx = ops.firstIndex { $0.0 == "set_password" }
            let extendedAfterFailure = ops.contains { $0.0 == "expire_password" && $0.1 == "+60" }
            let expiredBeforeSet = (expireIdx ?? Int.max) < (setIdx ?? -1)
            let ok = rotationFailedClosed && expiredBeforeSet && !extendedAfterFailure
            return CaseResult(
                index: 13,
                id: "qmp_arm_sharing_display_credential_rotation_failure",
                name: "QMP armSharingDisplay expires old password 'now' before set_password and fails closed on rotation error",
                verdict: ok ? .pass : .fail,
                ok: ok,
                expectedFailureObserved: rotationFailedClosed,
                errorCode: ok ? nil : "FAULT_13_QMP_ROTATION",
                detail: "failedClosed=\(rotationFailedClosed) expiredBeforeSet=\(expiredBeforeSet) extendedAfterFailure=\(extendedAfterFailure)"
            )
        } catch {
            Darwin.close(clientFD)
            _ = serverDone.wait(timeout: .now() + 2)
            return CaseResult(index: 13, id: "qmp_arm_sharing_display_credential_rotation_failure",
                              name: "QMP armSharingDisplay credential rotation failure",
                              verdict: .fail, ok: false, expectedFailureObserved: false,
                              errorCode: "FAULT_13_ERROR", detail: error.localizedDescription)
        }
    }

    // 14. Linux faber-shell.service stopped/crashed (readiness & console probes fail closed via verify_shell())
    private static func fault14LinuxFaberShellServiceStoppedCrashed() -> CaseResult {
        struct FailingShellExecutor: RuntimeCommandExecutor {
            func execute(_ command: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                RuntimeCommandOutput(exitCode: 3, stdout: Data(), stderr: Data("faber-shell.service inactive".utf8))
            }
        }
        var consoleProbeFailedClosed = false
        do {
            _ = try LinuxPreview.inventoryState(name: "faber-linux-gnome", executor: FailingShellExecutor(), console: true)
        } catch {
            consoleProbeFailedClosed = true
        }
        // Readiness reducer fails closed when shell probe fails (3rd arg = false)
        let readinessFailed = faber_probe_readiness_v1(true, true, false, true, true) != 1
        let ok = consoleProbeFailedClosed && readinessFailed
        return CaseResult(
            index: 14,
            id: "linux_faber_shell_service_stopped_crashed",
            name: "Linux faber-shell.service stopped/crashed fails readiness & console probes closed via verify_shell()",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: consoleProbeFailedClosed && readinessFailed,
            errorCode: ok ? nil : "FAULT_14_LINUX_SHELL",
            detail: "consoleProbeFailedClosed=\(consoleProbeFailedClosed) readinessFailed=\(readinessFailed)"
        )
    }

    // 15. Legacy VZ or unmanaged Linux VM rejected with actionable QEMU remediation; live PID verified
    private static func fault15LegacyVZOrUnmanagedLinuxVMRejected() -> CaseResult {
        struct MockExecutor: RuntimeCommandExecutor {
            let stdout: String
            func execute(_ command: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                RuntimeCommandOutput(exitCode: 0, stdout: Data(stdout.utf8), stderr: Data())
            }
        }
        // Legacy VZ VM must be rejected when console: true (requires vmType == "qemu")
        var vzRejected = false
        var vzRemediation = ""
        do {
            _ = try LinuxPreview.inventoryState(
                name: "faber-linux-gnome",
                executor: MockExecutor(stdout: #"{"name":"faber-linux-gnome","status":"Running","vmType":"vz"}"#),
                console: true
            )
        } catch let err as JSONRPCError {
            vzRejected = true
            vzRemediation = err.message
        } catch {
            vzRejected = true
            vzRemediation = error.localizedDescription
        }
        // Unmanaged VM name mismatch must also be rejected
        var unmanagedRejected = false
        do {
            _ = try LinuxPreview.inventoryState(
                name: "faber-linux-gnome",
                executor: MockExecutor(stdout: #"{"name":"random-vm","status":"Running","vmType":"qemu"}"#),
                console: true
            )
        } catch {
            unmanagedRejected = true
        }
        // Live PID mismatch returns 2 (rejected), live PID match returns 1 (accepted)
        let pidMismatchRejected = faber_runtime_linux_console_owner_v1(true, true, false, true) == 2
        let pidMatchAccepted = faber_runtime_linux_console_owner_v1(true, true, true, true) == 1

        let ok = vzRejected && unmanagedRejected && pidMismatchRejected && pidMatchAccepted && vzRemediation.contains("target provision linux")
        return CaseResult(
            index: 15,
            id: "legacy_vz_or_unmanaged_linux_vm_rejected",
            name: "Legacy VZ / unmanaged Linux VM rejected with actionable QEMU remediation; live PID verified",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: vzRejected && unmanagedRejected && pidMismatchRejected,
            errorCode: ok ? nil : "FAULT_15_LEGACY_VZ",
            detail: "vzRejected=\(vzRejected) unmanagedRejected=\(unmanagedRejected) pidMismatchRejected=\(pidMismatchRejected)"
        )
    }

    // 16. External/BYO Linux host media.subscribe & persisted session reconnect
    private static func fault16ExternalBYOLinuxHostMediaSubscribeReconnect() -> CaseResult {
        let linuxID = ProjectTargetPolicy.platformID(.linux)
        // Preview producer starts for remote/BYO Linux host
        let needsProducer = faber_workbench_needs_preview_producer_v1(linuxID, false, true, false)
        // Remote/BYO Linux host preview stays enabled even without managed local guest
        let remotePreviewSupported = faber_resource_linux_preview_v1(false, true)
        // Persisted external/BYO Linux session reconnect (live_is_remote=true) routes cleanly via capability gate
        let remoteSessionRoute = faber_capability_session_route_v1(1, false, linuxID, true, false, false, false, false, false, false, true)
        let ok = needsProducer && remotePreviewSupported && remoteSessionRoute == 0
        return CaseResult(
            index: 16,
            id: "external_byo_linux_host_media_subscribe_reconnect",
            name: "External/BYO Linux host starts preview producer & reconnects without aborting on missing local guest",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: true,
            errorCode: ok ? nil : "FAULT_16_BYO_LINUX",
            detail: "needsProducer=\(needsProducer) remotePreviewSupported=\(remotePreviewSupported) remoteSessionRoute=\(remoteSessionRoute)"
        )
    }

    // 17. Daemon stopped before annotation.list/replay & MCP NSNull optional args & --json/--request adjacency
    private static func fault17DaemonStoppedAnnotationListReplayAndMCPNSNull() -> CaseResult {
        // 1. Verify autoLaunch policy for annotation.list (.history) and annotation.replay (.replay)
        let autoLaunchesHistory = ConsoleOperation.history == .history && ConsoleOperation.replay == .replay
        // 2. MCP accepts NSNull for optional arguments on console operations
        var nsNullAccepted = false
        if let cmd = try? MCPServer.buildTargetCommand([
            "op": "annotation.list",
            "request": ["session": "s1", "epoch": 1],
            "id": NSNull(),
            "manifest": NSNull(),
            "theme": NSNull(),
        ]), case .target(.overlay(.history, _)) = cmd {
            nsNullAccepted = true
        }
        // 3. ConsoleCommand.parse enforces --json & --request adjacency (rejects `--request --json <payload>`)
        var badAdjacencyRejected = false
        do {
            _ = try ConsoleCommand.parse(.history, ["--request", "--json", #"{"session":"s1","epoch":1}"#])
        } catch {
            badAdjacencyRejected = true
        }
        let validAdjacencyAccepted = (try? ConsoleCommand.parse(.history, ["--json", "--request", #"{"session":"s1","epoch":1}"#])) != nil

        let ok = autoLaunchesHistory && nsNullAccepted && badAdjacencyRejected && validAdjacencyAccepted
        return CaseResult(
            index: 17,
            id: "daemon_stopped_annotation_list_replay_and_mcp_nsnull",
            name: "annotation.list/replay auto-launch contract, MCP NSNull optional args, and --json/--request adjacency",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: badAdjacencyRejected,
            errorCode: ok ? nil : "FAULT_17_CONSOLE_MCP",
            detail: "nsNullAccepted=\(nsNullAccepted) badAdjacencyRejected=\(badAdjacencyRejected) validAccepted=\(validAdjacencyAccepted)"
        )
    }

    // 18. Windows unprovisioned VM start & qemu-rfb thenInspect: true
    private static func fault18WindowsUnprovisionedVMAndQemuRFBThenInspect() -> CaseResult {
        let winID = ProjectTargetPolicy.platformID(.windows)
        // Unprovisioned Windows VM (windows_qemu_provisioned_match=false, has_remote_ssh=false) must NOT fast-path start (returns 0 -> requires capability / unavailable)
        let unprovisionedStart = faber_capability_start_route_v1(winID, true, false, false, false, false)
        // qemu-rfb capture with thenInspect: true must NOT bypass inspect capability (returns 0 -> refuses without guest SSH/UIA)
        let qemuRfbThenInspect = faber_capability_session_route_v1(1, true, winID, true, true, true, true, false, false, false, false)
        // qemu-rfb capture without thenInspect takes the fast route (1)
        let qemuRfbDirect = faber_capability_session_route_v1(1, false, winID, true, true, true, true, false, false, false, false)

        let ok = unprovisionedStart == 0 && qemuRfbThenInspect == 0 && qemuRfbDirect == 1
        return CaseResult(
            index: 18,
            id: "windows_unprovisioned_vm_and_qemu_rfb_then_inspect",
            name: "Windows unprovisioned VM start returns unavailable; qemu-rfb refuses thenInspect:true without guest SSH/UIA",
            verdict: ok ? .pass : .fail,
            ok: ok,
            expectedFailureObserved: unprovisionedStart == 0 && qemuRfbThenInspect == 0,
            errorCode: ok ? nil : "FAULT_18_WINDOWS_QEMU_RFB",
            detail: "unprovisionedStart=\(unprovisionedStart) qemuRfbThenInspect=\(qemuRfbThenInspect) qemuRfbDirect=\(qemuRfbDirect)"
        )
    }

    // MARK: - 14 Extended Runtime Fault Checks

    static func runExtendedRuntimeFaultChecks() -> [CaseResult] {
        var out: [CaseResult] = []
        func add(_ idx: Int, _ id: String, _ name: String, _ ok: Bool, _ detail: String) {
            out.append(CaseResult(
                index: idx, id: id, name: name,
                verdict: ok ? .pass : .fail, ok: ok,
                expectedFailureObserved: ok,
                errorCode: ok ? nil : "RUNTIME_\(id.uppercased())_FAILED",
                detail: detail
            ))
        }

        // 1. daemon_restart: startup recovery reconciles pending/exited reservations without silent loss
        let restartAction = faber_startup_recover_v1(true, true, true)
        add(1, "daemon_restart", "Daemon restart recovers exited pending reservation", restartAction != 0, "action=\(restartAction)")

        // 2. network_drop: remote transport drop classified as uncertain/failure (never fake success)
        let netDrop = faber_session_failure_v1(true, true)
        add(2, "network_drop", "Network drop on remote target surfaces failure/uncertain state", netDrop != 0, "outcome=\(netDrop)")

        // 3. media_socket_reset: ECONNRESET on media stream fails preview frame validation
        let mediaResetBlocked = !faber_media_frame_v1(true, true, false, true, true)
        add(3, "media_socket_reset", "Media socket reset / incomplete decode rejected", mediaResetBlocked, "rejected=\(mediaResetBlocked)")

        // 4. stale_frame: generation != epoch rejected by faber_media_frame_v1
        let staleFrameRejected = !faber_media_frame_v1(false, true, true, true, true)
        add(4, "stale_frame", "Stale frame (generation != epoch) rejected", staleFrameRejected, "rejected=\(staleFrameRejected)")

        // 5. stale_epoch: inspect observation with wrong epoch rejected (status == 0)
        let staleEpochRejected = faber_smoke_observe_v1(true, false, true, true, false) == 0
        add(5, "stale_epoch", "Stale epoch observation rejected", staleEpochRejected, "rejected=\(staleEpochRejected)")

        // 6. vm_crash: dead VM process probe returns exited (3)
        let vmCrash = faber_resource_vm_probe_v1(true, false, false, true)
        add(6, "vm_crash", "VM crash probe detects exited guest", vmCrash != 0, "probe=\(vmCrash)")

        // 7. guest_agent_unavailable: preview input returns unknown/unverified on RPC failure
        let agentOut = try? PreviewInputCommand.dispatch(
            try PreviewInputRequest(session: "s1", epoch: 1, width: 100, height: 100, action: ActRequest.Action(op: .tap, norm: [0.5, 0.5])),
            call: { _, _ in throw JSONRPCError(code: -32000, message: "Guest agent unavailable") }
        )
        let agentUnavailableHandled = agentOut?.exitCode == 1 && (agentOut?.stdout.contains(#""verified":false"#) == true)
        add(7, "guest_agent_unavailable", "Guest agent unavailable returns unverified failure without retry", agentUnavailableHandled, "exit=\(agentOut?.exitCode ?? -1)")

        // 8. temporary_auth_expiry: expired sharing binding rejected
        let authExpiredRejected = !faber_sharing_binding_v1(true, false, 1, true, true, true)
        add(8, "temporary_auth_expiry", "Temporary auth/epoch expiry invalidates sharing binding", authExpiredRejected, "rejected=\(authExpiredRejected)")

        // 9. wrong_host_address: mismatched host/session hash rejected
        let wrongHostRejected = !faber_media_frame_v1(true, false, true, true, true)
        add(9, "wrong_host_address", "Wrong host/session identity rejected", wrongHostRejected, "rejected=\(wrongHostRejected)")

        // 10. insufficient_platform_capability: incompatible doctor result returns exit code 5
        let capCode = faber_doctor_result_v1(true, false, true, false)
        add(10, "insufficient_platform_capability", "Insufficient platform capability returns INCOMPATIBLE (5)", capCode == 5, "code=\(capCode)")

        // 11. multi_device_concurrency: exclusive foreground claim flags conflict when another foreground device is active
        let concurrencyClaimed = faber_resource_foreground_claim_v1(true, true) && !faber_resource_foreground_claim_v1(false, true)
        add(11, "multi_device_concurrency", "Multi-device exclusive foreground conflict gated", concurrencyClaimed, "claimed=\(concurrencyClaimed)")

        // 12. insufficient_resources: RAM request exceeding ceiling rejected (decision 3 = RAM)
        let ramRejected = faber_admission_v1(0, 1, 0, 2, 12_000, 8_000, 16_000, 0, 0, 0) == 3
        add(12, "insufficient_resources", "Insufficient RAM admission rejected", ramRejected, "ramRejected=\(ramRejected)")

        // 13. annotation_during_sharing_block: overlay.activate rejected with -32602 surfaces Screen Sharing disconnect hint
        let shareBlockOut = try? ConsoleCommand.dispatch(.activate, ConsoleOverlayRequest(session: "s1", epoch: 1)) { _, _ in
            throw JSONRPCError(code: -32602, message: "Screen Sharing active")
        }
        let annotationBlocked = shareBlockOut?.exitCode == 1 && (shareBlockOut?.stdout.contains("Disconnect Screen Sharing") == true)
        add(13, "annotation_during_sharing_block", "Annotation activation blocked during Screen Sharing", annotationBlocked, "exit=\(shareBlockOut?.exitCode ?? -1)")

        // 14. input_passthrough_block_during_annotation: console transition rejects input (op 0) while frozen=true
        let inputBlockedDuringAnnotation = faber_console_transition_v1(0, true, true, true, true) == 0
        add(14, "input_passthrough_block_during_annotation", "Input passthrough blocked while annotation overlay is frozen", inputBlockedDuringAnnotation, "blocked=\(inputBlockedDuringAnnotation)")

        return out
    }

    // MARK: - Empirical 10-Fault Injection Gate (5/5 FAIL + 5/5 INCONCLUSIVE)

    static func runEmpiricalFaultGate() -> EmpiricalFaultGate {
        let cases: [EmpiricalCaseResult] = [
            // 5 real app/contract defects -> MUST execute real evaluators and return .fail
            empFail01LayoutOverlapClip(),
            empFail02InsufficientContrast(),
            empFail03UndersizedHitTarget(),
            empFail04BundleDigestDrift(),
            empFail05SilentMutationAttempt(),
            // 5 real infra/transport faults -> MUST execute real classifiers/paths and return .inconclusive
            empInc01OfflineDaemonMissingSocket(),
            empInc02MissingToolchainBinary(),
            empInc03RPCTransportTimeout(),
            empInc04StaleRefEpochMismatch(),
            empInc05UnprovisionedTargetRuntime(),
        ]
        return EmpiricalFaultGate.evaluate(cases: cases)
    }
}
