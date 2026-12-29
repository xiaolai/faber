import FaberRust
import Foundation

public struct ActRequest: Codable, Hashable, Sendable {
    public struct Action: Codable, Hashable, Sendable {
        public enum Operation: String, Codable, Sendable { case tap, type, key, swipe, scroll, back, wait }

        public let op: Operation
        public let ref, target: String?
        public let norm, xy, endXY, delta: [Double]?
        public let text, key: String?
        public let durationMs: UInt?

        public init(op: Operation, ref: String? = nil, target: String? = nil, norm: [Double]? = nil,
                    xy: [Double]? = nil, endXY: [Double]? = nil, delta: [Double]? = nil,
                    text: String? = nil, key: String? = nil, durationMs: UInt? = nil) throws {
            self.op = op
            self.ref = ref
            self.target = target
            self.norm = norm
            self.xy = xy
            self.endXY = endXY
            self.delta = delta
            self.text = text
            self.key = key
            self.durationMs = durationMs
            func pair(_ values: [Double]?) -> FaberActionPair {
                FaberActionPair(present: values != nil, count: values?.count ?? 0,
                                x: values?.first ?? .nan, y: values?.last ?? .nan)
            }
            let shape = FaberActionShape(op: op.wireTag, reference: ref != nil, valid_ref: ref.map(isElementRef) ?? false,
                target: target != nil, empty_target: target?.isEmpty == true, text: text != nil, key: key != nil,
                empty_key: key?.isEmpty == true, duration: durationMs != nil,
                norm: pair(norm), xy: pair(xy), end: pair(endXY), delta: pair(delta))
            switch faber_action_shape_v1(shape) {
            case 0: break
            case 1: throw AgentContractError.invalid("invalid or ambiguous action target")
            case 2: throw AgentContractError.invalid("unexpected argument for \(op.rawValue)")
            default: throw AgentContractError.invalid("missing argument for \(op.rawValue)")
            }
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            try self.init(
                op: c.decode(Operation.self, forKey: .op), ref: c.decodeIfPresent(String.self, forKey: .ref),
                target: c.decodeIfPresent(String.self, forKey: .target), norm: c.decodeIfPresent([Double].self, forKey: .norm),
                xy: c.decodeIfPresent([Double].self, forKey: .xy), endXY: c.decodeIfPresent([Double].self, forKey: .endXY),
                delta: c.decodeIfPresent([Double].self, forKey: .delta), text: c.decodeIfPresent(String.self, forKey: .text),
                key: c.decodeIfPresent(String.self, forKey: .key), durationMs: c.decodeIfPresent(UInt.self, forKey: .durationMs)
            )
        }
    }

    public struct Expectation: Codable, Hashable, Sendable {
        public let route: String
        public init(route: String) { self.route = route }

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            route = try c.decode(String.self, forKey: .route)
        }
    }

    public let session: String
    public let epoch: UInt64
    public let snapshot, actionId: String
    public let action: Action
    public let expect: Expectation?
    public let timeoutMs: UInt
    public let thenInspect: Bool?
    /// Optional execution mode (`"fast"` skips double-bracket SSIM/3x DOM walks; `"evidence"` preserves strict verification).
    public let mode: String?

    public init(session: String, epoch: UInt64, snapshot: String, actionId: String, action: Action,
                expect: Expectation? = nil, timeoutMs: UInt, thenInspect: Bool? = nil, mode: String? = nil) throws {
        guard faber_snapshot_v1(!session.isEmpty && !snapshot.isEmpty && !actionId.isEmpty, timeoutMs > 0, false, false) else {
            throw AgentContractError.invalid("missing action identity or timeout")
        }
        if let mode, mode != "fast", mode != "evidence" {
            throw AgentContractError.invalid("act mode must be 'fast' or 'evidence'")
        }
        self.session = session
        self.epoch = epoch
        self.snapshot = snapshot
        self.actionId = actionId
        self.action = action
        self.expect = expect
        self.timeoutMs = timeoutMs
        self.thenInspect = thenInspect
        self.mode = mode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            session: c.decode(String.self, forKey: .session), epoch: c.decode(UInt64.self, forKey: .epoch),
            snapshot: c.decode(String.self, forKey: .snapshot), actionId: c.decode(String.self, forKey: .actionId),
            action: c.decode(Action.self, forKey: .action), expect: c.decodeIfPresent(Expectation.self, forKey: .expect),
            timeoutMs: c.decode(UInt.self, forKey: .timeoutMs), thenInspect: c.decodeIfPresent(Bool.self, forKey: .thenInspect),
            mode: c.decodeIfPresent(String.self, forKey: .mode)
        )
    }
}

/// Only acknowledged actions produce receipts. An unknown outcome is an AgentFailure.
public struct ActReceipt: Codable, Hashable, Sendable {
    public enum Dispatch: String, Codable, Sendable { case sent, rejected }
    public enum Effect: String, Codable, Sendable { case verified, unverified, failed }
    public enum Settle: String, Codable, Sendable { case stable, timeout }

    public let session: String
    public let epoch: UInt64
    public let snapshot, actionId: String
    public let dispatch: Dispatch
    public let effect: Effect
    public let settle: Settle
    public let routeObserved: String?
    public let observation: InspectObservation?
    public let effectOutcome: String?

    public init(session: String, epoch: UInt64, snapshot: String, actionId: String, dispatch: Dispatch,
                effect: Effect, settle: Settle, routeObserved: String? = nil,
                observation: InspectObservation? = nil, effectOutcome: String? = nil) throws {
        guard faber_receipt_v1(!session.isEmpty && !snapshot.isEmpty && !actionId.isEmpty,
              dispatch == .rejected, effect == .verified, observation.map { $0.session == session } ?? true) else {
            throw AgentContractError.invalid("invalid receipt identity or contradictory action outcome")
        }
        self.session = session
        self.epoch = epoch
        self.snapshot = snapshot
        self.actionId = actionId
        self.dispatch = dispatch
        self.effect = effect
        self.settle = settle
        self.routeObserved = routeObserved
        self.observation = observation
        self.effectOutcome = effectOutcome
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            session: c.decode(String.self, forKey: .session), epoch: c.decode(UInt64.self, forKey: .epoch),
            snapshot: c.decode(String.self, forKey: .snapshot), actionId: c.decode(String.self, forKey: .actionId),
            dispatch: c.decode(Dispatch.self, forKey: .dispatch), effect: c.decode(Effect.self, forKey: .effect),
            settle: c.decode(Settle.self, forKey: .settle), routeObserved: c.decodeIfPresent(String.self, forKey: .routeObserved),
            observation: c.decodeIfPresent(InspectObservation.self, forKey: .observation),
            effectOutcome: c.decodeIfPresent(String.self, forKey: .effectOutcome)
        )
    }
}

/// Retry policy is fixed by the failure code, including when decoding remote data.
public struct AgentFailure: Error, LocalizedError, Codable, Hashable, Sendable {
    public enum Code: String, Codable, Sendable {
        case staleRef = "STALE_REF"
        case outcomeUnknown = "OUTCOME_UNKNOWN"
    }
    public enum Retry: String, Codable, Sendable { case inspect, never }
    public enum Dispatch: String, Codable, Sendable { case notSent, unknown }
    public enum Effect: String, Codable, Sendable { case unverified, unknown }

    public let code: Code
    public let message: String
    public let actionId: String?
    public let retry: Retry
    public let dispatch: Dispatch
    public let effect: Effect

    public var errorDescription: String? {
        "\(code.rawValue): \(message)"
    }

    public init(code: Code, message: String, actionId: String? = nil) {
        self.code = code
        self.message = message
        self.actionId = actionId
        switch faber_action_retry_v1(code == .staleRef) {
        case 1: (retry, dispatch, effect) = (.inspect, .notSent, .unverified)
        default: (retry, dispatch, effect) = (.never, .unknown, .unknown)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(code: c.decode(Code.self, forKey: .code), message: c.decode(String.self, forKey: .message),
                      actionId: c.decodeIfPresent(String.self, forKey: .actionId))
        guard try c.decode(Retry.self, forKey: .retry) == retry,
              try c.decode(Dispatch.self, forKey: .dispatch) == dispatch,
              try c.decode(Effect.self, forKey: .effect) == effect else {
            throw AgentContractError.invalid("unsafe recovery policy for \(code.rawValue)")
        }
    }
}

extension ActRequest.Action.Operation {
    package var wireTag: UInt8 {
        switch self {
        case .tap: 1
        case .scroll: 2
        case .swipe: 3
        case .type: 4
        case .key: 5
        case .back: 6
        case .wait: 7
        }
    }
}

extension ActReceipt {
    package enum Outcome: UInt8 { case failed, unverified, verified }

    package func outcome(for request: ActRequest) -> Outcome {
        let linked = session == request.session && epoch == request.epoch &&
            snapshot == request.snapshot && actionId == request.actionId &&
            (observation.map { $0.session == session && $0.epoch == epoch } ?? true)
        return Outcome(rawValue: faber_act_result_v1(linked, dispatch == .sent, settle == .stable,
                                                      effect == .failed, effect == .verified)) ?? .failed
    }
}
