import FaberConformance
import FaberProtocol
import FaberRust
import Foundation

/// 3-state verdict emitted by the Behavioral Parity & Fault-Injection harness (`T2-1`).
public enum BehavioralParityVerdict: String, Codable, Equatable, Hashable, Sendable {
    case pass
    case fail
    case inconclusive
}

public enum BehavioralParitySourceClass: String, Codable, Equatable, Hashable, Sendable {
    case requestedEcho = "requested_echo"
    case actionAck = "action_ack"
    case postureLookup = "posture_lookup"
    case captureOnly = "capture_only"
    case accessibilityDOM = "accessibility_dom"
    case appStateProbe = "app_state_probe"
    case durableReadback = "durable_readback"
    case measuredVisual = "measured_visual"

    public var t2Code: UInt64 {
        switch self {
        case .requestedEcho: 0
        case .actionAck: 1
        case .postureLookup: 2
        case .captureOnly: 3
        case .accessibilityDOM: 4
        case .appStateProbe: 5
        case .durableReadback: 6
        case .measuredVisual: 7
        }
    }
}

public enum BehavioralParityAssertionKind: String, Codable, Equatable, Hashable, Sendable {
    case behavioralOutcome = "behavioral_outcome"
    case persistenceState = "persistence_state"
    case visualLayout = "visual_layout"

    public var t2Code: UInt64 {
        switch self {
        case .behavioralOutcome: 0
        case .persistenceState: 1
        case .visualLayout: 2
        }
    }
}

public enum BehavioralParityObsStatus: String, Codable, Equatable, Hashable, Sendable {
    case pass
    case fail
    case inconclusive
    case missing
    case expired
    case infraFault = "infra_fault"
    case cancelled

    public var t2Code: UInt64 {
        switch self {
        case .pass: 0
        case .fail: 1
        case .inconclusive: 2
        case .missing: 3
        case .expired: 4
        case .infraFault: 5
        case .cancelled: 6
        }
    }
}

public struct BehavioralParityRetrySpec: Codable, Equatable, Sendable {
    public let attemptCount: UInt64
    public let mandatoryAssertions: UInt64
    public let hasPass: Bool
    public let hasFail: Bool
    public let hasInconclusive: Bool
    public let hasCancelled: Bool
    public let hasInfra: Bool
    public let quarantineSigned: Bool
}

public struct BehavioralParityObservation: Codable, Equatable, Sendable {
    public let identityMatch: Bool
    public let buildMatch: Bool
    public let seq: UInt64
    public let actionFence: UInt64
    public let payloadValid: Bool
    public let receiptValid: Bool
    public let clockValid: Bool
    public let expiresAt: UInt64
    public let sourceClass: BehavioralParitySourceClass
    public let observedValue: String?
    public let requestedPosture: String?
    public let observedLayout: String?
    public let untrustedPostureEcho: String?
    public let primaryStatus: BehavioralParityObsStatus
    public let independentSourceClass: BehavioralParitySourceClass
    public let independentStatus: BehavioralParityObsStatus
    public let independentValue: String?
    public let retry: BehavioralParityRetrySpec?

    public init(
        identityMatch: Bool,
        buildMatch: Bool,
        seq: UInt64,
        actionFence: UInt64,
        payloadValid: Bool,
        receiptValid: Bool,
        clockValid: Bool,
        expiresAt: UInt64,
        sourceClass: BehavioralParitySourceClass,
        observedValue: String? = nil,
        requestedPosture: String? = nil,
        observedLayout: String? = nil,
        untrustedPostureEcho: String? = nil,
        primaryStatus: BehavioralParityObsStatus,
        independentSourceClass: BehavioralParitySourceClass,
        independentStatus: BehavioralParityObsStatus,
        independentValue: String? = nil,
        retry: BehavioralParityRetrySpec? = nil
    ) {
        self.identityMatch = identityMatch
        self.buildMatch = buildMatch
        self.seq = seq
        self.actionFence = actionFence
        self.payloadValid = payloadValid
        self.receiptValid = receiptValid
        self.clockValid = clockValid
        self.expiresAt = expiresAt
        self.sourceClass = sourceClass
        self.observedValue = observedValue
        self.requestedPosture = requestedPosture
        self.observedLayout = observedLayout
        self.untrustedPostureEcho = untrustedPostureEcho
        self.primaryStatus = primaryStatus
        self.independentSourceClass = independentSourceClass
        self.independentStatus = independentStatus
        self.independentValue = independentValue
        self.retry = retry
    }
}

public struct BehavioralParityStep: Codable, Equatable, Sendable {
    public let action: String
    public let target: String
    public let value: String?
    public let description: String
}

public struct PilotJourneyDefinition: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let contractId: String
    public let secondaryContractIds: [String]
    public let assertionKind: BehavioralParityAssertionKind
    public let requiredSourceClass: BehavioralParitySourceClass
    public let expectedValue: String
    public let platforms: [LivePlatform]
    public let steps: [BehavioralParityStep]
    public let nativeProbes: [String: String]
    public let baselineObservations: [String: BehavioralParityObservation]
}

public struct PilotJourneysFixtureFile: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let description: String
    public let buildId: String
    public let evaluationNowTs: UInt64
    public let journeys: [PilotJourneyDefinition]
}

public struct FaultInjectionFixtureDefinition: Codable, Equatable, Sendable {
    public let id: String
    public let journeyId: String
    public let contractId: String
    public let platform: LivePlatform
    public let faultClass: String
    public let faultDescription: String
    public let expectedVerdict: BehavioralParityVerdict
    public let expectedValue: String
    public let assertionKind: BehavioralParityAssertionKind
    public let observation: BehavioralParityObservation
}

public struct FaultInjectionFixtureFile: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let description: String
    public let buildId: String
    public let evaluationNowTs: UInt64
    public let fixtures: [FaultInjectionFixtureDefinition]
}

public struct BehavioralParityEvalTrace: Codable, Equatable, Sendable {
    public let primaryAcceptCode: UInt64
    public let independentAcceptCode: UInt64
    public let freshnessCode: UInt64
    public let reconcileCode: UInt64
    public let retryVerdictCode: UInt64?
    public let untrustedPostureEchoRejected: Bool?
    public let liveFlowLayoutCheckPassed: Bool?
    public let observerDisagreement: Bool
    public let reason: String
}

public struct BehavioralParityJourneyResult: Codable, Equatable, Sendable {
    public let operationId: String
    public let journeyId: String
    public let title: String
    public let contractId: String
    public let secondaryContractIds: [String]
    public let platform: LivePlatform
    public let stepCount: Int
    public let nativeProbe: String
    public let actualVerdict: BehavioralParityVerdict
    public let ok: Bool
    public let trace: BehavioralParityEvalTrace
}

public struct BehavioralParityFaultResult: Codable, Equatable, Sendable {
    public let operationId: String
    public let fixtureId: String
    public let journeyId: String
    public let contractId: String
    public let platform: LivePlatform
    public let faultClass: String
    public let expectedVerdict: BehavioralParityVerdict
    public let actualVerdict: BehavioralParityVerdict
    public let exactMatch: Bool
    public let falseGreen: Bool
    public let misclassifiedInfra: Bool
    public let trace: BehavioralParityEvalTrace
}

public struct BehavioralParityCoverageSummary: Codable, Equatable, Sendable {
    public let requiredUniverseCount: UInt64
    public let passedCount: UInt64
    public let failedCount: UInt64
    public let gapCount: UInt64
    public let deviationCount: UInt64
    public let unsupportedCount: UInt64
    public let partitionValid: Bool
    public let strictParityPass: Bool
    public let xpl003BaselineAligned: Bool
}

public struct BehavioralParityReport: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let mode: String
    public let verifiedForProduction: Bool
    public let ok: Bool
    public let buildId: String
    public let crosswalkVerified: Bool
    public let missingContracts: [String]
    public let pilotJourneyCount: Int
    public let pilotPassedCount: Int
    public let pilotTotalRuns: Int
    public let faultTotalCount: Int
    public let appFaultFailCount: Int
    public let appFaultTotal: Int
    public let infraFaultInconclusiveCount: Int
    public let infraFaultTotal: Int
    public let exactClassificationCount: Int
    public let falseGreenCount: Int
    public let misclassifiedInfraCount: Int
    public let coveragePartition: BehavioralParityCoverageSummary
    public let pilotResults: [BehavioralParityJourneyResult]
    public let faultResults: [BehavioralParityFaultResult]
}

public struct RealContractObservationRecord: Codable, Equatable, Sendable {
    public let contractId: String
    public let platform: LivePlatform
    public let expectedValue: String
    public let assertionKind: BehavioralParityAssertionKind
    public let observation: BehavioralParityObservation
    public let beforeValue: String?
    public let afterValue: String?
    public let transitionKind: String?
    public let transitionSteps: Int

    public init(
        contractId: String,
        platform: LivePlatform,
        expectedValue: String,
        assertionKind: BehavioralParityAssertionKind = .behavioralOutcome,
        observation: BehavioralParityObservation,
        beforeValue: String? = nil,
        afterValue: String? = nil,
        transitionKind: String? = nil,
        transitionSteps: Int = 0
    ) {
        self.contractId = contractId
        self.platform = platform
        self.expectedValue = expectedValue
        self.assertionKind = assertionKind
        self.observation = observation
        self.beforeValue = beforeValue
        self.afterValue = afterValue
        self.transitionKind = transitionKind
        self.transitionSteps = transitionSteps
    }

    public var hasStateTransition: Bool {
        if let beforeValue, let afterValue, beforeValue != afterValue {
            return true
        }
        return transitionSteps >= 2
    }
}

public struct RealContractEvaluationEntry: Codable, Equatable, Sendable {
    public let contractId: String
    public let title: String
    public let platform: LivePlatform
    public let oracleVerification: String
    public let sharedInvariants: [String]
    public let oracleClassMatched: Bool
    public let hasStateTransition: Bool
    public let invariantMatched: Bool
    public let verdict: BehavioralParityVerdict
    public let trace: BehavioralParityEvalTrace
}

public struct RealContractEvaluationReport: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let mode: String
    public let coverageStatus: String
    public let verifiedForProduction: Bool
    public let requiredContractCount: Int
    public let coveredContractCount: Int
    public let evaluatedCount: Int
    public let passedCount: Int
    public let failedCount: Int
    public let inconclusiveCount: Int
    public let platformsCovered: [String]
    public let missingRequirements: [String]
    public let unknownContractIds: [String]
    public let entries: [RealContractEvaluationEntry]
}

public enum BehavioralParityHarness {
    public enum HarnessError: Error, LocalizedError, Equatable {
        case repositoryRootNotFound
        case fixtureMissing(String)
        case invalidSchema(String)

        public var errorDescription: String? {
            switch self {
            case .repositoryRootNotFound:
                "Could not locate conformance/fixtures/behavioral_parity and guidelines/crosswalk.yaml."
            case .fixtureMissing(let path):
                "Missing behavioral parity fixture file at '\(path)'."
            case .invalidSchema(let msg):
                "Invalid behavioral parity fixture schema: \(msg)"
            }
        }
    }

    public static func defaultRepositoryRoot() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let envRoot = ProcessInfo.processInfo.environment["FABER_REPO_ROOT"], !envRoot.isEmpty {
            candidates.append(URL(fileURLWithPath: envRoot, isDirectory: true))
        }
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true))
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(sourceRoot)

        for candidate in candidates {
            let probe = candidate.appendingPathComponent("conformance/fixtures/behavioral_parity/pilot_journeys.json")
            if fm.fileExists(atPath: probe.path) {
                return candidate
            }
        }
        return nil
    }

    public static func loadCrosswalkContractIDs(at crosswalkURL: URL) throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: crosswalkURL.path) else {
            throw HarnessError.fixtureMissing(crosswalkURL.path)
        }
        let text = try String(contentsOf: crosswalkURL, encoding: .utf8)
        var inSection = false
        var ids: Set<String> = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.hasPrefix("behavioral_contracts:") {
                inSection = true
                continue
            }
            if !inSection { continue }
            if !line.isEmpty && !line.hasPrefix(" ") && !line.hasPrefix("#") && !line.hasPrefix("-") {
                break
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- id:") {
                let value = trimmed.dropFirst("- id:".count)
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if !value.isEmpty {
                    ids.insert(value)
                }
            }
        }
        return ids
    }

    public static func runDefault() throws -> BehavioralParityReport {
        guard let root = defaultRepositoryRoot() else {
            throw HarnessError.repositoryRootNotFound
        }
        return try run(repositoryRoot: root)
    }

    public static func run(repositoryRoot: URL) throws -> BehavioralParityReport {
        let fixturesDir = repositoryRoot.appendingPathComponent("conformance/fixtures/behavioral_parity", isDirectory: true)
        let journeysURL = fixturesDir.appendingPathComponent("pilot_journeys.json")
        let faultsURL = fixturesDir.appendingPathComponent("fault_injection_fixtures.json")
        let crosswalkURL = repositoryRoot.appendingPathComponent("guidelines/crosswalk.yaml")

        guard FileManager.default.fileExists(atPath: journeysURL.path) else {
            throw HarnessError.fixtureMissing(journeysURL.path)
        }
        guard FileManager.default.fileExists(atPath: faultsURL.path) else {
            throw HarnessError.fixtureMissing(faultsURL.path)
        }

        let decoder = JSONDecoder()
        let journeysFile = try decoder.decode(PilotJourneysFixtureFile.self, from: Data(contentsOf: journeysURL))
        let faultsFile = try decoder.decode(FaultInjectionFixtureFile.self, from: Data(contentsOf: faultsURL))
        guard journeysFile.schemaVersion == 1, faultsFile.schemaVersion == 1 else {
            throw HarnessError.invalidSchema("Expected schemaVersion == 1.")
        }

        let contractIDs = try loadCrosswalkContractIDs(at: crosswalkURL)
        var referencedContracts: Set<String> = []
        for j in journeysFile.journeys {
            referencedContracts.insert(j.contractId)
            referencedContracts.formUnion(j.secondaryContractIds)
        }
        for f in faultsFile.fixtures {
            referencedContracts.insert(f.contractId)
        }
        let missingContracts = referencedContracts.subtracting(contractIDs).sorted()
        let crosswalkVerified = !contractIDs.isEmpty && missingContracts.isEmpty

        let pilotResults = evaluatePilotJourneys(journeysFile)
        let faultResults = evaluateFaultFixtures(faultsFile)

        let pilotPassed = pilotResults.filter(\.ok).count
        let appFaults = faultResults.filter { $0.faultClass == "app_bug" }
        let infraFaults = faultResults.filter { $0.faultClass == "infra_fault" }
        let appFailCount = appFaults.filter { $0.actualVerdict == .fail }.count
        let infraInconclusiveCount = infraFaults.filter { $0.actualVerdict == .inconclusive }.count
        let exactCount = faultResults.filter(\.exactMatch).count
        let falseGreens = faultResults.filter(\.falseGreen).count
        let misclassifiedInfra = faultResults.filter(\.misclassifiedInfra).count

        let rCount = UInt64(faultResults.count)
        let pFaultCount = UInt64(faultResults.filter { $0.actualVerdict == .pass }.count)
        let fFaultCount = UInt64(faultResults.filter { $0.actualVerdict == .fail }.count)
        let gFaultCount = UInt64(faultResults.filter { $0.actualVerdict == .inconclusive }.count)

        let partitionValid = faber_t2_coverage_eval_v1(
            FaberT2CoverageInput(
                op: 1,
                a0: rCount, a1: pFaultCount, a2: fFaultCount, a3: gFaultCount,
                a4: 0, a5: 0, a6: 0, a7: 0
            )
        ) == 1
        let strictFaultPass = faber_t2_coverage_eval_v1(
            FaberT2CoverageInput(
                op: 2,
                a0: rCount, a1: pFaultCount, a2: fFaultCount, a3: gFaultCount,
                a4: 0, a5: 0, a6: 0, a7: 0
            )
        ) == 1
        let xpl003BaselineAligned = faber_t2_coverage_eval_v1(
            FaberT2CoverageInput(
                op: 5,
                a0: 1, a1: 1,
                a2: UInt64(pilotResults.count),
                a3: UInt64(pilotPassed),
                a4: 1, a5: 0, a6: 0, a7: 0
            )
        ) == 1

        let coverage = BehavioralParityCoverageSummary(
            requiredUniverseCount: rCount,
            passedCount: pFaultCount,
            failedCount: fFaultCount,
            gapCount: gFaultCount,
            deviationCount: 0,
            unsupportedCount: 0,
            partitionValid: partitionValid,
            strictParityPass: strictFaultPass,
            xpl003BaselineAligned: xpl003BaselineAligned
        )

        let ok = crosswalkVerified
            && journeysFile.journeys.count == 5
            && pilotResults.count == 10
            && pilotPassed == 10
            && faultsFile.fixtures.count == 10
            && appFaults.count == 5
            && infraFaults.count == 5
            && appFailCount == 5
            && infraInconclusiveCount == 5
            && exactCount == 10
            && falseGreens == 0
            && misclassifiedInfra == 0
            && partitionValid
            && !strictFaultPass
            && xpl003BaselineAligned

        return BehavioralParityReport(
            schemaVersion: 1,
            mode: "SYNTHETIC_FIXTURE_ONLY",
            verifiedForProduction: false,
            ok: ok,
            buildId: journeysFile.buildId,
            crosswalkVerified: crosswalkVerified,
            missingContracts: missingContracts,
            pilotJourneyCount: journeysFile.journeys.count,
            pilotPassedCount: pilotPassed,
            pilotTotalRuns: pilotResults.count,
            faultTotalCount: faultResults.count,
            appFaultFailCount: appFailCount,
            appFaultTotal: appFaults.count,
            infraFaultInconclusiveCount: infraInconclusiveCount,
            infraFaultTotal: infraFaults.count,
            exactClassificationCount: exactCount,
            falseGreenCount: falseGreens,
            misclassifiedInfraCount: misclassifiedInfra,
            coveragePartition: coverage,
            pilotResults: pilotResults,
            faultResults: faultResults
        )
    }

    public static func evaluatePilotJourneys(_ file: PilotJourneysFixtureFile) -> [BehavioralParityJourneyResult] {
        var results: [BehavioralParityJourneyResult] = []
        for journey in file.journeys {
            for platform in journey.platforms {
                let opId = "bp-pilot-\(journey.id)-\(platform.rawValue)"
                guard let obs = journey.baselineObservations[platform.rawValue] else {
                    results.append(BehavioralParityJourneyResult(
                        operationId: opId,
                        journeyId: journey.id,
                        title: journey.title,
                        contractId: journey.contractId,
                        secondaryContractIds: journey.secondaryContractIds,
                        platform: platform,
                        stepCount: journey.steps.count,
                        nativeProbe: journey.nativeProbes[platform.rawValue] ?? "missing",
                        actualVerdict: .inconclusive,
                        ok: false,
                        trace: BehavioralParityEvalTrace(
                            primaryAcceptCode: 0,
                            independentAcceptCode: 0,
                            freshnessCode: 0,
                            reconcileCode: 2,
                            retryVerdictCode: nil,
                            untrustedPostureEchoRejected: nil,
                            liveFlowLayoutCheckPassed: nil,
                            observerDisagreement: false,
                            reason: "Missing baseline observation for platform '\(platform.rawValue)'."
                        )
                    ))
                    continue
                }
                let (verdict, trace) = evaluateObservation(
                    obs,
                    platform: platform,
                    assertionKind: journey.assertionKind,
                    expectedValue: journey.expectedValue,
                    nowTs: file.evaluationNowTs
                )
                results.append(BehavioralParityJourneyResult(
                    operationId: opId,
                    journeyId: journey.id,
                    title: journey.title,
                    contractId: journey.contractId,
                    secondaryContractIds: journey.secondaryContractIds,
                    platform: platform,
                    stepCount: journey.steps.count,
                    nativeProbe: journey.nativeProbes[platform.rawValue] ?? "unspecified",
                    actualVerdict: verdict,
                    ok: verdict == .pass,
                    trace: trace
                ))
            }
        }
        return results
    }

    public static func evaluateFaultFixtures(_ file: FaultInjectionFixtureFile) -> [BehavioralParityFaultResult] {
        file.fixtures.map { fixture in
            let opId = "bp-fault-\(fixture.id.lowercased())-\(fixture.platform.rawValue)"
            let (actual, trace) = evaluateObservation(
                fixture.observation,
                platform: fixture.platform,
                assertionKind: fixture.assertionKind,
                expectedValue: fixture.expectedValue,
                nowTs: file.evaluationNowTs
            )
            let isInfra = fixture.faultClass == "infra_fault"
            let exact = actual == fixture.expectedVerdict
            let falseGreen = actual == .pass
            let misclassifiedInfra = isInfra && actual != .inconclusive
            return BehavioralParityFaultResult(
                operationId: opId,
                fixtureId: fixture.id,
                journeyId: fixture.journeyId,
                contractId: fixture.contractId,
                platform: fixture.platform,
                faultClass: fixture.faultClass,
                expectedVerdict: fixture.expectedVerdict,
                actualVerdict: actual,
                exactMatch: exact,
                falseGreen: falseGreen,
                misclassifiedInfra: misclassifiedInfra,
                trace: trace
            )
        }
    }

    /// Evaluates one observation strictly through the proved Rust T2-1 kernel (`faber_t2_evidence_eval_v1`)
    /// plus `LiveFlowRunner.evaluateFlowAssertion` for posture/layout checks.
    public static func evaluateObservation(
        _ obs: BehavioralParityObservation,
        platform: LivePlatform,
        assertionKind: BehavioralParityAssertionKind,
        expectedValue: String,
        nowTs: UInt64
    ) -> (BehavioralParityVerdict, BehavioralParityEvalTrace) {
        let primaryAccept = faber_t2_evidence_eval_v1(
            FaberT2EvidenceInput(
                op: 0,
                a0: obs.identityMatch ? 1 : 0,
                a1: obs.seq > obs.actionFence ? 1 : 0,
                a2: obs.payloadValid ? 1 : 0,
                a3: obs.buildMatch ? 1 : 0,
                a4: obs.sourceClass.t2Code,
                a5: assertionKind.t2Code,
                a6: 0, a7: 0
            )
        )
        let independentAccept = faber_t2_evidence_eval_v1(
            FaberT2EvidenceInput(
                op: 0,
                a0: obs.identityMatch ? 1 : 0,
                a1: obs.seq > obs.actionFence ? 1 : 0,
                a2: obs.payloadValid ? 1 : 0,
                a3: obs.buildMatch ? 1 : 0,
                a4: obs.independentSourceClass.t2Code,
                a5: assertionKind.t2Code,
                a6: 0, a7: 0
            )
        )
        let freshness = faber_t2_evidence_eval_v1(
            FaberT2EvidenceInput(
                op: 1,
                a0: obs.receiptValid ? 1 : 0,
                a1: nowTs,
                a2: obs.expiresAt,
                a3: obs.clockValid ? 1 : 0,
                a4: 0, a5: 0, a6: 0, a7: 0
            )
        )

        var postureEchoRejected: Bool?
        if obs.untrustedPostureEcho != nil {
            let echoCode = faber_t2_evidence_eval_v1(
                FaberT2EvidenceInput(
                    op: 0,
                    a0: obs.identityMatch ? 1 : 0,
                    a1: obs.seq > obs.actionFence ? 1 : 0,
                    a2: obs.payloadValid ? 1 : 0,
                    a3: obs.buildMatch ? 1 : 0,
                    a4: BehavioralParitySourceClass.postureLookup.t2Code,
                    a5: assertionKind.t2Code,
                    a6: 0, a7: 0
                )
            )
            postureEchoRejected = (echoCode == 4)
        }

        var liveFlowLayoutPassed: Bool?
        if let requested = obs.requestedPosture {
            let posture = DevicePosture(rawValue: requested)
            let session = LiveSession(
                sessionId: "bp-eval-\(platform.rawValue)",
                platform: platform,
                device: platform == .macos ? "macos-vm" : "android-avd",
                posture: posture,
                host: "local",
                status: "running",
                startedAt: "2026-12-23T00:00:00Z",
                metadata: [:]
            )
            var facts: [String: String] = [:]
            if let observedLayout = obs.observedLayout {
                facts["observedLayout"] = observedLayout
            }
            let ctx = FlowAssertionContext(
                platform: platform,
                fromRoute: "list",
                toRoute: "list",
                actionKind: .posture,
                session: session,
                theme: nil,
                screenshotPath: "/dev/null",
                captureBytes: 0,
                facts: facts
            )
            liveFlowLayoutPassed = LiveFlowRunner.evaluateFlowAssertion("layout == two-pane", context: ctx).passed
        }

        var effectivePrimary = obs.primaryStatus.t2Code
        if obs.primaryStatus == .pass, obs.observedValue != expectedValue {
            effectivePrimary = BehavioralParityObsStatus.fail.t2Code
        }
        var effectiveIndependent = obs.independentStatus.t2Code
        if obs.independentStatus == .pass, obs.independentValue != expectedValue {
            effectiveIndependent = BehavioralParityObsStatus.fail.t2Code
        }

        let observerDisagreement = effectivePrimary != effectiveIndependent
            && (effectivePrimary == 0 || effectivePrimary == 1)
            && (effectiveIndependent == 0 || effectiveIndependent == 1)

        let reconcile = faber_t2_evidence_eval_v1(
            FaberT2EvidenceInput(
                op: 4,
                a0: effectivePrimary,
                a1: effectiveIndependent,
                a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
            )
        )

        var retryCode: UInt64?
        if let retry = obs.retry {
            retryCode = faber_t2_evidence_eval_v1(
                FaberT2EvidenceInput(
                    op: 5,
                    a0: retry.attemptCount,
                    a1: retry.mandatoryAssertions,
                    a2: retry.hasPass ? 1 : 0,
                    a3: retry.hasFail ? 1 : 0,
                    a4: retry.hasInconclusive ? 1 : 0,
                    a5: retry.hasCancelled ? 1 : 0,
                    a6: retry.hasInfra ? 1 : 0,
                    a7: retry.quarantineSigned ? 1 : 0
                )
            )
        }

        // Strict T2-1 admissibility and freshness gate: fail closed to INCONCLUSIVE.
        if primaryAccept != 5 || independentAccept != 5 {
            return (
                .inconclusive,
                BehavioralParityEvalTrace(
                    primaryAcceptCode: primaryAccept,
                    independentAcceptCode: independentAccept,
                    freshnessCode: freshness,
                    reconcileCode: reconcile,
                    retryVerdictCode: retryCode,
                    untrustedPostureEchoRejected: postureEchoRejected,
                    liveFlowLayoutCheckPassed: liveFlowLayoutPassed,
                    observerDisagreement: observerDisagreement,
                    reason: "Evidence rejected by T2-1 evidence_accept (primary=\(primaryAccept), independent=\(independentAccept))."
                )
            )
        }

        if freshness != 3 {
            return (
                .inconclusive,
                BehavioralParityEvalTrace(
                    primaryAcceptCode: primaryAccept,
                    independentAcceptCode: independentAccept,
                    freshnessCode: freshness,
                    reconcileCode: reconcile,
                    retryVerdictCode: retryCode,
                    untrustedPostureEchoRejected: postureEchoRejected,
                    liveFlowLayoutCheckPassed: liveFlowLayoutPassed,
                    observerDisagreement: observerDisagreement,
                    reason: "Evidence freshness rejected by T2-1 evidence_freshness (code=\(freshness))."
                )
            )
        }

        var combinedVerdictCode = reconcile
        if let retryCode {
            combinedVerdictCode = faber_t2_evidence_eval_v1(
                FaberT2EvidenceInput(
                    op: 2,
                    a0: combinedVerdictCode,
                    a1: retryCode,
                    a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
                )
            )
        }

        // Combine observed layout check via Kleene K3 conjunction when requestedPosture is present.
        if let liveFlowLayoutPassed, !observerDisagreement, reconcile != 2 {
            let layoutCode: UInt64 = liveFlowLayoutPassed ? 0 : 1
            combinedVerdictCode = faber_t2_evidence_eval_v1(
                FaberT2EvidenceInput(
                    op: 3,
                    a0: combinedVerdictCode,
                    a1: layoutCode,
                    a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
                )
            )
        }

        let verdict: BehavioralParityVerdict
        let reason: String
        switch combinedVerdictCode {
        case 0:
            verdict = .pass
            reason = "Admissible, fresh, independent observers agree on expected outcome."
        case 1:
            verdict = .fail
            reason = "Admissible, fresh, independent observers agree on product failure."
        default:
            verdict = .inconclusive
            if observerDisagreement {
                reason = "Observer disagreement detected; T2-1 observer_reconcile yields inconclusive."
            } else if let retryCode, retryCode != 0 && retryCode != 1 {
                reason = "Retry sequence incomplete/mixed/cancelled (code=\(retryCode)); T2-1 yields inconclusive."
            } else {
                reason = "Infrastructure or non-final observer status (reconcile=\(reconcile)); T2-1 yields inconclusive."
            }
        }

        return (
            verdict,
            BehavioralParityEvalTrace(
                primaryAcceptCode: primaryAccept,
                independentAcceptCode: independentAccept,
                freshnessCode: freshness,
                reconcileCode: reconcile,
                retryVerdictCode: retryCode,
                untrustedPostureEchoRejected: postureEchoRejected,
                liveFlowLayoutCheckPassed: liveFlowLayoutPassed,
                observerDisagreement: observerDisagreement,
                reason: reason
            )
        )
    }

    private static func matchesContractOracle(
        oracleVerification: String,
        sourceClass: BehavioralParitySourceClass,
        independentSourceClass: BehavioralParitySourceClass
    ) -> Bool {
        switch oracleVerification.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "accessibility_dom":
            return sourceClass == .accessibilityDOM || independentSourceClass == .accessibilityDOM
        case "durable_readback":
            return sourceClass == .durableReadback || independentSourceClass == .durableReadback
        case "app_state_probe":
            let ok: Set<BehavioralParitySourceClass> = [.appStateProbe, .durableReadback]
            return ok.contains(sourceClass) || ok.contains(independentSourceClass)
        case "measured_visual":
            return sourceClass == .measuredVisual || independentSourceClass == .measuredVisual
        default:
            return false
        }
    }

    private static func matchesContractInvariant(_ record: RealContractObservationRecord) -> (ok: Bool, reason: String) {
        let kind = (record.transitionKind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let before = (record.beforeValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let after = (record.afterValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch record.contractId {
        case "selection-preservation":
            let allowedKinds: Set<String> = ["filter", "sort", "update", "reorder", "live_update"]
            guard allowedKinds.contains(kind), !before.isEmpty, !before.hasSuffix(":none"), !after.isEmpty, before == after else {
                return (false, "selection-preservation requires a non-empty selection surviving a filter/sort/update/reorder transition (beforeValue == afterValue != none).")
            }
            return (true, "")
        case "reopening-persisted-state":
            let allowedKinds: Set<String> = ["reopen", "relaunch", "restart"]
            guard allowedKinds.contains(kind), !before.isEmpty, before == after, record.observation.sourceClass == .durableReadback || record.observation.independentSourceClass == .durableReadback else {
                return (false, "reopening-persisted-state requires matching durable readback across a reopen/relaunch/restart transition.")
            }
            return (true, "")
        case "destructive-action-cancellation":
            let allowedKinds: Set<String> = ["cancel", "dismiss", "escape"]
            guard allowedKinds.contains(kind), !before.isEmpty, before == after else {
                return (false, "destructive-action-cancellation requires beforeValue == afterValue across a cancel/dismiss/escape transition.")
            }
            return (true, "")
        case "undo-and-redo":
            guard ["undo_redo", "edit_undo_redo"].contains(kind), !before.isEmpty, before == after else {
                return (false, "undo-and-redo requires matching content digest across an undo_redo transition.")
            }
            return (true, "")
        case "back-navigation-restores-context":
            guard ["back", "pop"].contains(kind), !before.isEmpty, before == after else {
                return (false, "back-navigation-restores-context requires restored prior context across a back/pop transition.")
            }
            return (true, "")
        case "draft-preservation":
            guard ["switch_route", "navigate_return", "ime_compose"].contains(kind), !before.isEmpty, before == after else {
                return (false, "draft-preservation requires unchanged draft text across switch_route/navigate_return/ime_compose.")
            }
            return (true, "")
        default:
            if !kind.isEmpty && record.hasStateTransition {
                return (true, "")
            }
            if record.hasStateTransition {
                return (true, "")
            }
            return (false, "Observation lacks a verified contract transition.")
        }
    }

    /// Evaluates real-app journey observations (from live `inspect`/`act` or native audit transcripts)
    /// against parsed `guidelines/crosswalk.yaml` `BehavioralContract` invariants.
    /// Requires oracle-class match, contract-specific invariant transition, distinct >= 2 platforms per contract,
    /// and (when `requireAllContracts == true`) full coverage of all crosswalk contracts.
    public static func evaluateRealContractObservations(
        contracts: [BehavioralContract],
        observations: [RealContractObservationRecord],
        nowTs: UInt64,
        requireAllContracts: Bool = false
    ) -> RealContractEvaluationReport {
        let byID = Dictionary(uniqueKeysWithValues: contracts.map { ($0.id, $0) })
        var entries: [RealContractEvaluationEntry] = []
        var unknownIDs: Set<String> = []
        var missingRequirements: Set<String> = []
        var platformsCovered: Set<String> = []
        var platformsByContract: [String: Set<String>] = [:]
        var distinctSeqByContractPlatform: [String: Set<String>] = [:]
        var passed = 0
        var failed = 0
        var inconclusive = 0

        for record in observations {
            platformsCovered.insert(record.platform.rawValue)
            guard let contract = byID[record.contractId] else {
                unknownIDs.insert(record.contractId)
                missingRequirements.insert("UNKNOWN_CONTRACT")
                inconclusive += 1
                entries.append(RealContractEvaluationEntry(
                    contractId: record.contractId,
                    title: record.contractId,
                    platform: record.platform,
                    oracleVerification: "unknown",
                    sharedInvariants: [],
                    oracleClassMatched: false,
                    hasStateTransition: record.hasStateTransition,
                    invariantMatched: false,
                    verdict: .inconclusive,
                    trace: BehavioralParityEvalTrace(
                        primaryAcceptCode: 0,
                        independentAcceptCode: 0,
                        freshnessCode: 0,
                        reconcileCode: 2,
                        retryVerdictCode: nil,
                        untrustedPostureEchoRejected: nil,
                        liveFlowLayoutCheckPassed: nil,
                        observerDisagreement: false,
                        reason: "Contract '\(record.contractId)' is not defined in guidelines/crosswalk.yaml."
                    )
                ))
                continue
            }

            let oracleMatched = matchesContractOracle(
                oracleVerification: contract.oracleVerification,
                sourceClass: record.observation.sourceClass,
                independentSourceClass: record.observation.independentSourceClass
            )
            let invCheck = matchesContractInvariant(record)
            let transitioned = record.hasStateTransition || invCheck.ok

            // Detect duplicated observation payloads across platforms (same seq+actionFence+value cannot impersonate distinct captures)
            let dupKey = "\(record.contractId)|\(record.observation.seq)|\(record.observation.actionFence)|\(record.observation.observedValue ?? "")"
            let seenPlats = distinctSeqByContractPlatform[dupKey, default: []]
            let isDuplicatedAcrossPlatforms = !seenPlats.isEmpty && !seenPlats.contains(record.platform.rawValue)
            distinctSeqByContractPlatform[dupKey, default: []].insert(record.platform.rawValue)

            var (verdict, trace) = evaluateObservation(
                record.observation,
                platform: record.platform,
                assertionKind: record.assertionKind,
                expectedValue: record.expectedValue,
                nowTs: nowTs
            )

            if isDuplicatedAcrossPlatforms {
                verdict = .inconclusive
                missingRequirements.insert("DUPLICATED_OBSERVATION")
                trace = BehavioralParityEvalTrace(
                    primaryAcceptCode: trace.primaryAcceptCode,
                    independentAcceptCode: trace.independentAcceptCode,
                    freshnessCode: trace.freshnessCode,
                    reconcileCode: trace.reconcileCode,
                    retryVerdictCode: trace.retryVerdictCode,
                    untrustedPostureEchoRejected: trace.untrustedPostureEchoRejected,
                    liveFlowLayoutCheckPassed: trace.liveFlowLayoutCheckPassed,
                    observerDisagreement: trace.observerDisagreement,
                    reason: "Duplicated observation (identical seq/actionFence/value) reused across platforms; supply distinct per-platform captures."
                )
            } else if !oracleMatched {
                verdict = .inconclusive
                missingRequirements.insert("ORACLE_CLASS_MISMATCH")
                trace = BehavioralParityEvalTrace(
                    primaryAcceptCode: trace.primaryAcceptCode,
                    independentAcceptCode: trace.independentAcceptCode,
                    freshnessCode: trace.freshnessCode,
                    reconcileCode: trace.reconcileCode,
                    retryVerdictCode: trace.retryVerdictCode,
                    untrustedPostureEchoRejected: trace.untrustedPostureEchoRejected,
                    liveFlowLayoutCheckPassed: trace.liveFlowLayoutCheckPassed,
                    observerDisagreement: trace.observerDisagreement,
                    reason: "Observation source classes (\(record.observation.sourceClass.rawValue), \(record.observation.independentSourceClass.rawValue)) do not satisfy contract oracle '\(contract.oracleVerification)'."
                )
            } else if !invCheck.ok {
                verdict = .inconclusive
                missingRequirements.insert("INVARIANT_EVIDENCE_MISSING")
                trace = BehavioralParityEvalTrace(
                    primaryAcceptCode: trace.primaryAcceptCode,
                    independentAcceptCode: trace.independentAcceptCode,
                    freshnessCode: trace.freshnessCode,
                    reconcileCode: trace.reconcileCode,
                    retryVerdictCode: trace.retryVerdictCode,
                    untrustedPostureEchoRejected: trace.untrustedPostureEchoRejected,
                    liveFlowLayoutCheckPassed: trace.liveFlowLayoutCheckPassed,
                    observerDisagreement: trace.observerDisagreement,
                    reason: invCheck.reason
                )
            }

            if verdict == .pass {
                platformsByContract[contract.id, default: []].insert(record.platform.rawValue)
            }

            switch verdict {
            case .pass: passed += 1
            case .fail: failed += 1
            case .inconclusive: inconclusive += 1
            }
            entries.append(RealContractEvaluationEntry(
                contractId: contract.id,
                title: contract.title,
                platform: record.platform,
                oracleVerification: contract.oracleVerification,
                sharedInvariants: contract.sharedInvariants,
                oracleClassMatched: oracleMatched,
                hasStateTransition: transitioned,
                invariantMatched: invCheck.ok,
                verdict: verdict,
                trace: trace
            ))
        }

        if observations.isEmpty {
            missingRequirements.insert("NO_OBSERVATIONS")
        }
        if platformsCovered.count < 2 {
            missingRequirements.insert("SINGLE_PLATFORM_ONLY")
        }
        let coveredContractIDs = Set(entries.map(\.contractId)).intersection(Set(byID.keys))
        for cid in coveredContractIDs where (platformsByContract[cid]?.count ?? 0) < 2 {
            missingRequirements.insert("SINGLE_PLATFORM_ONLY")
        }
        let coverageStatus: String
        if !contracts.isEmpty && coveredContractIDs.count == contracts.count {
            coverageStatus = "FULL"
        } else if !coveredContractIDs.isEmpty {
            coverageStatus = "PARTIAL"
        } else {
            coverageStatus = "UNVERIFIED"
        }
        if requireAllContracts && coverageStatus != "FULL" {
            missingRequirements.insert("PARTIAL_CONTRACT_COVERAGE")
        }

        let verified = !contracts.isEmpty
            && !observations.isEmpty
            && unknownIDs.isEmpty
            && missingRequirements.isEmpty
            && platformsCovered.count >= 2
            && failed == 0
            && inconclusive == 0
            && passed == observations.count

        return RealContractEvaluationReport(
            schemaVersion: 1,
            mode: "REAL_OBSERVATION",
            coverageStatus: coverageStatus,
            verifiedForProduction: verified,
            requiredContractCount: contracts.count,
            coveredContractCount: coveredContractIDs.count,
            evaluatedCount: entries.count,
            passedCount: passed,
            failedCount: failed,
            inconclusiveCount: inconclusive,
            platformsCovered: platformsCovered.sorted(),
            missingRequirements: missingRequirements.sorted(),
            unknownContractIds: unknownIDs.sorted(),
            entries: entries
        )
    }

    public static func evaluateRealObservationsFile(
        at url: URL,
        contracts: [BehavioralContract],
        requireAllContracts: Bool = false
    ) throws -> RealContractEvaluationReport {
        struct Envelope: Decodable {
            let nowTs: UInt64
            let observations: [RealContractObservationRecord]
        }
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(Envelope.self, from: data)
        return evaluateRealContractObservations(
            contracts: contracts,
            observations: decoded.observations,
            nowTs: decoded.nowTs,
            requireAllContracts: requireAllContracts
        )
    }
}
