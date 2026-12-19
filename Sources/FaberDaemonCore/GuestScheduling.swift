#if !FABER_APP_STORE
#if FABER_RUST_CORE
import FaberRust
#endif

/// Translation at the durable lease boundary. The standalone Swift build is
/// the reference implementation. A malformed linked decision fails closed.
enum GuestScheduling {
    typealias State = GuestReservationStore.ReservationState
    enum Cancel: UInt8 { case terminal, withdraw, request }
    enum Exit: UInt8 {
        case retain, release, cancel, releaseHost, cancelHost
        var state: State {
            switch self {
            case .retain: .unverified
            case .release, .releaseHost: .released
            case .cancel, .cancelHost: .cancelled
            }
        }
        var releaseHostIfIdle: Bool { self == .releaseHost || self == .cancelHost }
    }
    enum Stage: UInt8 { case waiting, shortage, lost, contended, promoted }
    enum Queue: UInt8 { case skip, attempt, fence, discard, admit, admitAndFence }

    private static let invalid = GuestReservationStore.Failure.invalidRecord("Invalid guest scheduling decision")

    #if FABER_RUST_CORE
    private static let states: [State] = [
        .queued, .reserving, .running, .paused, .suspended, .unverified, .reprobeRequired, .cancelled, .released
    ]

    private static func code(_ state: State) throws -> UInt8 {
        guard let index = states.firstIndex(of: state) else { throw invalid }
        return UInt8(index)
    }
    #endif

    static func recover(_ state: State, web: Bool, zero: Bool, cancelled: Bool,
                        probe: () -> LiveProcessStatus) throws -> State {
        #if FABER_RUST_CORE
        let raw = try code(state)
        func decide(_ signal: UInt8) -> UInt8 {
            faber_recover_v1(raw, web ? 1 : 0, zero ? 1 : 0, signal, cancelled ? 1 : 0)
        }
        var next = decide(0)
        if next == 9 {
            switch probe() {
            case .alive: next = decide(1)
            case .unknown: next = decide(2)
            case .exited: next = decide(3)
            }
        }
        guard states.indices.contains(Int(next)) else { throw invalid }
        return states[Int(next)]
        #else
        guard state.holdsResources else { return state }
        if web && (state == .reprobeRequired || zero) { return .reprobeRequired }
        if state == .paused || state == .suspended { return state }
        switch probe() {
        case .alive: return .running
        case .unknown: return .unverified
        case .exited: return cancelled ? .cancelled : .released
        }
        #endif
    }

    static func cancel(_ state: State) throws -> Cancel {
        #if FABER_RUST_CORE
        guard let result = Cancel(rawValue: faber_cancel_v1(try code(state))) else { throw invalid }
        return result
        #else
        return state == .queued ? .withdraw : state.holdsResources ? .request : .terminal
        #endif
    }

    static func exit(verified: Bool, cancelled: Bool, release: Bool, queued: Bool, occupied: Bool) throws -> Exit {
        #if FABER_RUST_CORE
        let value = faber_exit_v1(verified ? 1 : 0, cancelled ? 1 : 0, release ? 1 : 0, queued ? 1 : 0, occupied ? 1 : 0)
        guard let result = Exit(rawValue: value) else { throw invalid }
        return result
        #else
        guard verified else { return .retain }
        if release && !queued && !occupied { return cancelled ? .cancelHost : .releaseHost }
        return cancelled ? .cancel : .release
        #endif
    }

    static func queue(_ stage: Stage, foreground: Bool, blocked: Bool, cancelled: Bool) throws -> Queue {
        #if FABER_RUST_CORE
        let value = faber_queue_v1(stage.rawValue, foreground ? 1 : 0, blocked ? 1 : 0, cancelled ? 1 : 0)
        guard let result = Queue(rawValue: value) else { throw invalid }
        return result
        #else
        switch stage {
        case .waiting: return cancelled || (foreground && blocked) ? .skip : .attempt
        case .shortage: return foreground ? .fence : .skip
        case .lost: return .discard
        case .contended: return .fence
        case .promoted: return foreground ? .admitAndFence : .admit
        }
        #endif
    }
}
#endif
