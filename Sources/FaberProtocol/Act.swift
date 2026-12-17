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
            let selectors = [ref != nil, target != nil, norm != nil, xy != nil].filter { $0 }.count
            let pairs = [norm, xy, endXY, delta].compactMap { $0 }
            guard selectors <= 1, ref.map(isElementRef) != false, target?.isEmpty != true,
                  pairs.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }),
                  norm?.allSatisfy({ (0...1).contains($0) }) != false else {
                throw AgentContractError.invalid("invalid or ambiguous action target")
            }
            // Reject extraneous arguments as well as missing ones. For example,
            // a malformed type command must never send text to the focused field.
            guard selectors == 0 || [.tap, .type, .swipe, .scroll].contains(op),
                  endXY == nil || op == .swipe, delta == nil || op == .scroll,
                  text == nil || op == .type, key == nil || op == .key,
                  durationMs == nil || op == .swipe || op == .wait else {
                throw AgentContractError.invalid("unexpected argument for \(op.rawValue)")
            }
            let valid = switch op {
            case .tap: selectors == 1
            case .type: text != nil
            case .key: key?.isEmpty == false
            case .swipe: xy != nil && endXY != nil
            case .scroll: delta != nil
            case .back: true
            case .wait: durationMs != nil
            }
            guard valid else { throw AgentContractError.invalid("missing argument for \(op.rawValue)") }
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

    public init(session: String, epoch: UInt64, snapshot: String, actionId: String, action: Action,
                expect: Expectation? = nil, timeoutMs: UInt, thenInspect: Bool? = nil) throws {
        guard !session.isEmpty, !snapshot.isEmpty, !actionId.isEmpty, timeoutMs > 0 else {
            throw AgentContractError.invalid("missing action identity or timeout")
        }
        self.session = session
        self.epoch = epoch
        self.snapshot = snapshot
        self.actionId = actionId
        self.action = action
        self.expect = expect
        self.timeoutMs = timeoutMs
        self.thenInspect = thenInspect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            session: c.decode(String.self, forKey: .session), epoch: c.decode(UInt64.self, forKey: .epoch),
            snapshot: c.decode(String.self, forKey: .snapshot), actionId: c.decode(String.self, forKey: .actionId),
            action: c.decode(Action.self, forKey: .action), expect: c.decodeIfPresent(Expectation.self, forKey: .expect),
            timeoutMs: c.decode(UInt.self, forKey: .timeoutMs), thenInspect: c.decodeIfPresent(Bool.self, forKey: .thenInspect)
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

    public init(session: String, epoch: UInt64, snapshot: String, actionId: String, dispatch: Dispatch,
                effect: Effect, settle: Settle, routeObserved: String? = nil, observation: InspectObservation? = nil) throws {
        guard !session.isEmpty, !snapshot.isEmpty, !actionId.isEmpty,
              dispatch != .rejected || effect != .verified,
              observation == nil || observation?.session == session else {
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
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            session: c.decode(String.self, forKey: .session), epoch: c.decode(UInt64.self, forKey: .epoch),
            snapshot: c.decode(String.self, forKey: .snapshot), actionId: c.decode(String.self, forKey: .actionId),
            dispatch: c.decode(Dispatch.self, forKey: .dispatch), effect: c.decode(Effect.self, forKey: .effect),
            settle: c.decode(Settle.self, forKey: .settle), routeObserved: c.decodeIfPresent(String.self, forKey: .routeObserved),
            observation: c.decodeIfPresent(InspectObservation.self, forKey: .observation)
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
        switch code {
        case .staleRef: (retry, dispatch, effect) = (.inspect, .notSent, .unverified)
        case .outcomeUnknown: (retry, dispatch, effect) = (.never, .unknown, .unknown)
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
