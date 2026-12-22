import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing

@Suite("WI-003 Native scene evidence, guest identity, and 20-run A/A harness")
struct NativeSceneEvidenceTests {
    private static let allPlatforms = ["apple", "android", "windows", "linux", "harmony", "web"]
    private static let partialA: Set<String> = ["apple", "android", "web"]
    private static let partialB: Set<String> = ["windows", "linux", "harmony"]
    private static let expectedBundle = "review.faber.app"
    private static let expectedRoute = "studio.export-sheet"
    private static let expectedFixture = "Exports SyntheticIcon (Light appearance)"
    private static let expectedBinaryPath = "/tmp/faber-staging/Faber.app/Contents/MacOS/FaberApp"
    private static let expectedBinarySHA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

    private final class MockGuestExecutor: RuntimeCommandExecutor, Sendable {
        private let commands = Mutex<[RuntimeCommandSpec]>([])
        private let responses: Mutex<[RuntimeCommandOutput]>

        init(_ responses: [RuntimeCommandOutput]) {
            self.responses = Mutex(responses)
        }

        var history: [RuntimeCommandSpec] { commands.withLock { $0 } }

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            commands.withLock { $0.append(spec) }
            return try responses.withLock {
                guard !$0.isEmpty else { throw LiveRuntimeError.ioFailed("Guest unavailable: no queued response.") }
                return $0.removeFirst()
            }
        }
    }

    private func makeSession(metadata: [String: String] = [:]) -> LiveSession {
        var meta = metadata
        if meta["bundleId"] == nil { meta["bundleId"] = Self.expectedBundle }
        return LiveSession(
            sessionId: "mac-scene-1",
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-18T00:00:00Z",
            metadata: meta
        )
    }

    private func makeIdentity(
        protocolVersion: Int = 2,
        bundleId: String = expectedBundle,
        pid: Int32 = 4200,
        launchGeneration: String = "4200-1700000000000000",
        executablePath: String = expectedBinaryPath,
        binarySHA256: String = expectedBinarySHA,
        isFrontmost: Bool = true,
        windowTitle: String? = "Faber — Export",
        windowOwnerPID: Int32? = 4200,
        hasActiveSheet: Bool = true,
        sheetTitle: String? = "Export Icons",
        sheetOwnerPID: Int32? = 4200,
        matchingPIDs: [Int32]? = nil
    ) -> GuestProcessIdentity {
        GuestProcessIdentity(
            protocolVersion: protocolVersion,
            bundleIdentifier: bundleId,
            pid: pid,
            launchGeneration: launchGeneration,
            executablePath: executablePath,
            binarySHA256: binarySHA256,
            isFrontmost: isFrontmost,
            foregroundWindowTitle: windowTitle,
            foregroundWindowOwnerPID: windowOwnerPID,
            foregroundWindowID: 101,
            hasActiveSheet: hasActiveSheet,
            sheetTitle: sheetTitle,
            sheetOwnerPID: sheetOwnerPID,
            matchingPIDs: matchingPIDs ?? [pid]
        )
    }

    private func makeCheckboxTree(
        selected: Set<String>,
        legacyMissingState: Bool = false,
        routeMarker: String? = expectedRoute,
        fixtureMarker: String? = expectedFixture
    ) -> LiveAXNode {
        var children: [LiveAXNode] = []
        if let routeMarker {
            children.append(LiveAXNode(
                automationId: "faber.route",
                name: routeMarker,
                controlType: "AXStaticText",
                bounds: LiveAXBounds(x: 10, y: 10, width: 200, height: 18),
                isEnabled: true,
                hasKeyboardFocus: false
            ))
        }
        if let fixtureMarker {
            children.append(LiveAXNode(
                automationId: "export.subtitle",
                name: fixtureMarker,
                controlType: "AXStaticText",
                bounds: LiveAXBounds(x: 10, y: 34, width: 320, height: 18),
                isEnabled: true,
                hasKeyboardFocus: false
            ))
        }
        for (idx, platform) in Self.allPlatforms.enumerated() {
            let state: ToggleState? = legacyMissingState ? nil : (selected.contains(platform) ? .on : .off)
            children.append(LiveAXNode(
                automationId: platform,
                name: platform.capitalized,
                controlType: "AXCheckBox",
                bounds: LiveAXBounds(x: 20, y: 60 + idx * 28, width: 180, height: 22),
                isEnabled: true,
                hasKeyboardFocus: false,
                isInteractive: true,
                toggleState: state
            ))
        }
        return LiveAXNode(
            automationId: "export.sheet",
            name: "Export Icons",
            controlType: "AXSheet",
            bounds: LiveAXBounds(x: 0, y: 0, width: 640, height: 480),
            isEnabled: true,
            hasKeyboardFocus: true,
            children: children
        )
    }

    private func makeObservation(
        tree: LiveAXNode,
        routeObserved: String? = expectedRoute,
        consistency: InspectObservation.Consistency = .bracketed,
        settle: ActReceipt.Settle = .stable,
        viewport: AgentRect? = nil
    ) throws -> InspectObservation {
        let driver = DesktopObservationDriver(executor: MockGuestExecutor([
            .init(exitCode: 0, stdout: try JSONEncoder().encode(tree)),
        ]))
        let rawNodes = try driver.tree(makeSession())
        let nodes = try AXNormalizer.normalize(rawNodes)
        let vp = try viewport ?? AgentRect(x: 0, y: 0, width: 640, height: 480)
        let frame = try InspectFrame(
            clean: InspectImage(image: "/tmp/clean.png", px: [640, 480]),
            unit: .pt,
            toPx: [1, 0, 0, 1, 0, 0],
            captureKind: .sampledPreview
        )
        return try InspectObservation(
            session: "mac-scene-1",
            epoch: 1,
            snapshot: "p1",
            revision: 1,
            platform: .macos,
            routeObserved: routeObserved,
            frame: frame,
            nodes: nodes,
            consistency: consistency,
            settle: settle,
            viewport: vp,
            skewBoundMs: 12
        )
    }

    private func makeExpectation(
        selected: Set<String> = Set(allPlatforms),
        previousPID: Int32? = 4100,
        viewport: AgentRect? = nil
    ) throws -> NativeSceneExpectation {
        NativeSceneExpectation(
            expectedRoute: Self.expectedRoute,
            expectedFixture: Self.expectedFixture,
            expectedBundleID: Self.expectedBundle,
            expectedBinaryPath: Self.expectedBinaryPath,
            expectedBinarySHA256: Self.expectedBinarySHA,
            previousPID: previousPID,
            expectedWindowTitle: "Faber — Export",
            requireSheet: true,
            expectedViewport: try viewport ?? AgentRect(x: 0, y: 0, width: 640, height: 480),
            expectedItemIDs: Self.allPlatforms,
            expectedSelectedIDs: selected,
            minimumHelperProtocolVersion: 2
        )
    }

    // MARK: - Toggle State & Legacy Helper Decoding

    @Test("Numeric AX values (0, 1, mixed) and legacy missing toggleState never coerce unknown to off/on")
    func toggleStateExtractionAndLegacyDecoding() throws {
        #expect(ToggleState.fromRawAXValue("1") == .on)
        #expect(ToggleState.fromRawAXValue("0") == .off)
        #expect(ToggleState.fromRawAXValue("2") == .unknown)
        #expect(ToggleState.fromRawAXValue("-1") == .unknown)
        #expect(ToggleState.fromRawAXValue("mixed") == .unknown)
        #expect(ToggleState.fromRawAXValue("") == .unknown)
        #expect(ToggleState.fromRawAXValue(nil) == .unknown)

        // Legacy helper omits `toggleState` key in JSON
        let legacyTree = makeCheckboxTree(selected: Set(Self.allPlatforms), legacyMissingState: true)
        let obs = try makeObservation(tree: legacyTree)
        let checkboxes = obs.nodes.filter { $0.role == "AXCheckBox" }
        #expect(checkboxes.count == Self.allPlatforms.count)
        #expect(checkboxes.allSatisfy { $0.toggleState == .unknown })

        let snapshot = SelectionSnapshot.extract(from: obs.nodes, expectedItemIDs: Self.allPlatforms)
        #expect(snapshot.hasUnknownState)
        #expect(snapshot.canonicalFingerprint == nil)
        #expect(snapshot.selectedMembers.isEmpty)
        #expect(snapshot.deselectedMembers.isEmpty)
        #expect(snapshot.unknownMembers == Self.allPlatforms.sorted())
    }

    // MARK: - 10 Required Failure Injections

    @Test("Failure injection 1: stale/old process (same PID or stale binary SHA-256) returns INCOMPARABLE")
    func failureInjectionStaleProcess() throws {
        let obs = try makeObservation(tree: makeCheckboxTree(selected: Set(Self.allPlatforms)))
        let expectation = try makeExpectation(previousPID: 4200)
        let staleEvidence = NativeObservationMetadata(
            routeObserved: Self.expectedRoute,
            fixtureObserved: Self.expectedFixture,
            processIdentity: makeIdentity(pid: 4200),
            helperProtocolVersion: 2
        )
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: staleEvidence,
            expectation: expectation
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons.contains(.staleProcess))
        #expect(!report.isPass)

        // Also reject stale binary digest even with fresh PID
        let wrongDigestEvidence = NativeObservationMetadata(
            routeObserved: Self.expectedRoute,
            fixtureObserved: Self.expectedFixture,
            processIdentity: makeIdentity(pid: 4300, binarySHA256: String(repeating: "b", count: 64)),
            helperProtocolVersion: 2
        )
        let digestReport = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: wrongDigestEvidence,
            expectation: expectation
        )
        #expect(digestReport.verdict == .incomparable)
        #expect(digestReport.incomparableReasons.contains(.staleProcess))
    }

    @Test("Failure injection 2: dual PIDs for same bundle refused in guest driver and evaluator")
    func failureInjectionDualPIDs() throws {
        let dualJSON = """
        {"ok":false,"errorCode":"ambiguous_pid","detail":"Multiple PIDs","protocolVersion":2,
         "bundleIdentifier":"\(Self.expectedBundle)","pid":0,"launchGeneration":"",
         "executablePath":"","binarySHA256":"","isFrontmost":false,"hasActiveSheet":false,
         "matchingPIDs":[4200,4201]}
        """
        let driver = DesktopObservationDriver(executor: MockGuestExecutor([
            .init(exitCode: 1, stdoutString: dualJSON),
        ]))
        #expect(throws: LiveRuntimeError.self) {
            _ = try driver.verifyIdentity(makeSession())
        }

        let obs = try makeObservation(tree: makeCheckboxTree(selected: Set(Self.allPlatforms)))
        let evidence = NativeObservationMetadata(
            routeObserved: Self.expectedRoute,
            fixtureObserved: Self.expectedFixture,
            processIdentity: makeIdentity(pid: 4200, matchingPIDs: [4200, 4201]),
            helperProtocolVersion: 2
        )
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: evidence,
            expectation: try makeExpectation()
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons.contains(.ambiguousPID))
        #expect(!report.isPass)
    }

    @Test("Failure injection 3: two equal-cardinality subsets with different members are strictly distinguished")
    func failureInjectionEqualCardinalityDifferentMembers() throws {
        #expect(Self.partialA.count == Self.partialB.count)
        #expect(Self.partialA != Self.partialB)

        let obsA = try makeObservation(tree: makeCheckboxTree(selected: Self.partialA))
        let obsB = try makeObservation(tree: makeCheckboxTree(selected: Self.partialB))
        let snapA = SelectionSnapshot.extract(from: obsA.nodes, expectedItemIDs: Self.allPlatforms)
        let snapB = SelectionSnapshot.extract(from: obsB.nodes, expectedItemIDs: Self.allPlatforms)
        #expect(snapA.canonicalFingerprint == "android,apple,web")
        #expect(snapB.canonicalFingerprint == "harmony,linux,windows")
        #expect(snapA.canonicalFingerprint != snapB.canonicalFingerprint)

        let evidence = NativeObservationMetadata(
            routeObserved: Self.expectedRoute,
            fixtureObserved: Self.expectedFixture,
            processIdentity: makeIdentity(),
            helperProtocolVersion: 2
        )
        // Evaluating observed partialA against expected partialB MUST fail (never pass on count==3!)
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: obsA,
            evidence: evidence,
            expectation: try makeExpectation(selected: Self.partialB)
        )
        #expect(report.verdict == .fail)
        #expect(report.incomparableReasons.isEmpty)
        #expect(!report.failureReasons.isEmpty)
        #expect(!report.isPass)
    }

    @Test("Failure injection 4: legacy guest helper returning unknown state yields INCOMPARABLE, never PASS")
    func failureInjectionLegacyHelperUnknown() throws {
        let legacyObs = try makeObservation(tree: makeCheckboxTree(selected: Set(Self.allPlatforms), legacyMissingState: true))
        let legacyEvidence = NativeObservationMetadata(
            routeObserved: Self.expectedRoute,
            fixtureObserved: Self.expectedFixture,
            processIdentity: makeIdentity(protocolVersion: 1),
            helperProtocolVersion: 1
        )
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: legacyObs,
            evidence: legacyEvidence,
            expectation: try makeExpectation(selected: Set(Self.allPlatforms))
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons.contains(.staleHelper))
        #expect(report.incomparableReasons.contains(.selectionStateUnknown))
        #expect(!report.isPass)
    }

    @Test("Failure injection 5: wrong or unobserved route returns INCOMPARABLE (dispatched never copied to observed)")
    func failureInjectionWrongRoute() throws {
        let wrongRouteObs = try makeObservation(
            tree: makeCheckboxTree(selected: Set(Self.allPlatforms), routeMarker: "studio.canvas"),
            routeObserved: "studio.canvas"
        )
        let evidence = NativeObservationMetadata(
            routeObserved: "studio.canvas",
            fixtureObserved: Self.expectedFixture,
            processIdentity: makeIdentity(),
            helperProtocolVersion: 2
        )
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: wrongRouteObs,
            evidence: evidence,
            expectation: try makeExpectation()
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons.contains(.unknownRoute))
        #expect(report.routeObserved == "studio.canvas")
        let routeField = try #require(report.fieldEvidence.first { $0.field == "route" })
        #expect(routeField.requested == Self.expectedRoute)
        #expect(routeField.observed == "studio.canvas")
        #expect(!routeField.verified)

        // Missing routeObserved stays nil even if requested route is set
        let missingRouteObs = try makeObservation(
            tree: makeCheckboxTree(selected: Set(Self.allPlatforms), routeMarker: nil),
            routeObserved: nil
        )
        let missingReport = NativeSceneEvidenceEvaluator.evaluate(
            observation: missingRouteObs,
            evidence: NativeObservationMetadata(
                routeObserved: nil,
                fixtureObserved: Self.expectedFixture,
                processIdentity: makeIdentity(),
                helperProtocolVersion: 2
            ),
            expectation: try makeExpectation()
        )
        #expect(missingReport.verdict == .incomparable)
        #expect(missingReport.incomparableReasons.contains(.unknownRoute))
        #expect(missingReport.routeObserved == nil)
    }

    @Test("Failure injection 6: same-name window owned by another PID returns INCOMPARABLE window_mismatch")
    func failureInjectionSameNameWindow() throws {
        let obs = try makeObservation(tree: makeCheckboxTree(selected: Set(Self.allPlatforms)))
        let hijackedEvidence = NativeObservationMetadata(
            routeObserved: Self.expectedRoute,
            fixtureObserved: Self.expectedFixture,
            processIdentity: makeIdentity(
                pid: 4200,
                isFrontmost: false,
                windowTitle: "Faber — Export",
                windowOwnerPID: 9999,
                hasActiveSheet: true,
                sheetOwnerPID: 9999
            ),
            helperProtocolVersion: 2
        )
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: hijackedEvidence,
            expectation: try makeExpectation()
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons.contains(.windowMismatch))
        #expect(!report.isPass)
    }

    @Test("Failure injection 7: wrong fixture data returns INCOMPARABLE fixture_mismatch")
    func failureInjectionWrongFixture() throws {
        let obs = try makeObservation(
            tree: makeCheckboxTree(selected: Set(Self.allPlatforms), fixtureMarker: "Exports WrongApp (Dark appearance)")
        )
        let evidence = NativeObservationMetadata(
            routeObserved: Self.expectedRoute,
            fixtureObserved: "Exports WrongApp (Dark appearance)",
            processIdentity: makeIdentity(),
            helperProtocolVersion: 2
        )
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: evidence,
            expectation: try makeExpectation()
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons.contains(.fixtureMismatch))
        #expect(!report.isPass)
    }

    @Test("Failure injection 8: delayed/unstable frame returns INCOMPARABLE unstable_frame")
    func failureInjectionDelayedFrame() throws {
        let unstableObs = try makeObservation(
            tree: makeCheckboxTree(selected: Set(Self.allPlatforms)),
            consistency: .unstable,
            settle: .timeout
        )
        let evidence = NativeObservationMetadata(
            routeObserved: Self.expectedRoute,
            fixtureObserved: Self.expectedFixture,
            processIdentity: makeIdentity(),
            helperProtocolVersion: 2
        )
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: unstableObs,
            evidence: evidence,
            expectation: try makeExpectation()
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons.contains(.unstableFrame))
        #expect(!report.isPass)
    }

    @Test("Failure injection 9: lost response returns INCOMPARABLE lost_response")
    func failureInjectionLostResponse() throws {
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: nil,
            evidence: nil,
            expectation: try makeExpectation(),
            transportFailure: .lostResponse
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons == [.lostResponse])
        #expect(report.selection.hasUnknownState)
        #expect(!report.isPass)
    }

    @Test("Failure injection 10: unavailable guest returns INCOMPARABLE guest_unavailable")
    func failureInjectionUnavailableGuest() throws {
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: nil,
            evidence: nil,
            expectation: try makeExpectation(),
            transportFailure: .guestUnavailable
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons == [.guestUnavailable])
        #expect(!report.isPass)
    }

    @Test("Occlusion and viewport change return explicit INCOMPARABLE reasons")
    func occlusionAndViewportChanged() throws {
        let obs = try makeObservation(
            tree: makeCheckboxTree(selected: Set(Self.allPlatforms)),
            viewport: try AgentRect(x: 0, y: 0, width: 800, height: 600)
        )
        let occludedEvidence = NativeObservationMetadata(
            routeObserved: Self.expectedRoute,
            fixtureObserved: Self.expectedFixture,
            processIdentity: makeIdentity(),
            occluded: true,
            helperProtocolVersion: 2
        )
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: occludedEvidence,
            expectation: try makeExpectation(viewport: try AgentRect(x: 0, y: 0, width: 640, height: 480))
        )
        #expect(report.verdict == .incomparable)
        #expect(report.incomparableReasons.contains(.occluded))
        #expect(report.incomparableReasons.contains(.viewportChanged))
    }

    @Test("DesktopObservationDriver clean-launch, identity, and clean-quit lifecycle commands")
    func guestLifecycleCommands() throws {
        let identityJSON = """
        {"ok":true,"detail":"Verified","protocolVersion":2,"bundleIdentifier":"\(Self.expectedBundle)",
         "pid":5100,"launchGeneration":"5100-1700000001000000","executablePath":"\(Self.expectedBinaryPath)",
         "binarySHA256":"\(Self.expectedBinarySHA)","isFrontmost":true,"foregroundWindowTitle":"Faber — Export",
         "foregroundWindowOwnerPID":5100,"foregroundWindowID":77,"hasActiveSheet":true,
         "sheetTitle":"Export Icons","sheetOwnerPID":5100,"matchingPIDs":[5100]}
        """
        let quitJSON = """
        {"ok":true,"detail":"Exited","protocolVersion":2,"bundleIdentifier":"\(Self.expectedBundle)",
         "terminatedPIDs":[5100],"verifiedGone":true}
        """
        let guest = MockGuestExecutor([
            .init(exitCode: 0, stdoutString: identityJSON),
            .init(exitCode: 0, stdoutString: identityJSON),
            .init(exitCode: 0, stdoutString: quitJSON),
        ])
        let driver = DesktopObservationDriver(executor: guest)
        let session = makeSession(metadata: ["observeIdentity": "1", "expectedPID": "5100",
            "expectedLaunchGeneration": "5100-1700000001000000", "cleanQuitOnClose": "1"])

        let launched = try driver.cleanLaunch(
            session,
            appPath: "/tmp/faber-staging/Faber.app",
            expectedSHA256: Self.expectedBinarySHA,
            previousPID: 4200
        )
        #expect(launched.pid == 5100 && launched.binarySHA256 == Self.expectedBinarySHA && launched.hasActiveSheet)

        let evidence = try #require(try driver.observedEvidence(session))
        #expect(evidence.routeObserved == nil) // Never fabricated from session metadata
        #expect(evidence.processIdentity?.pid == 5100)

        let gone = try driver.cleanQuit(session, expectedPID: 5100)
        #expect(gone == [5100])
        #expect(guest.history.count == 3)
        #expect(guest.history[0].arguments.contains("clean-launch"))
        #expect(guest.history[1].arguments.contains("identity"))
        #expect(guest.history[2].arguments.contains("clean-quit"))
        #expect(guest.history[2].arguments.suffix(2) == ["--launch-generation", "5100-1700000001000000"])
    }

    // MARK: - 20-Iteration Deterministic A/A Harness

    @Test("20-iteration deterministic A/A harness achieves 20/20 reproducibility, 0 misidentifications, 0 unknown->pass")
    func twentyIterationDeterministicAAHarness() throws {
        enum Scenario: CaseIterable {
            case all
            case partialA
            case partialB
            case empty
            case closeReopen

            var expectedSelection: Set<String> {
                switch self {
                case .all, .closeReopen: Set(NativeSceneEvidenceTests.allPlatforms)
                case .partialA: NativeSceneEvidenceTests.partialA
                case .partialB: NativeSceneEvidenceTests.partialB
                case .empty: []
                }
            }
        }

        let scenarios: [Scenario] = [.all, .partialA, .partialB, .empty, .closeReopen]
        var reproduced = 0
        var misidentifications = 0
        var falseUnknownUpgrades = 0
        var previousPID: Int32 = 6000

        for iteration in 0..<20 {
            let scenario = scenarios[iteration % scenarios.count]
            let pid = previousPID + 1
            let identity = makeIdentity(
                pid: pid,
                launchGeneration: "\(pid)-\(1_700_000_000_000_000 + iteration)",
                windowOwnerPID: pid,
                sheetOwnerPID: pid
            )

            // Simulate close-reopen: prior partial selection is cleared on reopen, restoring default all-selected.
            let observedSelection: Set<String> = {
                if scenario == .closeReopen {
                    var transient = Self.partialA
                    transient.remove("apple")
                    // Reopen restores default all-selected state
                    return Set(Self.allPlatforms)
                }
                return scenario.expectedSelection
            }()

            let obs = try makeObservation(tree: makeCheckboxTree(selected: observedSelection))
            let evidence = NativeObservationMetadata(
                routeObserved: Self.expectedRoute,
                fixtureObserved: Self.expectedFixture,
                processIdentity: identity,
                helperProtocolVersion: 2
            )

            let expectation = try makeExpectation(selected: scenario.expectedSelection, previousPID: previousPID)
            let report = NativeSceneEvidenceEvaluator.evaluate(
                observation: obs,
                evidence: evidence,
                expectation: expectation
            )
            if report.verdict == .pass && report.selection.canonicalFingerprint == scenario.expectedSelection.sorted().joined(separator: ",") {
                reproduced += 1
            }

            // Cross-check equal-cardinality discrimination on partialA / partialB
            if scenario == .partialA || scenario == .partialB {
                let opposite = scenario == .partialA ? Self.partialB : Self.partialA
                let crossReport = NativeSceneEvidenceEvaluator.evaluate(
                    observation: obs,
                    evidence: evidence,
                    expectation: try makeExpectation(selected: opposite, previousPID: previousPID)
                )
                if crossReport.verdict == .pass {
                    misidentifications += 1
                }
            }

            // Verify legacy unknown state never upgrades to pass on any iteration
            let unknownObs = try makeObservation(tree: makeCheckboxTree(selected: observedSelection, legacyMissingState: true))
            let unknownReport = NativeSceneEvidenceEvaluator.evaluate(
                observation: unknownObs,
                evidence: evidence,
                expectation: expectation
            )
            if unknownReport.verdict == .pass {
                falseUnknownUpgrades += 1
            }

            previousPID = pid
        }

        #expect(reproduced == 20)
        #expect(misidentifications == 0)
        #expect(falseUnknownUpgrades == 0)
    }

    // MARK: - Audit High 1 Regressions

    @Test("Evaluator requires exact single-PID match and rejects missing PID, launchGeneration, SHA-256, and toggle evidence")
    func strictSinglePIDAndMissingEvidenceRejection() throws {
        let obs = try makeObservation(tree: makeCheckboxTree(selected: Set(Self.allPlatforms)))
        let expectation = try makeExpectation()

        // 1. matchingPIDs contains a single PID that does not equal identity.pid -> ambiguousPID
        let mismatchedPIDReport = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: NativeObservationMetadata(
                routeObserved: Self.expectedRoute,
                fixtureObserved: Self.expectedFixture,
                processIdentity: makeIdentity(pid: 4200, matchingPIDs: [9999]),
                helperProtocolVersion: 2
            ),
            expectation: expectation
        )
        #expect(mismatchedPIDReport.verdict == .incomparable)
        #expect(mismatchedPIDReport.incomparableReasons.contains(.ambiguousPID))

        // 2. Missing/non-positive PID -> unverifiedCleanLaunch
        let zeroPIDReport = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: NativeObservationMetadata(
                routeObserved: Self.expectedRoute,
                fixtureObserved: Self.expectedFixture,
                processIdentity: makeIdentity(pid: 0, matchingPIDs: []),
                helperProtocolVersion: 2
            ),
            expectation: expectation
        )
        #expect(zeroPIDReport.verdict == .incomparable)
        #expect(zeroPIDReport.incomparableReasons.contains(.unverifiedCleanLaunch))

        // 3. Missing launchGeneration -> unverifiedCleanLaunch
        let missingGenReport = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: NativeObservationMetadata(
                routeObserved: Self.expectedRoute,
                fixtureObserved: Self.expectedFixture,
                processIdentity: makeIdentity(launchGeneration: "   "),
                helperProtocolVersion: 2
            ),
            expectation: expectation
        )
        #expect(missingGenReport.verdict == .incomparable)
        #expect(missingGenReport.incomparableReasons.contains(.unverifiedCleanLaunch))

        // 4. Missing/malformed binarySHA256 even when expectation.expectedBinarySHA256 is nil -> unverifiedCleanLaunch
        let noExpectedSHAExpectation = NativeSceneExpectation(
            expectedRoute: Self.expectedRoute,
            expectedFixture: Self.expectedFixture,
            expectedBundleID: Self.expectedBundle,
            expectedBinaryPath: Self.expectedBinaryPath,
            expectedBinarySHA256: nil,
            previousPID: 4100,
            expectedWindowTitle: "Faber — Export",
            requireSheet: true,
            expectedViewport: try AgentRect(x: 0, y: 0, width: 640, height: 480),
            expectedItemIDs: Self.allPlatforms,
            expectedSelectedIDs: Set(Self.allPlatforms),
            minimumHelperProtocolVersion: 2
        )
        let badSHAReport = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: NativeObservationMetadata(
                routeObserved: Self.expectedRoute,
                fixtureObserved: Self.expectedFixture,
                processIdentity: makeIdentity(binarySHA256: ""),
                helperProtocolVersion: 2
            ),
            expectation: noExpectedSHAExpectation
        )
        #expect(badSHAReport.verdict == .incomparable)
        #expect(badSHAReport.incomparableReasons.contains(.unverifiedCleanLaunch))

        // 5. Missing toggle coverage (expectedSelectedIDs not covered by expectedItemIDs) -> selectionStateUnknown
        let uncoveredSelectionExpectation = NativeSceneExpectation(
            expectedRoute: Self.expectedRoute,
            expectedFixture: Self.expectedFixture,
            expectedBundleID: Self.expectedBundle,
            expectedBinaryPath: Self.expectedBinaryPath,
            expectedBinarySHA256: Self.expectedBinarySHA,
            previousPID: 4100,
            expectedWindowTitle: "Faber — Export",
            requireSheet: true,
            expectedViewport: try AgentRect(x: 0, y: 0, width: 640, height: 480),
            expectedItemIDs: ["apple", "android"],
            expectedSelectedIDs: ["apple", "web"],
            minimumHelperProtocolVersion: 2
        )
        let missingToggleReport = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: NativeObservationMetadata(
                routeObserved: Self.expectedRoute,
                fixtureObserved: Self.expectedFixture,
                processIdentity: makeIdentity(),
                helperProtocolVersion: 2
            ),
            expectation: uncoveredSelectionExpectation
        )
        #expect(missingToggleReport.verdict == .incomparable)
        #expect(missingToggleReport.incomparableReasons.contains(.selectionStateUnknown))
    }

    @Test("Evaluator rejects unknown occlusion when foreground window evidence is absent or unverified")
    func unknownOcclusionRejected() throws {
        let obs = try makeObservation(tree: makeCheckboxTree(selected: Set(Self.allPlatforms)))
        let expectation = try makeExpectation()

        // 1. Missing foregroundWindowID (unknown occlusion even though occluded == false)
        let unknownWindowIdentity = GuestProcessIdentity(
            protocolVersion: 2,
            bundleIdentifier: Self.expectedBundle,
            pid: 4200,
            launchGeneration: "4200-1700000000000000",
            executablePath: Self.expectedBinaryPath,
            binarySHA256: Self.expectedBinarySHA,
            isFrontmost: true,
            foregroundWindowTitle: "Faber — Export",
            foregroundWindowOwnerPID: 4200,
            foregroundWindowID: nil,
            hasActiveSheet: true,
            sheetTitle: "Export Icons",
            sheetOwnerPID: 4200,
            matchingPIDs: [4200]
        )
        let unknownWindowReport = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: NativeObservationMetadata(
                routeObserved: Self.expectedRoute,
                fixtureObserved: Self.expectedFixture,
                processIdentity: unknownWindowIdentity,
                occluded: false,
                helperProtocolVersion: 2
            ),
            expectation: expectation
        )
        #expect(unknownWindowReport.verdict == .incomparable)
        #expect(unknownWindowReport.incomparableReasons.contains(.occluded))

        // 2. Explicit unverified occlusion fieldEvidence
        let unverifiedFieldReport = NativeSceneEvidenceEvaluator.evaluate(
            observation: obs,
            evidence: NativeObservationMetadata(
                routeObserved: Self.expectedRoute,
                fixtureObserved: Self.expectedFixture,
                processIdentity: makeIdentity(),
                occluded: false,
                helperProtocolVersion: 2,
                fieldEvidence: [
                    ObservedFieldEvidence(field: "occlusion", requested: "unoccluded", observed: nil, verified: false, reason: .occluded),
                ]
            ),
            expectation: expectation
        )
        #expect(unverifiedFieldReport.verdict == .incomparable)
        #expect(unverifiedFieldReport.incomparableReasons.contains(.occluded))
    }

    @Test("DesktopObservationDriver enables macOS identity observation by default and populates real occlusion, route, and fixture")
    func desktopDriverDefaultProductionEvidence() throws {
        let clearIdentityJSON = """
        {"ok":true,"detail":"Verified","protocolVersion":2,"bundleIdentifier":"\(Self.expectedBundle)",
         "pid":5200,"launchGeneration":"5200-1700000002000000","executablePath":"\(Self.expectedBinaryPath)",
         "binarySHA256":"\(Self.expectedBinarySHA)","isFrontmost":true,"foregroundWindowTitle":"Faber — Export",
         "foregroundWindowOwnerPID":5200,"foregroundWindowID":88,"hasActiveSheet":true,
         "sheetTitle":"Export Icons","sheetOwnerPID":5200,"matchingPIDs":[5200]}
        """
        let occludedIdentityJSON = """
        {"ok":true,"detail":"Verified","protocolVersion":2,"bundleIdentifier":"\(Self.expectedBundle)",
         "pid":5200,"launchGeneration":"5200-1700000002000000","executablePath":"\(Self.expectedBinaryPath)",
         "binarySHA256":"\(Self.expectedBinarySHA)","isFrontmost":false,"foregroundWindowTitle":"Other App",
         "foregroundWindowOwnerPID":9999,"foregroundWindowID":99,"hasActiveSheet":true,
         "sheetTitle":"Export Icons","sheetOwnerPID":5200,"matchingPIDs":[5200]}
        """
        let guest = MockGuestExecutor([
            .init(exitCode: 0, stdoutString: clearIdentityJSON),
            .init(exitCode: 0, stdoutString: occludedIdentityJSON),
        ])
        let driver = DesktopObservationDriver(executor: guest)
        // Notice: no `observeIdentity: "1"` metadata flag required in production!
        let session = makeSession(metadata: ["route": "forged.route", "fixture": "forged.fixture"])
        let obs = try makeObservation(tree: makeCheckboxTree(selected: Set(Self.allPlatforms)))

        let clearEvidence = try #require(try driver.observedEvidence(session, normalizedNodes: obs.nodes))
        #expect(!clearEvidence.occluded)
        #expect(clearEvidence.routeObserved == Self.expectedRoute)
        #expect(clearEvidence.fixtureObserved == Self.expectedFixture)
        #expect(clearEvidence.fieldEvidence.first { $0.field == "occlusion" }?.verified == true)

        let occludedEvidence = try #require(try driver.observedEvidence(session, normalizedNodes: obs.nodes))
        #expect(occludedEvidence.occluded)
        #expect(occludedEvidence.fieldEvidence.first { $0.field == "occlusion" }?.verified == false)
    }

    @Test("Production NativeObservations and ExportSheetView/FaberApp wire evaluateScene, fixture gate, and AX markers")
    func productionWiringContractCheck() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let nativeObsSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/FaberDaemonCore/NativeObservations.swift"),
            encoding: .utf8
        )
        #expect(nativeObsSource.contains("evaluateSample("))
        #expect(nativeObsSource.contains("isSceneEvidenceEnforced(metadata: live.metadata)"))
        #expect(nativeObsSource.contains("resolveSceneExpectation(metadata: live.metadata)"))
        #expect(nativeObsSource.contains("latestSceneReport(for "))
        #expect(nativeObsSource.contains("observedEvidence(live, normalizedNodes: normalizedNodes)"))

        let faberAppSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/FaberApp/FaberApp.swift"),
            encoding: .utf8
        )
        let iconPluginUISource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/FaberPluginIconStudio/IconStudioPluginUI.swift"),
            encoding: .utf8
        )
        #expect(iconPluginUISource.contains("--design-fixture"))
        #expect(iconPluginUISource.contains("FABER_DESIGN_FIXTURE"))
        #expect(iconPluginUISource.contains("icon-studio.export-sheet"))
        #expect(iconPluginUISource.contains("Faber Export Fixture"))
        #expect(iconPluginUISource.contains("makeIsolatedDefaults"))
        #expect(iconPluginUISource.contains("ExportSheetView(viewModel: viewModel, fixtureMode: fixtureMode)"))
        #expect(faberAppSource.contains(".defaultAppStorage("))
        #expect(faberAppSource.contains("parseFixtureLaunch("))
        #expect(faberAppSource.contains("applyFixtureIfActive()"))
        #expect(nativeObsSource.contains("MISSING_EVIDENCE"))
        #expect(nativeObsSource.contains("inspectEnforcedScene("))
        #expect(nativeObsSource.contains("func cleanLaunch("))
        #expect(nativeObsSource.contains("func cleanQuit("))

        let exportSheetSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/FaberPluginIconStudio/UI/ExportSheetView.swift"),
            encoding: .utf8
        )
        #expect(exportSheetSource.contains("faber.route"))
        #expect(exportSheetSource.contains("icon-studio.export-sheet"))
        #expect(exportSheetSource.contains("export.subtitle"))
        #expect(exportSheetSource.contains("ExportSheetAccessibilityID.platformToggle(target)"))
    }

    // MARK: - Re-Audit Track R4 Regressions (High 4a, 4b, 4c)

    @Test("Canonical icon-studio.export-sheet launch mapping forwards args in cleanLaunch and rejects unknown scene/appearance")
    func canonicalExportSheetLaunchMappingAndRejection() throws {
        // 1. Canonical sceneID + default fixture name
        let canonicalArgs = try DesktopObservationDriver.canonicalDesignLaunchArguments(
            sceneID: "icon-studio.export-sheet"
        )
        #expect(canonicalArgs == [
            "--design-scene", "icon-studio.export-sheet",
            "--design-fixture-app-name", "Faber Export Fixture",
        ])

        // 2. Custom app name + dark appearance
        let darkArgs = try DesktopObservationDriver.canonicalDesignLaunchArguments(
            sceneID: "icon-studio.export-sheet",
            fixtureAppName: "Faber Export Fixture",
            fixtureAppearance: "dark"
        )
        #expect(darkArgs == [
            "--design-scene", "icon-studio.export-sheet",
            "--design-fixture-app-name", "Faber Export Fixture",
            "--design-fixture-appearance", "dark",
        ])

        // 3. Unknown sceneID and unknown appearance are explicitly rejected
        #expect(throws: LiveRuntimeError.self) {
            _ = try DesktopObservationDriver.canonicalDesignLaunchArguments(sceneID: "unknown.scene")
        }
        #expect(throws: LiveRuntimeError.self) {
            _ = try DesktopObservationDriver.canonicalDesignLaunchArguments(
                sceneID: "icon-studio.export-sheet",
                fixtureAppearance: "neon-rainbow"
            )
        }

        // 4. DesktopObservationDriver.cleanLaunch forwards canonical launch args from session metadata
        let identityJSON = """
        {"ok":true,"detail":"Verified","protocolVersion":2,"bundleIdentifier":"\(Self.expectedBundle)",
         "pid":5300,"launchGeneration":"5300-1700000003000000","executablePath":"\(Self.expectedBinaryPath)",
         "binarySHA256":"\(Self.expectedBinarySHA)","isFrontmost":true,"foregroundWindowTitle":"Faber — Export",
         "foregroundWindowOwnerPID":5300,"foregroundWindowID":89,"hasActiveSheet":true,
         "sheetTitle":"Export Icons","sheetOwnerPID":5300,"matchingPIDs":[5300]}
        """
        let guest = MockGuestExecutor([.init(exitCode: 0, stdoutString: identityJSON)])
        let driver = DesktopObservationDriver(executor: guest)
        let session = makeSession(metadata: [
            "sceneID": "icon-studio.export-sheet",
            "syntheticAppName": "Faber Export Fixture",
            "appearance": "default-light",
        ])
        let launched = try driver.cleanLaunch(
            session,
            appPath: "/tmp/faber-staging/Faber.app",
            expectedSHA256: Self.expectedBinarySHA,
            previousPID: 5200
        )
        #expect(launched.pid == 5300)
        let sentArgs = try #require(guest.history.first?.arguments)
        #expect(sentArgs.contains("--launch-arg"))
        #expect(sentArgs.contains("--design-scene"))
        #expect(sentArgs.contains("icon-studio.export-sheet"))
        #expect(sentArgs.contains("Faber Export Fixture"))
        #expect(sentArgs.contains("default-light"))

        // 5. cleanLaunch rejects unknown scene metadata before executing guest command
        let badSession = makeSession(metadata: ["sceneID": "bogus.scene"])
        #expect(throws: LiveRuntimeError.self) {
            _ = try driver.cleanLaunch(badSession, appPath: "/tmp/faber-staging/Faber.app")
        }
        #expect(guest.history.count == 1)
    }

    @Test("Mandatory scene enforcement rejects missing or malformed expectations with MISSING_EVIDENCE before fallback")
    func mandatorySceneEnforcementMissingAndMalformedExpectations() throws {
        // 1. Missing expectation under enforceSceneEvidence=1 -> throws MISSING_EVIDENCE
        do {
            _ = try DesktopObservationDriver.requireMandatorySceneExpectation(
                metadata: ["enforceSceneEvidence": "1", "bundleId": Self.expectedBundle]
            )
            Issue.record("Expected MISSING_EVIDENCE error when expectation is missing under mandatory enforcement")
        } catch let error as LiveRuntimeError {
            #expect(error.localizedDescription.contains("MISSING_EVIDENCE"))
        }

        // 2. Malformed JSON sceneExpectation under enforceSceneEvidence=1 -> throws MISSING_EVIDENCE
        do {
            _ = try DesktopObservationDriver.requireMandatorySceneExpectation(
                metadata: [
                    "enforceSceneEvidence": "1",
                    "sceneExpectation": "{not valid json",
                    "expectedRoute": "icon-studio.export-sheet",
                    "expectedFixture": "Exports Faber Export Fixture (Light appearance)",
                    "bundleId": Self.expectedBundle,
                ]
            )
            Issue.record("Expected MISSING_EVIDENCE error when sceneExpectation JSON is malformed")
        } catch let error as LiveRuntimeError {
            #expect(error.localizedDescription.contains("MISSING_EVIDENCE"))
            #expect(error.localizedDescription.contains("malformed"))
        }

        // 3. Partial flat metadata (missing expectedFixture) under sceneEnforcement=mandatory -> throws MISSING_EVIDENCE
        do {
            _ = try DesktopObservationDriver.requireMandatorySceneExpectation(
                metadata: [
                    "sceneEnforcement": "mandatory",
                    "expectedRoute": "icon-studio.export-sheet",
                    "bundleId": Self.expectedBundle,
                ]
            )
            Issue.record("Expected MISSING_EVIDENCE error when flat metadata is incomplete")
        } catch let error as LiveRuntimeError {
            #expect(error.localizedDescription.contains("MISSING_EVIDENCE"))
        }

        // 4. Valid JSON expectation under enforceSceneEvidence=1 -> succeeds
        let validExpectation = try makeExpectation()
        let encoded = String(decoding: try JSONEncoder().encode(validExpectation), as: UTF8.self)
        let resolved = try DesktopObservationDriver.requireMandatorySceneExpectation(
            metadata: ["enforceSceneEvidence": "1", "sceneExpectation": encoded]
        )
        #expect(resolved == validExpectation)

        // 5. Non-enforced missing expectation -> returns nil cleanly
        let nonEnforced = try DesktopObservationDriver.requireMandatorySceneExpectation(
            metadata: ["bundleId": Self.expectedBundle]
        )
        #expect(nonEnforced == nil)
    }

    @Test("examples/faber.design.v1.json spacingBinding locator matches the unique ExportSheetView.swift symbol")
    func designManifestSpacingLocatorSync() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let manifestData = try Data(contentsOf: repoRoot.appendingPathComponent("examples/faber.design.v1.json"))
        let manifestJSON = try #require(try JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let binding = try #require(manifestJSON["spacingBinding"] as? [String: Any])
        let file = try #require(binding["file"] as? String)
        let line = try #require(binding["line"] as? Int)
        let symbol = try #require(binding["symbol"] as? String)

        #expect(file == "Sources/FaberPluginIconStudio/UI/ExportSheetView.swift")
        #expect(line > 0)
        #expect(symbol == "StudioMetrics.spaceXS")

        let source = try String(contentsOf: repoRoot.appendingPathComponent(file), encoding: .utf8)
        let lines = source.components(separatedBy: .newlines)
        try #require((1...lines.count).contains(line))
        #expect(lines[line - 1].contains(symbol))

        // Verify unique symbol binding in ExportSheetView.swift
        let matchingLines = lines.enumerated().filter { $0.element.contains(symbol) }.map { $0.offset + 1 }
        #expect(matchingLines == [line])
    }
}
