import FaberConformance
import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("Wave 2 — Behavioral Parity Honesty & Apple Native Audit Guards")
struct Wave2BehavioralParityTests {
    @Test("Synthetic pilot_journeys runs are explicitly labeled SYNTHETIC_FIXTURE_ONLY")
    func syntheticFixturesNeverImpersonateProductionProof() throws {
        let report = try BehavioralParityHarness.runDefault()
        #expect(report.mode == "SYNTHETIC_FIXTURE_ONLY")
        #expect(report.verifiedForProduction == false)
        #expect(report.crosswalkVerified)
    }

    @Test("Real observations evaluate against parsed GuidelinesRegistry behavioral contracts")
    func realObservationsEvaluateAgainstContracts() throws {
        let contracts = try GuidelinesRegistry().loadBehavioralContracts()
        #expect(contracts.count >= 10)

        let passingObs = BehavioralParityObservation(
            identityMatch: true,
            buildMatch: true,
            seq: 12,
            actionFence: 10,
            payloadValid: true,
            receiptValid: true,
            clockValid: true,
            expiresAt: 2000,
            sourceClass: .accessibilityDOM,
            observedValue: "selected:item-1",
            requestedPosture: nil,
            observedLayout: nil,
            untrustedPostureEcho: nil,
            primaryStatus: .pass,
            independentSourceClass: .appStateProbe,
            independentStatus: .pass,
            independentValue: "selected:item-1",
            retry: nil
        )

        let singleWebReport = BehavioralParityHarness.evaluateRealContractObservations(
            contracts: contracts,
            observations: [
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .web,
                    expectedValue: "selected:item-1",
                    observation: passingObs
                ),
            ],
            nowTs: 1000
        )
        // Single fabricated web observation without state transition MUST NOT certify production
        #expect(singleWebReport.mode == "REAL_OBSERVATION")
        #expect(singleWebReport.verifiedForProduction == false)
        #expect(singleWebReport.missingRequirements.contains("SINGLE_PLATFORM_ONLY"))
        #expect(singleWebReport.missingRequirements.contains("INVARIANT_EVIDENCE_MISSING"))

        // Oracle-class mismatch fails closed
        let wrongOracleObs = BehavioralParityObservation(
            identityMatch: true,
            buildMatch: true,
            seq: 12,
            actionFence: 10,
            payloadValid: true,
            receiptValid: true,
            clockValid: true,
            expiresAt: 2000,
            sourceClass: .appStateProbe,
            observedValue: "selected:item-1",
            primaryStatus: .pass,
            independentSourceClass: .appStateProbe,
            independentStatus: .pass,
            independentValue: "selected:item-1"
        )
        let mismatchReport = BehavioralParityHarness.evaluateRealContractObservations(
            contracts: contracts,
            observations: [
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .web,
                    expectedValue: "selected:item-1",
                    observation: wrongOracleObs,
                    beforeValue: "selected:none",
                    afterValue: "selected:item-1"
                ),
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .macos,
                    expectedValue: "selected:item-1",
                    observation: wrongOracleObs,
                    beforeValue: "selected:none",
                    afterValue: "selected:item-1"
                ),
            ],
            nowTs: 1000
        )
        #expect(mismatchReport.verifiedForProduction == false)
        #expect(mismatchReport.missingRequirements.contains("ORACLE_CLASS_MISMATCH"))

        // Duplicated seq/actionFence/value across platforms MUST NOT certify production
        let dupReport = BehavioralParityHarness.evaluateRealContractObservations(
            contracts: contracts,
            observations: [
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .web,
                    expectedValue: "selected:item-1",
                    observation: passingObs,
                    beforeValue: "selected:item-1",
                    afterValue: "selected:item-1",
                    transitionKind: "filter"
                ),
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .macos,
                    expectedValue: "selected:item-1",
                    observation: passingObs,
                    beforeValue: "selected:item-1",
                    afterValue: "selected:item-1",
                    transitionKind: "filter"
                ),
            ],
            nowTs: 1000
        )
        #expect(dupReport.verifiedForProduction == false)
        #expect(dupReport.missingRequirements.contains("DUPLICATED_OBSERVATION"))

        // Fabricated none -> item-1 transition fails selection-preservation invariant
        let noneToItemMac = BehavioralParityObservation(
            identityMatch: true, buildMatch: true, seq: 21, actionFence: 10,
            payloadValid: true, receiptValid: true, clockValid: true, expiresAt: 2000,
            sourceClass: .accessibilityDOM, observedValue: "selected:item-1",
            primaryStatus: .pass, independentSourceClass: .appStateProbe,
            independentStatus: .pass, independentValue: "selected:item-1"
        )
        let badInvReport = BehavioralParityHarness.evaluateRealContractObservations(
            contracts: contracts,
            observations: [
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .web,
                    expectedValue: "selected:item-1",
                    observation: passingObs,
                    beforeValue: "selected:none",
                    afterValue: "selected:item-1",
                    transitionKind: "filter"
                ),
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .macos,
                    expectedValue: "selected:item-1",
                    observation: noneToItemMac,
                    beforeValue: "selected:none",
                    afterValue: "selected:item-1",
                    transitionKind: "filter"
                ),
            ],
            nowTs: 1000
        )
        #expect(badInvReport.verifiedForProduction == false)
        #expect(badInvReport.missingRequirements.contains("INVARIANT_EVIDENCE_MISSING"))

        // Distinct multi-platform observations with real preservation transition certify scoped run (coverageStatus=PARTIAL)
        let verifiedReport = BehavioralParityHarness.evaluateRealContractObservations(
            contracts: contracts,
            observations: [
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .web,
                    expectedValue: "selected:item-1",
                    observation: passingObs,
                    beforeValue: "selected:item-1",
                    afterValue: "selected:item-1",
                    transitionKind: "filter"
                ),
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .macos,
                    expectedValue: "selected:item-1",
                    observation: noneToItemMac,
                    beforeValue: "selected:item-1",
                    afterValue: "selected:item-1",
                    transitionKind: "sort"
                ),
            ],
            nowTs: 1000
        )
        #expect(verifiedReport.mode == "REAL_OBSERVATION")
        #expect(verifiedReport.coverageStatus == "PARTIAL")
        #expect(verifiedReport.verifiedForProduction == true)
        #expect(verifiedReport.passedCount == 2)
        #expect(verifiedReport.missingRequirements.isEmpty)
        #expect(verifiedReport.platformsCovered == ["macos", "web"])
        #expect(!verifiedReport.entries[0].sharedInvariants.isEmpty)

        // Full certification mode rejects PARTIAL subset of 1/10 crosswalk contracts
        let strictFullReport = BehavioralParityHarness.evaluateRealContractObservations(
            contracts: contracts,
            observations: [
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .web,
                    expectedValue: "selected:item-1",
                    observation: passingObs,
                    beforeValue: "selected:item-1",
                    afterValue: "selected:item-1",
                    transitionKind: "filter"
                ),
                RealContractObservationRecord(
                    contractId: "selection-preservation",
                    platform: .macos,
                    expectedValue: "selected:item-1",
                    observation: noneToItemMac,
                    beforeValue: "selected:item-1",
                    afterValue: "selected:item-1",
                    transitionKind: "sort"
                ),
            ],
            nowTs: 1000,
            requireAllContracts: true
        )
        #expect(strictFullReport.verifiedForProduction == false)
        #expect(strictFullReport.missingRequirements.contains("PARTIAL_CONTRACT_COVERAGE"))

        // Unknown contract ID must fail closed
        let unknownReport = BehavioralParityHarness.evaluateRealContractObservations(
            contracts: contracts,
            observations: [
                RealContractObservationRecord(
                    contractId: "does-not-exist",
                    platform: .macos,
                    expectedValue: "ok",
                    observation: passingObs,
                    beforeValue: "a",
                    afterValue: "b"
                ),
            ],
            nowTs: 1000
        )
        #expect(unknownReport.verifiedForProduction == false)
        #expect(unknownReport.unknownContractIds == ["does-not-exist"])
        #expect(unknownReport.inconclusiveCount == 1)
    }

    @Test("AppleNativeAuditDriver excludes secrets in tar sync, resolves iOS simulator UDID, counts tests, and extracts AX attachments")
    func appleTarExcludesSimctlTestsAndAXAttachments() throws {
        let tarArgs = AppleNativeAuditDriver.tarSyncArguments(
            localRoot: URL(fileURLWithPath: "/tmp/proj"),
            archivePath: "/tmp/out.tar.gz"
        )
        for forbidden in [".env", ".env.*", "*.pem", "*.key", "*.p12", "*.mobileprovision", "*secret*", ".faber"] {
            #expect(tarArgs.contains("--exclude=\(forbidden)"))
        }

        let simctlJSON = """
        {
          "devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
              { "udid": "AAA-BOOTED", "name": "iPhone 17", "state": "Booted", "isAvailable": true },
              { "udid": "BBB-SHUT", "name": "iPhone 17 Pro", "state": "Shutdown", "isAvailable": true }
            ]
          }
        }
        """
        #expect(AppleNativeAuditDriver.selectIOSSimulatorUDID(fromSimctlJSON: Data(simctlJSON.utf8)) == "AAA-BOOTED")
        let emptySimctl = #"{"devices":{}}"#
        #expect(AppleNativeAuditDriver.selectIOSSimulatorUDID(fromSimctlJSON: Data(emptySimctl.utf8)) == nil)

        #expect(AppleNativeAuditDriver.countExecutedTests(in: "Executed 0 tests, with 0 failures") == 0)
        #expect(AppleNativeAuditDriver.countExecutedTests(in: "Test Case '-[OtherSuite testUnrelated]' passed (0.10 seconds).\nExecuted 1 test, with 0 failures") == 0)
        #expect(AppleNativeAuditDriver.countExecutedTests(in: "Test Case '-[FaberAuditUITests testAccessibilityAudit]' passed (1.23 seconds).") == 1)

        // Snapshot diff detects drifted AX baseline & reports missing baseline honestly
        let tmpProj = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-apple-snap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpProj) }
        let baseDoc = SemanticTreeDocument(
            platform: "macos", route: "home", state: "default",
            children: [SemanticTreeNode(role: "button", name: "Save", id: "btn.save")]
        )
        let driftedDoc = SemanticTreeDocument(
            platform: "macos", route: "home", state: "default",
            children: [SemanticTreeNode(role: "button", name: "Apply", id: "btn.save")]
        )
        let missRes = AppleNativeAuditDriver.reconcileSnapshots([baseDoc], projectRoot: tmpProj, platform: "macos", updateSnapshots: false)
        #expect(missRes.missingBaseline == true)
        let updRes = AppleNativeAuditDriver.reconcileSnapshots([baseDoc], projectRoot: tmpProj, platform: "macos", updateSnapshots: true)
        #expect(updRes.updated == true && updRes.writeError == nil)
        let driftRes = AppleNativeAuditDriver.reconcileSnapshots([driftedDoc], projectRoot: tmpProj, platform: "macos", updateSnapshots: false)
        #expect(driftRes.diffFindings.count == 1)
        #expect(driftRes.diffFindings[0].ruleId == "SEM-TREE-DIFF")

        // FAIL + empty axAttachments MUST report detectorsStatus == "UNMEASURED" (never MEASURED)
        let failFinding = UnifiedAuditFinding(
            ruleId: "APPLE-A11Y-AUDIT", source: "native-apple", tier: "runtime",
            severity: "error", confidence: "measured", message: "Contrast issue"
        )
        let failNoAX = AppleNativeAuditDriver.finalizeXcodeAuditResult(
            platform: "macos", projectRoot: tmpProj, remoteHost: "remote-mini",
            probeSummary: "Xcode 27.0", testExitCode: 1, parsedFindings: [failFinding],
            executedTests: 1, axAttachments: [], updateSnapshots: false
        )
        #expect(failNoAX.status == "FAIL")
        #expect(failNoAX.detectorsStatus == "UNMEASURED")

        // Non-failing run with empty axAttachments and updateSnapshots: false MUST return UNMEASURED (never silent PASS)
        let passNoAX = AppleNativeAuditDriver.finalizeXcodeAuditResult(
            platform: "macos", projectRoot: tmpProj, remoteHost: "remote-mini",
            probeSummary: "Xcode 27.0", testExitCode: 0, parsedFindings: [],
            executedTests: 1, axAttachments: [], updateSnapshots: false
        )
        #expect(passNoAX.status == "UNMEASURED")
        #expect(passNoAX.reason == "SNAPSHOT_ATTACHMENT_MISSING")
        #expect(passNoAX.detectorsStatus == "UNMEASURED")

        // WebNativeAuditDriver.isMeasured requires both axeStatus and detectorsStatus == "MEASURED"
        let incompleteWeb = NativeAuditResult(
            platform: "web", status: "FAIL", reason: "FINDINGS", exitCode: 1,
            detail: "missing axe", axeStatus: "UNMEASURED", detectorsStatus: "MEASURED", cellsMeasured: 2
        )
        #expect(incompleteWeb.isMeasured == false)
        let incompleteDet = NativeAuditResult(
            platform: "web", status: "PASS", reason: "OK", exitCode: 0,
            detail: "missing pil", axeStatus: "MEASURED", detectorsStatus: "UNMEASURED", cellsMeasured: 2
        )
        #expect(incompleteDet.isMeasured == false)
        let completeWeb = NativeAuditResult(
            platform: "web", status: "PASS", reason: "OK", exitCode: 0,
            detail: "all good", axeStatus: "MEASURED", detectorsStatus: "MEASURED", cellsMeasured: 2
        )
        #expect(completeWeb.isMeasured == true)

        let axOutput = """
        FABER_AX_SNAPSHOT_JSON:{"schemaVersion":"1.0","platform":"macos","route":"home","state":"populated-light-en","children":[{"role":"window","name":"Demo"}]}
        """
        let docs = AppleNativeAuditDriver.extractAXSnapshotAttachments(from: axOutput)
        #expect(docs.count == 1)
        #expect(docs[0].route == "home")
        #expect(docs[0].children[0].role == "window")
    }

    @Test("AppleNativeAuditDriver refuses host hijack and validates SSH host values")
    func appleRunnerIsolationAndValidation() {
        let emptyRegistry = MachinesRegistry.loadOrDefault(
            from: URL(fileURLWithPath: "/nonexistent-faber-test/machines.json")
        )
        let unresolved = AppleNativeAuditDriver.resolveRunner(
            explicitHost: nil,
            environment: [:],
            allowHostWindow: false,
            registryProvider: { emptyRegistry }
        )
        #expect(unresolved.host == nil)
        #expect(unresolved.allowHostWindow == false)

        let explicit = AppleNativeAuditDriver.resolveRunner(
            explicitHost: "macmini-002",
            environment: ["FABER_MACOS_AUDIT_HOST": "other-host"],
            allowHostWindow: false,
            registryProvider: { emptyRegistry }
        )
        #expect(explicit.host == "macmini-002")
        #expect(explicit.source == "flag:--host")

        let envResolved = AppleNativeAuditDriver.resolveRunner(
            explicitHost: nil,
            environment: ["FABER_MACOS_AUDIT_HOST": "macmini-002"],
            allowHostWindow: false,
            registryProvider: { emptyRegistry }
        )
        #expect(envResolved.host == "macmini-002")
        #expect(envResolved.source == "env:FABER_MACOS_AUDIT_HOST")

        #expect(AppleNativeAuditDriver.isValidSSHHost("macmini-002"))
        #expect(AppleNativeAuditDriver.isValidSSHHost("user@host.local"))
        #expect(!AppleNativeAuditDriver.isValidSSHHost("-oProxyCommand=evil"))
        #expect(!AppleNativeAuditDriver.isValidSSHHost("host;rm -rf /"))
        #expect(!AppleNativeAuditDriver.isValidSSHHost("host with space"))

        let findings = AppleNativeAuditDriver.parseXcodeAuditOutput(
            """
            Test Suite 'FaberAuditUITests' started
            FABER_AUDIT_JSON: {"ruleId":"APPLE-A11Y-CONTRAST","elementId":"faber.save","severity":"error","message":"Contrast below 4.5:1"}
            """
        )
        #expect(findings.count == 1)
        #expect(findings[0].ruleId == "APPLE-A11Y-CONTRAST")
        #expect(findings[0].source == "native-apple")
        #expect(findings[0].confidence == "measured")
    }

    @Test("UnifiedAuditFinding decodes Python native_web_audit JSON shape including snippet")
    func decodesNativeWebAuditFindingShape() throws {
        let json = """
        {
          "ruleId": "VIS-BLANK-TILE",
          "source": "native-web",
          "tier": "runtime",
          "severity": "error",
          "confidence": "measured",
          "cellId": "home-populated-light-en",
          "path": "",
          "line": 0,
          "snippet": "main",
          "elementId": "main",
          "message": "Blank tile detected",
          "metrics": { "entropy": 0.0, "variance": 0.0 }
        }
        """
        let decoded = try JSONDecoder().decode(UnifiedAuditFinding.self, from: Data(json.utf8))
        #expect(decoded.ruleId == "VIS-BLANK-TILE")
        #expect(decoded.snippet == "main")
        #expect(decoded.confidence == "measured")
    }
}
