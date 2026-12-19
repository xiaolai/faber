import FaberRust
import FaberProtocol
import Foundation

/// Per-item selection snapshot extracted from normalized accessibility nodes.
/// Guarantees that:
/// 1. Legacy/missing checkbox state is recorded as `.unknown` (never `.off` or `.on`).
/// 2. Equal-cardinality subsets with different members produce distinct `canonicalFingerprint`s.
/// 3. Any `.unknown` item invalidates `canonicalFingerprint` (`nil`) so unknown state can never upgrade to `.pass`.
public struct SelectionSnapshot: Codable, Equatable, Hashable, Sendable {
    public let items: [String: ToggleState]

    public init(items: [String: ToggleState]) {
        self.items = items
    }

    public var selectedMembers: [String] {
        items.filter { $0.value == .on }.map(\.key).sorted()
    }

    public var deselectedMembers: [String] {
        items.filter { $0.value == .off }.map(\.key).sorted()
    }

    public var unknownMembers: [String] {
        items.filter { $0.value == .unknown }.map(\.key).sorted()
    }

    public var hasUnknownState: Bool {
        items.isEmpty || !unknownMembers.isEmpty
    }

    /// Canonical sorted member fingerprint. Returns `nil` when any item is `.unknown`
    /// so callers can never confuse unknown state with empty selection.
    public var canonicalFingerprint: String? {
        guard !hasUnknownState else { return nil }
        return selectedMembers.joined(separator: ",")
    }

    /// Extracts explicit per-item toggle states for `expectedItemIDs` from observed `InspectNode`s.
    /// Any expected item that is missing, duplicated ambiguously, or lacking a known `on`/`off` state
    /// is recorded as `.unknown`.
    public static func extract(from nodes: [InspectNode], expectedItemIDs: [String]) -> SelectionSnapshot {
        var result: [String: ToggleState] = [:]
        let requested = Set(expectedItemIDs)
        var states: [String: [ToggleState]] = [:]
        for node in nodes {
            if requested.contains(node.name) { states[node.name, default: []].append(node.toggleState ?? .unknown) }
            if let id = node.nativeId, id != node.name, requested.contains(id) {
                states[id, default: []].append(node.toggleState ?? .unknown)
            }
        }
        for id in requested {
            let candidates = states[id] ?? []
            let known = faber_observe_scene_snapshot_v1(candidates.count == 1, candidates.first != nil)
            switch faber_observe_selection_item_v1(known, candidates.count > 1, candidates.first == .on, candidates.first == .off) {
            case 1: result[id] = .on
            case 2: result[id] = .off
            default: result[id] = .unknown
            }
        }
        return SelectionSnapshot(items: result)
    }
}

/// Declarative scene expectation used to grade an independent native observation.
public struct NativeSceneExpectation: Codable, Equatable, Hashable, Sendable {
    public let expectedRoute: String
    public let expectedFixture: String
    public let expectedBundleID: String
    public let expectedBinaryPath: String?
    public let expectedBinarySHA256: String?
    public let previousPID: Int32?
    public let expectedWindowTitle: String?
    public let requireSheet: Bool
    public let expectedViewport: AgentRect?
    public let expectedItemIDs: [String]
    public let expectedSelectedIDs: Set<String>
    public let minimumHelperProtocolVersion: Int

    public init(
        expectedRoute: String,
        expectedFixture: String,
        expectedBundleID: String,
        expectedBinaryPath: String? = nil,
        expectedBinarySHA256: String? = nil,
        previousPID: Int32? = nil,
        expectedWindowTitle: String? = nil,
        requireSheet: Bool = true,
        expectedViewport: AgentRect? = nil,
        expectedItemIDs: [String],
        expectedSelectedIDs: Set<String>,
        minimumHelperProtocolVersion: Int = 2
    ) {
        self.expectedRoute = expectedRoute
        self.expectedFixture = expectedFixture
        self.expectedBundleID = expectedBundleID
        self.expectedBinaryPath = expectedBinaryPath
        self.expectedBinarySHA256 = expectedBinarySHA256
        self.previousPID = previousPID
        self.expectedWindowTitle = expectedWindowTitle
        self.requireSheet = requireSheet
        self.expectedViewport = expectedViewport
        self.expectedItemIDs = expectedItemIDs
        self.expectedSelectedIDs = expectedSelectedIDs
        self.minimumHelperProtocolVersion = minimumHelperProtocolVersion
    }
}

/// Full proof-carrying report from evaluating an observed native scene against a `NativeSceneExpectation`.
public struct NativeSceneReport: Codable, Equatable, Hashable, Sendable {
    public let verdict: NativeSceneVerdict
    public let incomparableReasons: [IncomparableReason]
    public let failureReasons: [String]
    public let fieldEvidence: [ObservedFieldEvidence]
    public let routeObserved: String?
    public let fixtureObserved: String?
    public let selection: SelectionSnapshot
    public let processIdentity: GuestProcessIdentity?

    public var isPass: Bool { verdict == .pass }

    public init(
        verdict: NativeSceneVerdict,
        incomparableReasons: [IncomparableReason],
        failureReasons: [String],
        fieldEvidence: [ObservedFieldEvidence],
        routeObserved: String?,
        fixtureObserved: String?,
        selection: SelectionSnapshot,
        processIdentity: GuestProcessIdentity?
    ) {
        self.verdict = verdict
        self.incomparableReasons = incomparableReasons
        self.failureReasons = failureReasons
        self.fieldEvidence = fieldEvidence
        self.routeObserved = routeObserved
        self.fixtureObserved = fixtureObserved
        self.selection = selection
        self.processIdentity = processIdentity
    }
}

/// Strict native scene evaluator enforcing dispatched-vs-observed separation.
/// Missing, stale, ambiguous, occluded, unstable, or unverified signals always produce `.incomparable`
/// with structured `IncomparableReason` values and never upgrade `.unknown` to `.pass`.
public enum NativeSceneEvidenceEvaluator {
    public static func evaluate(
        observation: InspectObservation?,
        evidence: NativeObservationMetadata?,
        expectation: NativeSceneExpectation,
        transportFailure: IncomparableReason? = nil,
        unfilteredNodes: [InspectNode]? = nil
    ) -> NativeSceneReport {
        var incomparable: [IncomparableReason] = []
        var failures: [String] = []
        var fields: [ObservedFieldEvidence] = []

        func addIncomparable(_ reason: IncomparableReason) {
            if !incomparable.contains(reason) {
                incomparable.append(reason)
            }
        }

        if let transportFailure {
            addIncomparable(transportFailure)
            fields.append(ObservedFieldEvidence(
                field: "transport",
                requested: "available",
                observed: nil,
                verified: false,
                reason: transportFailure
            ))
            return NativeSceneReport(
                verdict: .incomparable,
                incomparableReasons: incomparable,
                failureReasons: failures,
                fieldEvidence: fields,
                routeObserved: nil,
                fixtureObserved: nil,
                selection: SelectionSnapshot(items: Dictionary(uniqueKeysWithValues: Set(expectation.expectedItemIDs).map { ($0, .unknown) })),
                processIdentity: evidence?.processIdentity
            )
        }

        guard let observation else {
            addIncomparable(.guestUnavailable)
            fields.append(ObservedFieldEvidence(
                field: "observation",
                requested: "present",
                observed: nil,
                verified: false,
                reason: .guestUnavailable
            ))
            return NativeSceneReport(
                verdict: .incomparable,
                incomparableReasons: incomparable,
                failureReasons: failures,
                fieldEvidence: fields,
                routeObserved: nil,
                fixtureObserved: nil,
                selection: SelectionSnapshot(items: Dictionary(uniqueKeysWithValues: Set(expectation.expectedItemIDs).map { ($0, .unknown) })),
                processIdentity: evidence?.processIdentity
            )
        }

        // 1. Frame stability check
        let frameStable = faber_observe_scene_frame_v1(observation.settle == .stable, observation.consistency == .unstable)
        if !frameStable {
            addIncomparable(.unstableFrame)
        }
        fields.append(ObservedFieldEvidence(
            field: "frame",
            requested: "stable",
            observed: "\(observation.consistency.rawValue)/\(observation.settle.rawValue)",
            verified: frameStable,
            reason: frameStable ? nil : .unstableFrame
        ))

        // 2. Helper protocol version check
        let helperVersion = evidence?.helperProtocolVersion ?? evidence?.processIdentity?.protocolVersion
        let helperOK = (helperVersion ?? 0) >= expectation.minimumHelperProtocolVersion
        if !helperOK {
            addIncomparable(.staleHelper)
        }
        fields.append(ObservedFieldEvidence(
            field: "helperProtocolVersion",
            requested: ">=\(expectation.minimumHelperProtocolVersion)",
            observed: helperVersion.map(String.init),
            verified: helperOK,
            reason: helperOK ? nil : .staleHelper
        ))

        // 3. Process, binary, PID, launch generation, SHA-256, window, and sheet identity verification
        if let identity = evidence?.processIdentity {
            let pidStatus = faber_observe_identity_pid_v1(identity.matchingPIDs.count > 1,
                identity.pid > 0 && !identity.matchingPIDs.isEmpty, identity.matchingPIDs == [identity.pid],
                expectation.previousPID == identity.pid)
            if pidStatus == 1 && identity.matchingPIDs.count > 1 {
                addIncomparable(.ambiguousPID)
                fields.append(ObservedFieldEvidence(
                    field: "processPID",
                    requested: "unique:\(expectation.expectedBundleID)",
                    observed: identity.matchingPIDs.map(String.init).joined(separator: ","),
                    verified: false,
                    reason: .ambiguousPID
                ))
            } else if pidStatus == 2 {
                addIncomparable(.unverifiedCleanLaunch)
                fields.append(ObservedFieldEvidence(
                    field: "processPID",
                    requested: "unique:\(expectation.expectedBundleID)",
                    observed: identity.pid > 0 ? "\(identity.pid)" : nil,
                    verified: false,
                    reason: .unverifiedCleanLaunch
                ))
            } else if pidStatus == 1 {
                addIncomparable(.ambiguousPID)
                fields.append(ObservedFieldEvidence(
                    field: "processPID",
                    requested: "exact:\(identity.pid)",
                    observed: identity.matchingPIDs.map(String.init).joined(separator: ","),
                    verified: false,
                    reason: .ambiguousPID
                ))
            } else if pidStatus == 3, let prev = expectation.previousPID {
                addIncomparable(.staleProcess)
                fields.append(ObservedFieldEvidence(
                    field: "processPID",
                    requested: "!=\(prev)",
                    observed: "\(identity.pid)",
                    verified: false,
                    reason: .staleProcess
                ))
            } else {
                fields.append(ObservedFieldEvidence(
                    field: "processPID",
                    requested: expectation.previousPID.map { "!=\($0)" } ?? "unique",
                    observed: "\(identity.pid)",
                    verified: true,
                    reason: nil
                ))
            }

            let launchGeneration = identity.launchGeneration.trimmingCharacters(in: .whitespacesAndNewlines)
            let launchGenerationOK = !launchGeneration.isEmpty
            if !launchGenerationOK {
                addIncomparable(.unverifiedCleanLaunch)
            }
            fields.append(ObservedFieldEvidence(
                field: "launchGeneration",
                requested: "non-empty",
                observed: launchGenerationOK ? launchGeneration : nil,
                verified: launchGenerationOK,
                reason: launchGenerationOK ? nil : .unverifiedCleanLaunch
            ))

            if identity.bundleIdentifier != expectation.expectedBundleID {
                addIncomparable(.windowMismatch)
                fields.append(ObservedFieldEvidence(
                    field: "bundleIdentifier",
                    requested: expectation.expectedBundleID,
                    observed: identity.bundleIdentifier,
                    verified: false,
                    reason: .windowMismatch
                ))
            }

            if let expectedPath = expectation.expectedBinaryPath {
                let pathMatches = identity.executablePath == expectedPath
                if !pathMatches { addIncomparable(.staleProcess) }
                fields.append(ObservedFieldEvidence(
                    field: "binaryPath",
                    requested: expectedPath,
                    observed: identity.executablePath,
                    verified: pathMatches,
                    reason: pathMatches ? nil : .staleProcess
                ))
            }

            let shaTrimmed = identity.binarySHA256.trimmingCharacters(in: .whitespacesAndNewlines)
            let shaFormatValid = !shaTrimmed.utf8.contains(0) && faber_observe_text_v1(shaTrimmed, 4) == 1
            if !shaFormatValid {
                addIncomparable(.unverifiedCleanLaunch)
                fields.append(ObservedFieldEvidence(
                    field: "binarySHA256",
                    requested: expectation.expectedBinarySHA256 ?? "64-hex",
                    observed: shaTrimmed.isEmpty ? nil : shaTrimmed,
                    verified: false,
                    reason: .unverifiedCleanLaunch
                ))
            } else if let expectedSHA = expectation.expectedBinarySHA256 {
                let shaMatches = shaTrimmed.lowercased() == expectedSHA.lowercased()
                if !shaMatches { addIncomparable(.staleProcess) }
                fields.append(ObservedFieldEvidence(
                    field: "binarySHA256",
                    requested: expectedSHA,
                    observed: shaTrimmed,
                    verified: shaMatches,
                    reason: shaMatches ? nil : .staleProcess
                ))
            } else {
                fields.append(ObservedFieldEvidence(
                    field: "binarySHA256",
                    requested: "64-hex",
                    observed: shaTrimmed,
                    verified: true,
                    reason: nil
                ))
            }

            let windowOwnerOK = faber_observe_foreground_v1(identity.isFrontmost, identity.foregroundWindowOwnerPID == identity.pid, true)
            let windowTitleOK = expectation.expectedWindowTitle.map { identity.foregroundWindowTitle == $0 } ?? true
            let windowOK = faber_observe_scene_window_v1(windowOwnerOK, windowTitleOK)
            if !windowOK {
                addIncomparable(.windowMismatch)
            }
            fields.append(ObservedFieldEvidence(
                field: "foregroundWindow",
                requested: expectation.expectedWindowTitle ?? "pid:\(identity.pid)",
                observed: identity.foregroundWindowTitle.map { "\($0) (pid:\(identity.foregroundWindowOwnerPID ?? -1))" },
                verified: windowOK,
                reason: (windowOK) ? nil : .windowMismatch
            ))

            if expectation.requireSheet {
                let sheetOK = faber_observe_scene_sheet_v1(expectation.requireSheet, identity.hasActiveSheet, identity.sheetOwnerPID == identity.pid)
                if !sheetOK { addIncomparable(.windowMismatch) }
                fields.append(ObservedFieldEvidence(
                    field: "activeSheet",
                    requested: "sheet@pid:\(identity.pid)",
                    observed: identity.hasActiveSheet ? "\(identity.sheetTitle ?? "sheet")@pid:\(identity.sheetOwnerPID ?? -1)" : "none",
                    verified: sheetOK,
                    reason: sheetOK ? nil : .windowMismatch
                ))
            }
        } else {
            addIncomparable(.unverifiedCleanLaunch)
            fields.append(ObservedFieldEvidence(
                field: "processIdentity",
                requested: expectation.expectedBundleID,
                observed: nil,
                verified: false,
                reason: .unverifiedCleanLaunch
            ))
        }

        // 4. Occlusion check (unknown occlusion is never treated as clear)
        let explicitOcclusionEvidence = evidence?.fieldEvidence.first(where: { $0.field == "occlusion" })
        let occlusionStatus: (verified: Bool, observed: String?)
        if let evidence {
            let status = faber_observe_scene_occlusion_v1(evidence.occluded, explicitOcclusionEvidence != nil,
                explicitOcclusionEvidence?.verified == true, explicitOcclusionEvidence?.observed == "clear")
            if status == 1 {
                occlusionStatus = (false, "occluded")
            } else if let explicit = explicitOcclusionEvidence {
                let clear = status == 3
                occlusionStatus = (clear, explicit.observed ?? "unknown")
            } else if let identity = evidence.processIdentity,
                      identity.foregroundWindowOwnerPID != nil,
                      identity.foregroundWindowID != nil {
                let clear = faber_observe_foreground_v1(identity.isFrontmost, identity.foregroundWindowOwnerPID == identity.pid, true)
                occlusionStatus = (clear, clear ? "clear" : "occluded")
            } else {
                occlusionStatus = (false, "unknown")
            }
        } else {
            occlusionStatus = (false, nil)
        }
        if !occlusionStatus.verified {
            addIncomparable(.occluded)
        }
        fields.append(ObservedFieldEvidence(
            field: "occlusion",
            requested: "unoccluded",
            observed: occlusionStatus.observed,
            verified: occlusionStatus.verified,
            reason: occlusionStatus.verified ? nil : .occluded
        ))

        // 5. Viewport check
        if let expectedViewport = expectation.expectedViewport {
            let viewportOK = observation.viewport == expectedViewport
            if !viewportOK { addIncomparable(.viewportChanged) }
            fields.append(ObservedFieldEvidence(
                field: "viewport",
                requested: "\(Int(expectedViewport.width))x\(Int(expectedViewport.height))",
                observed: observation.viewport.map { "\(Int($0.width))x\(Int($0.height))" },
                verified: viewportOK,
                reason: viewportOK ? nil : .viewportChanged
            ))
        }

        // 6. Dispatched vs Observed route check (never copy requested into observed!)
        let routeObserved = observation.routeObserved ?? evidence?.routeObserved
        let routeOK = routeObserved == expectation.expectedRoute
        if !routeOK {
            addIncomparable(.unknownRoute)
        }
        fields.append(ObservedFieldEvidence(
            field: "route",
            requested: expectation.expectedRoute,
            observed: routeObserved,
            verified: routeOK,
            reason: routeOK ? nil : .unknownRoute
        ))

        // 7. Dispatched vs Observed fixture check
        let fixtureObserved = evidence?.fixtureObserved ?? AXNormalizer.extractObservedFixture(from: observation.nodes)
        let fixtureOK = fixtureObserved == expectation.expectedFixture
        if !fixtureOK {
            addIncomparable(.fixtureMismatch)
        }
        fields.append(ObservedFieldEvidence(
            field: "fixture",
            requested: expectation.expectedFixture,
            observed: fixtureObserved,
            verified: fixtureOK,
            reason: fixtureOK ? nil : .fixtureMismatch
        ))

        // 8. Per-item selection check (distinct member verification, never cardinality-only)
        let selection = SelectionSnapshot.extract(from: unfilteredNodes ?? observation.nodes, expectedItemIDs: expectation.expectedItemIDs)
        let expectedSorted = expectation.expectedSelectedIDs.sorted()
        let expectedFingerprint = expectedSorted.joined(separator: ",")
        let expectedItemsCoverSelection = expectation.expectedSelectedIDs.isSubset(of: Set(expectation.expectedItemIDs))
        let selectionStatus = faber_observe_scene_selection_v1(selection.hasUnknownState, expectedItemsCoverSelection,
            Set(selection.selectedMembers) == expectation.expectedSelectedIDs)
        if selectionStatus == 0 {
            addIncomparable(.selectionStateUnknown)
            fields.append(ObservedFieldEvidence(
                field: "selection",
                requested: expectedFingerprint,
                observed: nil,
                verified: false,
                reason: .selectionStateUnknown
            ))
        } else {
            let exactMatch = selectionStatus == 1
            fields.append(ObservedFieldEvidence(
                field: "selection",
                requested: expectedFingerprint,
                observed: selection.canonicalFingerprint,
                verified: exactMatch,
                reason: nil
            ))
            if !exactMatch {
                failures.append(
                    "Selection member mismatch: expected [\(expectedFingerprint)], observed [\(selection.canonicalFingerprint ?? "unknown")]"
                )
            }
        }

        let verdict: NativeSceneVerdict
        switch faber_observe_scene_verdict_v1(!incomparable.isEmpty, !failures.isEmpty) {
        case 1: verdict = .pass
        case 2: verdict = .fail
        default: verdict = .incomparable
        }

        return NativeSceneReport(
            verdict: verdict,
            incomparableReasons: incomparable,
            failureReasons: failures,
            fieldEvidence: fields,
            routeObserved: routeObserved,
            fixtureObserved: fixtureObserved,
            selection: selection,
            processIdentity: evidence?.processIdentity
        )
    }
}

public extension AXNormalizer {
    /// Extracts an independently observed route identifier from normalized accessibility nodes
    /// (e.g. an explicit `faber.route` accessibility marker). Returns `nil` if unobserved.
    static func extractObservedRoute(from nodes: [InspectNode]) -> String? {
        for node in nodes {
            if let marker = node.nativeId, !marker.utf8.contains(0), faber_observe_text_v1(marker, 1) == 1 {
                let value = (node.text ?? node.name).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    /// Extracts an independently observed fixture / subtitle identifier from normalized accessibility nodes
    /// (e.g. `faber.fixture` or `export.subtitle` marker). Returns `nil` if unobserved.
    static func extractObservedFixture(from nodes: [InspectNode]) -> String? {
        for node in nodes {
            if let marker = node.nativeId, !marker.utf8.contains(0), faber_observe_text_v1(marker, 1) == 2 {
                let value = (node.text ?? node.name).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }
}
