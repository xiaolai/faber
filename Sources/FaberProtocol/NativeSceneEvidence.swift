/// Explicit toggle/checkbox state reported by the native accessibility bridge.
/// Missing or unrecognized state from a legacy helper MUST decode as `.unknown`,
/// never silently coerced to `.off` or `.on`.
public enum ToggleState: String, Codable, Hashable, Sendable {
    case on
    case off
    case unknown

    /// Parses raw accessibility values (boolean, numeric 0/1/2/mixed, or string) into explicit state.
    /// Mixed values (e.g. `2`, `-1`, `"mixed"`) and missing values always map to `.unknown`.
    public static func fromRawAXValue(_ raw: String?) -> ToggleState {
        guard let raw else { return .unknown }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "on":
            return .on
        case "0", "false", "off":
            return .off
        default:
            return .unknown
        }
    }
}

private extension String {
    func trimmingCharacters(in set: WhitespaceSet) -> String {
        var start = startIndex
        var end = endIndex
        while start < end, set.contains(self[start]) {
            start = index(after: start)
        }
        while end > start {
            let prev = index(before: end)
            if set.contains(self[prev]) {
                end = prev
            } else {
                break
            }
        }
        return String(self[start..<end])
    }
}

private enum WhitespaceSet {
    case whitespacesAndNewlines

    func contains(_ ch: Character) -> Bool {
        ch.isWhitespace || ch.isNewline
    }
}

/// Structured reason explaining why a native scene observation cannot be compared or graded.
public enum IncomparableReason: String, Codable, Hashable, Sendable, CaseIterable {
    case unknownRoute = "unknown_route"
    case fixtureMismatch = "fixture_mismatch"
    case viewportChanged = "viewport_changed"
    case occluded = "occluded"
    case unstableFrame = "unstable_frame"
    case ambiguousPID = "ambiguous_pid"
    case staleHelper = "stale_helper"
    case staleProcess = "stale_process"
    case windowMismatch = "window_mismatch"
    case guestUnavailable = "guest_unavailable"
    case lostResponse = "lost_response"
    case selectionStateUnknown = "selection_state_unknown"
    case unverifiedCleanLaunch = "unverified_clean_launch"
}

/// Verdict for native scene reproduction & evidence verification.
/// Missing or ambiguous signals always yield `.incomparable`, never `.pass`.
public enum NativeSceneVerdict: String, Codable, Hashable, Sendable {
    case pass = "PASS"
    case fail = "FAIL"
    case incomparable = "INCOMPARABLE"
}

/// Dispatched (requested) vs independently observed evidence for a single scene field.
public struct ObservedFieldEvidence: Codable, Hashable, Sendable {
    public let field: String
    public let requested: String?
    public let observed: String?
    public let verified: Bool
    public let reason: IncomparableReason?

    public init(
        field: String,
        requested: String? = nil,
        observed: String? = nil,
        verified: Bool,
        reason: IncomparableReason? = nil
    ) {
        self.field = field
        self.requested = requested
        self.observed = observed
        self.verified = verified
        self.reason = reason
    }
}

/// Verified process, binary, window, and sheet identity reported by the isolated macOS guest helper.
public struct GuestProcessIdentity: Codable, Hashable, Sendable {
    public let protocolVersion: Int
    public let bundleIdentifier: String
    public let pid: Int32
    public let launchGeneration: String
    public let executablePath: String
    public let binarySHA256: String
    public let isFrontmost: Bool
    public let foregroundWindowTitle: String?
    public let foregroundWindowOwnerPID: Int32?
    public let foregroundWindowID: Int?
    public let hasActiveSheet: Bool
    public let sheetTitle: String?
    public let sheetOwnerPID: Int32?
    public let matchingPIDs: [Int32]

    public init(
        protocolVersion: Int = 2,
        bundleIdentifier: String,
        pid: Int32,
        launchGeneration: String,
        executablePath: String,
        binarySHA256: String,
        isFrontmost: Bool,
        foregroundWindowTitle: String? = nil,
        foregroundWindowOwnerPID: Int32? = nil,
        foregroundWindowID: Int? = nil,
        hasActiveSheet: Bool = false,
        sheetTitle: String? = nil,
        sheetOwnerPID: Int32? = nil,
        matchingPIDs: [Int32] = []
    ) {
        self.protocolVersion = protocolVersion
        self.bundleIdentifier = bundleIdentifier
        self.pid = pid
        self.launchGeneration = launchGeneration
        self.executablePath = executablePath
        self.binarySHA256 = binarySHA256
        self.isFrontmost = isFrontmost
        self.foregroundWindowTitle = foregroundWindowTitle
        self.foregroundWindowOwnerPID = foregroundWindowOwnerPID
        self.foregroundWindowID = foregroundWindowID
        self.hasActiveSheet = hasActiveSheet
        self.sheetTitle = sheetTitle
        self.sheetOwnerPID = sheetOwnerPID
        self.matchingPIDs = matchingPIDs.isEmpty ? [pid] : matchingPIDs
    }
}

/// Independent observation metadata returned by a native driver alongside frame + AX tree.
/// Must never be populated by copying requested route/fixture parameters.
public struct NativeObservationMetadata: Codable, Hashable, Sendable {
    public let routeObserved: String?
    public let fixtureObserved: String?
    public let processIdentity: GuestProcessIdentity?
    public let occluded: Bool
    public let helperProtocolVersion: Int?
    public let fieldEvidence: [ObservedFieldEvidence]

    public init(
        routeObserved: String? = nil,
        fixtureObserved: String? = nil,
        processIdentity: GuestProcessIdentity? = nil,
        occluded: Bool = false,
        helperProtocolVersion: Int? = nil,
        fieldEvidence: [ObservedFieldEvidence] = []
    ) {
        self.routeObserved = routeObserved
        self.fixtureObserved = fixtureObserved
        self.processIdentity = processIdentity
        self.occluded = occluded
        self.helperProtocolVersion = helperProtocolVersion
        self.fieldEvidence = fieldEvidence
    }
}
