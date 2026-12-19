import FaberRust

/// Transport-free adapter. Stages describe completed RPCs. Effects describe
/// the single next operation that the native client may perform.
package enum WorkbenchEffects {
    package enum SyncStage: UInt8 { case enter, listed, visiting, inspected, finished }
    package enum Sync: UInt8 { case finish, list, capabilities, visit, inspect, pins }
    package enum Stage: UInt8 { case started, subscribed, stopped, provisioned, probed }
    package enum Effect: UInt8 {
        case discard, attach, inspect, detach, restart, reconcile, probe, online, offline, failed
    }

    package static func next(_ stage: SyncStage, current: Bool, more: Bool, ready: Bool) -> Sync {
        Sync(rawValue: faber_sync_next_v1(stage.rawValue, current, more, ready)) ?? .finish
    }

    package static func after(_ stage: Stage, current: Bool, valid: Bool = true, ok: Bool,
                              restart: Bool = false, bound: Bool = false) -> Effect {
        Effect(rawValue: faber_lifecycle_v1(stage.rawValue, current, valid, ok, restart, bound)) ?? .discard
    }

    package static func failure(code: Int, desktop: Bool, known: Bool) -> String? {
        switch faber_runtime_failure_v1(code == -32005, code == -32003, desktop, known) {
        case 1: "INCOMPATIBLE"
        case 2: "UNKNOWN"
        default: nil
        }
    }
}
