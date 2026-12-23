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
        let res = faber_parity_workflow_v2(FaberParityWorkflowInput(
            op: 0, action: op.rawValue, stage: stage.rawValue,
            b0: known, b1: busy, b2: bound, b3: failed, b4: false, b5: false
        ))
        return Effect(rawValue: res) ?? .abort
    }

    package enum Cell: UInt8 { case skip, reject, desktop, explicit }
    package static func cell(selected: Bool, admitted: Bool, viewport: Bool) -> Cell {
        let res = faber_parity_workflow_v2(FaberParityWorkflowInput(
            op: 1, action: 0, stage: 0,
            b0: selected, b1: admitted, b2: viewport, b3: false, b4: false, b5: false
        ))
        return Cell(rawValue: res) ?? .reject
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
        let res = faber_parity_workflow_v2(FaberParityWorkflowInput(
            op: 2, action: code, stage: 0,
            b0: exists, b1: closing, b2: other, b3: problem, b4: started, b5: resize
        ))
        return Dispatch(rawValue: res) ?? .reuse
    }

    package static func refresh(archived: Bool, working: Bool, pending: Bool, attached: Bool,
                                live: Bool, pinned: Bool) -> ParityOp? {
        switch faber_parity_workflow_v2(FaberParityWorkflowInput(
            op: 3, action: 0, stage: 0,
            b0: archived, b1: working, b2: pending, b3: attached, b4: live, b5: pinned
        )) {
        case 1: return .status
        case 2: return .capture
        default: return nil
        }
    }
}
