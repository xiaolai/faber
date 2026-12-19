#if FABER_RUST_CORE
import FaberRust
#endif

/// Value adapter for the shared reducer. Re-evaluate after each await.
struct ReviewSessionPolicy {
    let preview: Bool
    let enable: Bool
    let leave: Bool
    let select: Bool
    let pin: Bool
    let save: Bool
    let reuse: Bool
    let changeAccess: Bool
    let keepHold: Bool
    let useHeld: Bool
    let earlier: Bool
    let install: Bool
    let reload: Bool
    let acceptPage: Bool
    let remove: Bool
    let accept: Bool
    let opened: Bool
    init(revoked: Bool,
         opening: Bool,
         online: Bool,
         connectedBuild: Bool,
         busy: Bool,
         draft: Bool,
         hasFrame: Bool,
         newer: Bool,
         held: Bool,
         earlier: Bool,
         cancelled: Bool = false,
         selected: Bool = false,
         moved: Bool = false,
         expired: Bool = false,
         note: Bool = false,
         sameMark: Bool = false,
         denied: Bool = false,
         ok: Bool = false,
         gap: Bool = false) {
        #if FABER_RUST_CORE
        let p = faber_review_session_v1(
            FaberReviewSessionState(
                revoked: revoked ? 1 : 0,
                opening: opening ? 1 : 0,
                online: online ? 1 : 0,
                connected_build: connectedBuild ? 1 : 0,
                busy: busy ? 1 : 0,
                draft: draft ? 1 : 0,
                has_frame: hasFrame ? 1 : 0,
                newer: newer ? 1 : 0,
                held: held ? 1 : 0,
                earlier: earlier ? 1 : 0),
            FaberReviewSessionInput(
                cancelled: cancelled ? 1 : 0,
                selected: selected ? 1 : 0,
                moved: moved ? 1 : 0,
                expired: expired ? 1 : 0,
                note: note ? 1 : 0,
                same_mark: sameMark ? 1 : 0,
                denied: denied ? 1 : 0,
                ok: ok ? 1 : 0,
                gap: gap ? 1 : 0))
        preview = p.preview == 1
        enable = p.enable == 1
        leave = p.leave == 1
        select = p.select == 1
        pin = p.pin == 1
        save = p.save == 1
        reuse = p.reuse == 1
        changeAccess = p.change_access == 1
        keepHold = p.keep_hold == 1
        useHeld = p.use_held == 1
        self.earlier = p.earlier == 1
        install = p.install == 1
        reload = p.reload == 1
        acceptPage = p.accept_page == 1
        remove = p.remove == 1
        accept = p.accept == 1
        opened = p.opened == 1
        #else
        preview = !revoked && !opening && !online
        enable = preview && connectedBuild
        leave = !busy && !draft
        select = leave && !revoked
        pin = !revoked && online && hasFrame && !busy
        save = pin && note
        reuse = save && sameMark
        changeAccess = select && online
        keepHold = !revoked && newer
        useHeld = !revoked && held
        self.earlier = !revoked && earlier && online
        install = !revoked && !cancelled && !draft && selected
        reload = !revoked && (moved || expired)
        remove = !revoked && denied
        accept = !revoked && !denied && ok
        acceptPage = accept && !moved
        opened = opening && (accept || (!revoked && gap && !denied))
        #endif
    }
}
