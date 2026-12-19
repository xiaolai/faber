#if !FABER_APP_STORE
#if FABER_RUST_CORE
import FaberRust
#endif
import FaberProtocol

#if FABER_RUST_CORE
private extension ReviewOp {
    var historyCode: UInt32 {
        switch self {
        case .open: UInt32(FABER_HISTORY_OPEN)
        case .observe: UInt32(FABER_HISTORY_OBSERVE)
        case .follow: UInt32(FABER_HISTORY_FOLLOW)
        case .stop, .unfollow: UInt32(FABER_HISTORY_STOP)
        case .revokeAccess: UInt32(FABER_HISTORY_REVOKE)
        case .deliver: UInt32(FABER_HISTORY_DELIVER)
        case .claim, .renew, .release, .reply, .mark: UInt32(FABER_HISTORY_ISSUE)
        default: 0
        }
    }
}
#endif

/// Facts are collected in the commit transaction, including a fresh head read
/// after the potentially slow file capture. Swift retains the opaque identifiers.
struct ReviewHistoryPlan {
    let following, foreground, revoked, refreshActivity, insertRevision, appendEvent: Bool
    let sequence: Int

    init(_ request: ReviewRequest, current: ReviewOutput, original: ReviewOutput,
         isNew: Bool = false, automatic: Bool = false, head: ReviewRevision? = nil,
         capturedDigest: String? = nil, failure: ReviewFailure? = nil) throws {
        let problemChanged = current.problem != failure?.receipt.message
        let sameHead = current.revisionId == original.revisionId
        let duplicate = capturedDigest != nil && head?.digest == capturedDigest
        let prior = head?.sequence ?? 0
        guard prior >= 0 else { throw ReviewFailure.invalid }
        let conflict = ReviewFailure.conflict("The selected output changed during capture.")
        #if FABER_RUST_CORE
        let plan = faber_review_history_v1(FaberHistoryInput(
            sequence: UInt64(prior), op: request.op.historyCode,
            following: current.following ? 1 : 0, foreground: current.foregroundOnly == true ? 1 : 0,
            requested_following: request.following == false ? 0 : 1,
            requested_foreground: request.foreground == true ? 1 : 0, is_new: isNew ? 1 : 0,
            automatic: automatic ? 1 : 0, same_head: sameHead ? 1 : 0,
            capture_ok: capturedDigest == nil ? 0 : 1, same_digest: duplicate ? 1 : 0,
            problem_changed: problemChanged ? 1 : 0))
        switch Int(plan.status) {
        case FABER_HISTORY_OK: break
        case FABER_HISTORY_CONFLICT: throw conflict
        case FABER_HISTORY_GAP: throw failure ?? ReviewFailure.gap
        default: throw ReviewFailure.invalid
        }
        guard let next = Int(exactly: plan.sequence) else { throw ReviewFailure.invalid }
        sequence = next
        following = plan.following == 1
        foreground = plan.foreground == 1
        revoked = plan.revoked == 1
        refreshActivity = plan.refresh_activity == 1
        insertRevision = plan.insert_revision == 1
        appendEvent = plan.append_event == 1
        #else
        guard sameHead, !automatic || current.following else { throw conflict }
        if isNew, let failure { throw failure }
        switch request.op {
        case .open:
            following = request.following ?? true
            let persistent = !isNew && original.following && original.foregroundOnly != true
            foreground = request.foreground == true && !persistent
        case .follow:
            following = true
            foreground = request.foreground == true
        case .observe:
            following = current.following
            foreground = current.foregroundOnly == true
        default:
            following = false
            foreground = current.foregroundOnly == true
        }
        revoked = request.op == .revokeAccess
        refreshActivity = following && foreground
        insertRevision = capturedDigest != nil && !duplicate
        guard !insertRevision || prior < Int.max else { throw ReviewFailure.invalid }
        sequence = prior + (insertRevision ? 1 : 0)
        appendEvent = !automatic || insertRevision || problemChanged
        #endif
    }

    func apply(to output: inout ReviewOutput) {
        output.following = following
        output.foregroundOnly = foreground ? true : nil
    }
}

struct ReviewReceiptPlan {
    let cursor: Int
    let includeOutput, includeRevision, saveOperation: Bool
    init(_ op: ReviewOp, cursor: Int, append: Bool, automatic: Bool) throws {
        guard cursor >= 0 else { throw ReviewFailure.invalid }
        #if FABER_RUST_CORE
        let plan = faber_review_receipt_v1(UInt64(cursor), op.historyCode, append ? 1 : 0, automatic ? 1 : 0)
        guard plan.status == FABER_HISTORY_OK, let next = Int(exactly: plan.cursor) else { throw ReviewFailure.invalid }
        self.cursor = next
        includeOutput = plan.include_output == 1
        includeRevision = plan.include_revision == 1
        saveOperation = plan.save_operation == 1
        #else
        guard !append || cursor < Int.max else { throw ReviewFailure.invalid }
        self.cursor = cursor + (append ? 1 : 0)
        includeOutput = op != .revokeAccess
        includeRevision = op != .deliver && includeOutput
        saveOperation = !automatic
        #endif
    }
}
#endif
