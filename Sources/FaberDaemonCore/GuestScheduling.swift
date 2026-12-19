#if !FABER_APP_STORE
import FaberRust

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

    private static let states: [State] = [
        .queued, .reserving, .running, .paused, .suspended, .unverified, .reprobeRequired, .cancelled, .released
    ]

    private static func code(_ state: State) throws -> UInt8 {
        guard let index = states.firstIndex(of: state) else { throw invalid }
        return UInt8(index)
    }

    static func recover(_ state: State, web: Bool, zero: Bool, cancelled: Bool,
                        probe: () -> LiveProcessStatus) throws -> State {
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
    }

    static func cancel(_ state: State) throws -> Cancel {
        guard let result = Cancel(rawValue: faber_cancel_v1(try code(state))) else { throw invalid }
        return result
    }

    static func exit(verified: Bool, cancelled: Bool, release: Bool, queued: Bool, occupied: Bool) throws -> Exit {
        let value = faber_exit_v1(verified ? 1 : 0, cancelled ? 1 : 0, release ? 1 : 0, queued ? 1 : 0, occupied ? 1 : 0)
        guard let result = Exit(rawValue: value) else { throw invalid }
        return result
    }

    static func queue(_ stage: Stage, foreground: Bool, blocked: Bool, cancelled: Bool) throws -> Queue {
        let value = faber_queue_v1(stage.rawValue, foreground ? 1 : 0, blocked ? 1 : 0, cancelled ? 1 : 0)
        guard let result = Queue(rawValue: value) else { throw invalid }
        return result
    }

    enum Effect: UInt8 {
        case start, disk, invalidate, invoke, suspend, reserveRAM, reserveLease
        case beginResume, confirmLaunch, finishResume, undoLedger, undoLease
        case undoRAM, done, failed, unverified, invalidState
    }
    enum Outcome: UInt8 { case success, failure, uncertain }

    static func checkpoint(_ op: CheckpointOperation, status: String, after step: Effect = .start,
                           outcome: Outcome = .success) throws -> Effect {
        let code: UInt8 = switch op {
        case .snapshot: 0
        case .restore: 1
        case .suspend: 2
        case .resume: 3
        }
        let state: UInt8 = status == "running" ? 0 : status == "suspended" ? 1 : 2
        let raw = faber_checkpoint_step_v1(code, state, step.rawValue, outcome.rawValue)
        guard let result = Effect(rawValue: raw), result != .start else { throw invalid }
        return result
    }
}
#endif
