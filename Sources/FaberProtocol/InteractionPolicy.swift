import FaberRust

public enum InteractionPolicy {
    public static func allowsInput(sessionMatches: Bool, frameMatches: Bool, inputMatches: Bool) -> Bool {
        faber_observation_input_allowed_v1(sessionMatches ? 1 : 0, frameMatches ? 1 : 0, inputMatches ? 1 : 0) == 1
    }

    public static func allowsHost(optedIn: Bool) -> Bool {
        faber_host_allowed_v1(optedIn ? 1 : 0) == 1
    }
}

extension InteractionPolicy {
    /// Each newly installed target starts an independent observation sequence.
    package struct Route {
        package enum Action: UInt8 {
            case launch = 1, capture, inspect, pin, fix, reverify, clear, fail, evict, reset
        }

        private var stage: UInt8 = 0

        package init() {}

        package mutating func advance(_ action: Action) -> Action? {
            let step = faber_route_step_v1(0, stage, action.rawValue)
            guard step.accepted == 1, let next = Action(rawValue: step.next_action) else { return nil }
            stage = step.stage
            return next
        }
    }
}

extension InteractionPolicy {
    package static func completed(planned: Int, received: Int, problems: Int, stopped: Bool) -> Bool {
        faber_live_finish_v1(UInt64(planned), UInt64(received), UInt64(problems), stopped)
    }

    package static func confirmed(identity: Bool, stable: Bool, observed: Bool, matches: Bool) -> Bool {
        faber_live_confirmed_v1(identity, stable, observed, matches)
    }

    package static func unverified(_ names: [String], fields: [String: JSONValue],
                                   observation: InspectObservation, identity: Bool, settings: [String: String]) -> [String] {
        return names.filter { name in
            let observed = settings[name]
            let matches: Bool
            if name == "textScale", let observed, let scale = Double(observed), scale.isFinite, scale > 0 {
                matches = scale == (try? fields[name]?.decode(Double.self))
            } else if ["locale", "contrast", "fixture", "theme"].contains(name), let observed, !observed.isEmpty {
                matches = fields[name] == .string(observed)
            } else {
                matches = false
            }
            return !confirmed(identity: identity, stable: observation.isGradable, observed: observed != nil, matches: matches)
        }
    }
}
