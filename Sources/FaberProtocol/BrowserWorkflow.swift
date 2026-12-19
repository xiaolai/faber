import FaberRust

/// Decisions shared by the web control plane, daemon and board presenter.
package enum BrowserWorkflow {
    package enum Operation: UInt8 { case up, matrix, down, set, inspect, act }
    package enum Stage: UInt8 { case start, opened, inspected }
    package enum Effect: UInt8 {
        case unknown, busy, needsInspect, open, inspect, publish, close, edit, dispatch, cleanup, abort
    }

    package static func step(_ op: Operation, known: Bool = false, busy: Bool = false, bound: Bool = false,
                             after stage: Stage = .start, failed: Bool = false) -> Effect {
        return Effect(rawValue: faber_parity_web_v1(op.rawValue, known, busy, bound, stage.rawValue, failed)) ?? .abort
    }

    package enum Cell: UInt8 { case skip, reject, desktop, explicit }
    package static func cell(selected: Bool, admitted: Bool, viewport: Bool) -> Cell {
        return Cell(rawValue: faber_parity_cell_v1(selected, admitted, viewport)) ?? .reject
    }

    package enum Dispatch: UInt8 { case perform, reuse, retry, capture }
    package static func dispatch(_ action: ParityAction, exists: Bool, closing: Bool, other: Bool,
                                 problem: Bool, started: Bool, resize: Bool) -> Dispatch {
        let code: UInt8 = switch action {
        case .open: 0
        case .navigate: 1
        case .reload: 2
        case .scroll: 3
        case .capture: 4
        case .close: 5
        }
        return Dispatch(rawValue: faber_parity_column_v1(code, exists, closing, other, problem, started, resize)) ?? .reuse
    }

    package static func refresh(archived: Bool, working: Bool, pending: Bool, attached: Bool,
                                live: Bool, pinned: Bool) -> ParityOp? {
        switch faber_parity_refresh_v1(archived, working, pending, attached, live, pinned) {
        case 1: return .status
        case 2: return .capture
        default: return nil
        }
    }
}
