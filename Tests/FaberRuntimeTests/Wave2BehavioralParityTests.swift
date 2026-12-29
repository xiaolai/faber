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

        let passReport = BehavioralParityHarness.evaluateRealContractObservations(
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
        #expect(passReport.mode == "REAL_OBSERVATION")
        #expect(passReport.verifiedForProduction == true)
        #expect(passReport.passedCount == 1)
        #expect(passReport.unknownContractIds.isEmpty)
        #expect(!passReport.entries[0].sharedInvariants.isEmpty)

        // Unknown contract ID must fail closed
        let unknownReport = BehavioralParityHarness.evaluateRealContractObservations(
            contracts: contracts,
            observations: [
                RealContractObservationRecord(
                    contractId: "does-not-exist",
                    platform: .macos,
                    expectedValue: "ok",
                    observation: passingObs
                ),
            ],
            nowTs: 1000
        )
        #expect(unknownReport.verifiedForProduction == false)
        #expect(unknownReport.unknownContractIds == ["does-not-exist"])
        #expect(unknownReport.inconclusiveCount == 1)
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
