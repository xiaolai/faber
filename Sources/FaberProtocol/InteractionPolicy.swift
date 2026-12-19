import FaberRust

public enum InteractionPolicy {
    public static func allowsInput(sessionMatches: Bool, frameMatches: Bool, inputMatches: Bool) -> Bool {
        faber_observation_input_allowed_v1(sessionMatches ? 1 : 0, frameMatches ? 1 : 0, inputMatches ? 1 : 0) == 1
    }

    public static func allowsHost(optedIn: Bool) -> Bool {
        faber_host_allowed_v1(optedIn ? 1 : 0) == 1
    }
}
