#if FABER_RUST_CORE
import FaberRust
#endif

/// Decisions shared by the web control plane, daemon and board presenter.
package enum BrowserWorkflow {
    package enum Operation: UInt8 { case up, matrix, down, set, inspect, act }
    package enum Stage: UInt8 { case start, opened, inspected }
    package enum Effect: UInt8 {
        case unknown, busy, needsInspect, open, inspect, publish, close, edit, dispatch, cleanup, abort
    }

    package static func step(_ op: Operation, known: Bool = false, busy: Bool = false, bound: Bool = false,
                             after stage: Stage = .start, failed: Bool = false) -> Effect {
        #if FABER_RUST_CORE
        return Effect(rawValue: faber_parity_web_v1(op.rawValue, known, busy, bound, stage.rawValue, failed)) ?? .abort
        #else
        switch stage {
        case .start:
            if busy { return .busy }
            if op == .up || op == .matrix { return .open }
            guard known else { return .unknown }
            switch op {
            case .down: return .close
            case .set: return .edit
            case .inspect: return .inspect
            case .act: return bound ? .dispatch : .needsInspect
            default: return .abort
            }
        case .opened:
            guard !failed, op == .up || op == .matrix else { return .abort }
            return op == .matrix ? .inspect : .publish
        case .inspected:
            guard op == .matrix || op == .inspect else { return .abort }
            return failed ? (op == .matrix ? .cleanup : .abort) : .publish
        }
        #endif
    }

    package enum Cell: UInt8 { case skip, reject, desktop, explicit }
    package static func cell(selected: Bool, admitted: Bool, viewport: Bool) -> Cell {
        #if FABER_RUST_CORE
        return Cell(rawValue: faber_parity_cell_v1(selected, admitted, viewport)) ?? .reject
        #else
        if !selected { return .skip }
        if !admitted { return .reject }
        return viewport ? .explicit : .desktop
        #endif
    }

    package enum Dispatch: UInt8 { case perform, reuse, retry, capture }
    package static func dispatch(_ action: ParityAction, exists: Bool, closing: Bool, other: Bool,
                                 problem: Bool, started: Bool, resize: Bool) -> Dispatch {
        #if FABER_RUST_CORE
        let code: UInt8 = switch action {
        case .open: 0
        case .navigate: 1
        case .reload: 2
        case .scroll: 3
        case .capture: 4
        case .close: 5
        }
        return Dispatch(rawValue: faber_parity_column_v1(code, exists, closing, other, problem, started, resize)) ?? .reuse
        #else
        if exists {
            if closing ? !problem : other || (problem && (action == .scroll || (action == .capture && !started))) {
                return .reuse
            }
            if problem && (action == .reload || action == .navigate) { return .retry }
        }
        return action == .navigate && resize ? .capture : .perform
        #endif
    }

    package static func refresh(archived: Bool, working: Bool, pending: Bool, attached: Bool,
                                live: Bool, pinned: Bool) -> ParityOp? {
        #if FABER_RUST_CORE
        switch faber_parity_refresh_v1(archived, working, pending, attached, live, pinned) {
        case 1: return .status
        case 2: return .capture
        default: return nil
        }
        #else
        guard !archived, !working, !pending, attached else { return nil }
        return live && !pinned ? .capture : .status
        #endif
    }
}
