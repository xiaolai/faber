import FaberRust
import Foundation

/// Swift bridge over the proved Rattle T2-3 kernel `faber_t2_authority_eval_v1` (`op: 0..=8`).
///
/// Centralizes host isolation authority, non-sticky `allowHostWindow` reset, lease lifecycle
/// transitions, overflow-safe resource reservation, wall-projection commit semantics,
/// idempotent CAS verification, and absorbing `SEALED` review transitions.
public enum SessionAuthorityKernel {
    public enum TargetKind: UInt64, Sendable {
        case guest = 0
        case remote = 1
        case hostBound = 2
        case guestMissing = 3
    }

    public enum HostDecision: UInt64, Sendable {
        case deny = 0
        case guest = 1
        case remote = 2
        case host = 3
    }

    /// `op: 0` — Sub-machine A: host isolation decision.
    /// Sticky `sessionMetaAllowHost` can NEVER elevate a `hostBound` request without `reqExplicitHostConsent`.
    public static func hostAuthorityDecision(
        opMutates: Bool,
        targetKind: TargetKind,
        sessionMetaAllowHost: Bool,
        reqExplicitHostConsent: Bool,
        authorityPermits: Bool = true,
        currentGen: UInt64 = 1,
        reqGen: UInt64 = 1,
        revoked: Bool = false
    ) -> HostDecision {
        let code = faber_t2_authority_eval_v1(FaberT2AuthorityInput(
            op: 0,
            a0: opMutates ? 1 : 0,
            a1: targetKind.rawValue,
            a2: sessionMetaAllowHost ? 1 : 0,
            a3: reqExplicitHostConsent ? 1 : 0,
            a4: authorityPermits ? 1 : 0,
            a5: currentGen,
            a6: reqGen,
            a7: revoked ? 1 : 0
        ))
        return HostDecision(rawValue: code) ?? .deny
    }

    /// `op: 1` — Non-sticky `allowHostWindow` reset invariant.
    public static func nextSessionAllowHost(
        prevMetaAllowHost: Bool,
        reqExplicitHostConsent: Bool
    ) -> Bool {
        faber_t2_authority_eval_v1(FaberT2AuthorityInput(
            op: 1,
            a0: prevMetaAllowHost ? 1 : 0,
            a1: reqExplicitHostConsent ? 1 : 0,
            a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
        )) == 1
    }

    /// `op: 2` — Exact lease expiry boundary (`nowTs >= expiresAt`).
    public static func isLeaseExpired(nowTs: UInt64, expiresAt: UInt64) -> Bool {
        faber_t2_authority_eval_v1(FaberT2AuthorityInput(
            op: 2,
            a0: nowTs,
            a1: expiresAt,
            a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
        )) == 1
    }

    /// `op: 3` — Single-writer lease lifecycle transition.
    public static func leaseTransition(
        state: UInt64,
        op: UInt64,
        ownerMatches: Bool,
        genMatches: Bool,
        nowTs: UInt64,
        expiresAt: UInt64,
        hasActiveWriter: Bool,
        wallProjOk: Bool = true
    ) -> UInt64 {
        faber_t2_authority_eval_v1(FaberT2AuthorityInput(
            op: 3,
            a0: state,
            a1: op,
            a2: ownerMatches ? 1 : 0,
            a3: genMatches ? 1 : 0,
            a4: nowTs,
            a5: expiresAt,
            a6: hasActiveWriter ? 1 : 0,
            a7: wallProjOk ? 1 : 0
        ))
    }

    /// `op: 4` — Overflow-free resource reservation (`0` invalid, `1` insufficient, `2` ok).
    public static func resourceReserve(
        capacity: UInt64,
        reserved: UInt64,
        allocated: UInt64,
        request: UInt64
    ) -> UInt64 {
        faber_t2_authority_eval_v1(FaberT2AuthorityInput(
            op: 4,
            a0: capacity,
            a1: reserved,
            a2: allocated,
            a3: request,
            a4: 0, a5: 0, a6: 0, a7: 0
        ))
    }

    /// `op: 5` — Wall JSON projection failure never rolls back a committed DB session transition.
    public static func wallProjCommitState(
        dbCommitted: Bool,
        dbNextState: UInt64,
        wallProjOk: Bool
    ) -> UInt64 {
        faber_t2_authority_eval_v1(FaberT2AuthorityInput(
            op: 5,
            a0: dbCommitted ? 1 : 0,
            a1: dbNextState,
            a2: wallProjOk ? 1 : 0,
            a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
        ))
    }

    /// `op: 6` — Idempotent CAS gate.
    public static func casIdempotencyGate(
        keySeen: Bool,
        prevState: UInt64,
        inputDigestMatches: Bool,
        dryRun: Bool,
        baseRev: UInt64,
        currentRev: UInt64
    ) -> UInt64 {
        faber_t2_authority_eval_v1(FaberT2AuthorityInput(
            op: 6,
            a0: keySeen ? 1 : 0,
            a1: prevState,
            a2: inputDigestMatches ? 1 : 0,
            a3: dryRun ? 1 : 0,
            a4: baseRev,
            a5: currentRev,
            a6: 0, a7: 0
        ))
    }

    /// `op: 7` — CAS commit verification.
    public static func casCommitVerify(
        candidateExists: Bool,
        storedDigestTag: UInt64,
        computedDigestTag: UInt64,
        receiptDigestTag: UInt64,
        externalAtomic: Bool
    ) -> UInt64 {
        faber_t2_authority_eval_v1(FaberT2AuthorityInput(
            op: 7,
            a0: candidateExists ? 1 : 0,
            a1: storedDigestTag,
            a2: computedDigestTag,
            a3: receiptDigestTag,
            a4: externalAtomic ? 1 : 0,
            a5: 0, a6: 0, a7: 0
        ))
    }

    /// `op: 8` — Absorbing `SEALED` review state machine.
    public static func reviewSealTransition(
        curState: UInt64,
        event: UInt64,
        blockingUnresolved: UInt64,
        blockingWaivedUnauth: UInt64,
        nextFindingId: UInt64,
        lastFindingId: UInt64
    ) -> UInt64 {
        faber_t2_authority_eval_v1(FaberT2AuthorityInput(
            op: 8,
            a0: curState,
            a1: event,
            a2: blockingUnresolved,
            a3: blockingWaivedUnauth,
            a4: nextFindingId,
            a5: lastFindingId,
            a6: 0, a7: 0
        ))
    }
}
