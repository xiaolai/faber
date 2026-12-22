use faber_review_core::history::{Change, Failure, Mutation, Observation, Tracking};

#[repr(C)]
pub struct FaberHistoryInput {
    pub sequence: u64,
    pub op: u32,
    pub following: u32,
    pub foreground: u32,
    pub requested_following: u32,
    pub requested_foreground: u32,
    pub is_new: u32,
    pub automatic: u32,
    pub same_head: u32,
    pub capture_ok: u32,
    pub same_digest: u32,
    pub problem_changed: u32,
}

#[derive(Default)]
#[repr(C)]
pub struct FaberHistoryPlan {
    pub sequence: u64,
    pub status: u32,
    pub following: u32,
    pub foreground: u32,
    pub revoked: u32,
    pub refresh_activity: u32,
    pub insert_revision: u32,
    pub append_event: u32,
}

fn operation(op: u32) -> Result<Mutation, Failure> {
    match op {
        1 => Ok(Mutation::Open),
        2 => Ok(Mutation::Observe),
        3 => Ok(Mutation::Follow),
        4 => Ok(Mutation::Stop),
        5 => Ok(Mutation::Revoke),
        6 => Ok(Mutation::Issue),
        7 => Ok(Mutation::Deliver),
        _ => Err(Failure::Invalid),
    }
}
fn bit(n: u32) -> Result<bool, Failure> {
    match n {
        0 => Ok(false),
        1 => Ok(true),
        _ => Err(Failure::Invalid),
    }
}
fn status(error: Failure) -> u32 {
    match error {
        Failure::Invalid => 1,
        Failure::Conflict => 2,
        Failure::Gap => 3,
    }
}

impl TryFrom<FaberHistoryInput> for Change {
    type Error = Failure;
    fn try_from(i: FaberHistoryInput) -> Result<Self, Failure> {
        Ok(Self {
            op: operation(i.op)?,
            current: Tracking {
                following: bit(i.following)?,
                foreground: bit(i.foreground)?,
            },
            requested: Tracking {
                following: bit(i.requested_following)?,
                foreground: bit(i.requested_foreground)?,
            },
            sequence: i.sequence,
            is_new: bit(i.is_new)?,
            automatic: bit(i.automatic)?,
            observation: Observation {
                same_head: bit(i.same_head)?,
                success: bit(i.capture_ok)?,
                same_digest: bit(i.same_digest)?,
                problem_changed: bit(i.problem_changed)?,
            },
        })
    }
}
#[no_mangle]
pub extern "C" fn faber_review_history_v1(input: FaberHistoryInput) -> FaberHistoryPlan {
    match Change::try_from(input).and_then(Change::plan) {
        Ok(p) => FaberHistoryPlan {
            sequence: p.sequence,
            status: 0,
            following: p.tracking.following.into(),
            foreground: p.tracking.foreground.into(),
            revoked: p.revoked.into(),
            refresh_activity: p.refresh_activity.into(),
            insert_revision: p.insert_revision.into(),
            append_event: p.append_event.into(),
        },
        Err(e) => FaberHistoryPlan {
            status: status(e),
            ..Default::default()
        },
    }
}

#[derive(Default)]
#[repr(C)]
pub struct FaberReceiptPlan {
    pub cursor: u64,
    pub status: u32,
    pub include_output: u32,
    pub include_revision: u32,
    pub save_operation: u32,
}
#[no_mangle]
pub extern "C" fn faber_review_receipt_v1(
    cursor: u64,
    op: u32,
    append: u32,
    automatic: u32,
) -> FaberReceiptPlan {
    match operation(op).and_then(|op| op.receipt(cursor, bit(append)?, bit(automatic)?)) {
        Ok(p) => FaberReceiptPlan {
            cursor: p.cursor,
            status: 0,
            include_output: p.include_output.into(),
            include_revision: p.include_revision.into(),
            save_operation: p.save_operation.into(),
        },
        Err(e) => FaberReceiptPlan {
            status: status(e),
            ..Default::default()
        },
    }
}

use faber_review_core::history::session::{Input, Session};
#[repr(C)]
pub struct FaberReviewSessionState {
    pub revoked: u32,
    pub opening: u32,
    pub online: u32,
    pub connected_build: u32,
    pub busy: u32,
    pub draft: u32,
    pub has_frame: u32,
    pub newer: u32,
    pub held: u32,
    pub earlier: u32,
}
#[repr(C)]
pub struct FaberReviewSessionInput {
    pub cancelled: u32,
    pub selected: u32,
    pub moved: u32,
    pub expired: u32,
    pub note: u32,
    pub same_mark: u32,
    pub denied: u32,
    pub ok: u32,
    pub gap: u32,
}
#[repr(C)]
pub struct FaberReviewSessionPlan {
    pub preview: u32,
    pub enable: u32,
    pub leave: u32,
    pub select: u32,
    pub pin: u32,
    pub save: u32,
    pub reuse: u32,
    pub change_access: u32,
    pub keep_hold: u32,
    pub use_held: u32,
    pub earlier: u32,
    pub install: u32,
    pub reload: u32,
    pub accept_page: u32,
    pub remove: u32,
    pub accept: u32,
    pub opened: u32,
}
#[no_mangle]
pub extern "C" fn faber_review_session_v1(
    state: FaberReviewSessionState,
    input: FaberReviewSessionInput,
) -> FaberReviewSessionPlan {
    let state = Session {
        revoked: state.revoked == 1,
        opening: state.opening == 1,
        online: state.online == 1,
        connected_build: state.connected_build == 1,
        busy: state.busy == 1,
        draft: state.draft == 1,
        has_frame: state.has_frame == 1,
        newer: state.newer == 1,
        held: state.held == 1,
        earlier: state.earlier == 1,
    };
    let input = Input {
        cancelled: input.cancelled == 1,
        selected: input.selected == 1,
        moved: input.moved == 1,
        expired: input.expired == 1,
        note: input.note == 1,
        same_mark: input.same_mark == 1,
        denied: input.denied == 1,
        ok: input.ok == 1,
        gap: input.gap == 1,
    };
    let p = state.plan(input);
    FaberReviewSessionPlan {
        preview: p.preview.into(),
        enable: p.enable.into(),
        leave: p.leave.into(),
        select: p.select.into(),
        pin: p.pin.into(),
        save: p.save.into(),
        reuse: p.reuse.into(),
        change_access: p.change_access.into(),
        keep_hold: p.keep_hold.into(),
        use_held: p.use_held.into(),
        earlier: p.earlier.into(),
        install: p.install.into(),
        reload: p.reload.into(),
        accept_page: p.accept_page.into(),
        remove: p.remove.into(),
        accept: p.accept.into(),
        opened: p.opened.into(),
    }
}

use faber_review_core::history::records;
#[no_mangle]
pub extern "C" fn faber_history_bind_v1(
    output: bool,
    owner: bool,
    cursor: bool,
    events: bool,
) -> bool {
    records::bind(output, owner, cursor, events)
}
#[no_mangle]
pub extern "C" fn faber_history_object_v1(
    existing: bool,
    used: i64,
    bytes: i64,
    commit: bool,
) -> u8 {
    records::object(
        existing,
        used >= 0 && bytes > 0,
        faber_review_core::storage::fits(used as u64, bytes as u64),
        commit,
    )
}
#[no_mangle]
pub extern "C" fn faber_history_next_v1(
    offset: i64,
    revisions: usize,
    issues: usize,
    events: usize,
) -> i64 {
    records::next(offset, revisions.max(issues).max(events))
}
#[no_mangle]
pub extern "C" fn faber_history_png_limit_v1() -> usize {
    records::IMAGE_LIMIT
}
/// # Safety
/// data must refer to a readable buffer of len bytes for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_history_png_v1(
    data: *const u8,
    len: usize,
    frames: usize,
    w: i64,
    h: i64,
) -> u8 {
    if data.is_null() || len > isize::MAX as usize {
        return 0;
    }
    records::png(
        unsafe { std::slice::from_raw_parts(data, len) },
        frames,
        w,
        h,
    )
}
#[no_mangle]
pub extern "C" fn faber_history_fetch_v1(
    board: bool,
    version: bool,
    digest: bool,
    matching: bool,
    cached: bool,
) -> u8 {
    records::fetch(board, version, digest, matching, cached)
}

use faber_review_core::contract;
#[no_mangle]
pub extern "C" fn faber_review_limit_v1() -> usize {
    contract::LIMIT
}
#[no_mangle]
pub extern "C" fn faber_review_access_v1(op: u8) -> u8 {
    contract::access(op)
}
#[no_mangle]
pub extern "C" fn faber_review_field_v1(op: u8, key: u8) -> u8 {
    contract::field(op, key)
}
#[no_mangle]
pub extern "C" fn faber_review_exit_v1(ok: bool, invalid: bool, gap: bool, conflict: bool) -> i32 {
    contract::response(ok, invalid, gap, conflict).into()
}
#[no_mangle]
pub extern "C" fn faber_review_text_v1(
    kind: u8,
    bytes: usize,
    blank: bool,
    control: bool,
    nul: bool,
    absolute: bool,
) -> bool {
    contract::text(kind, bytes, blank, control, nul, absolute)
}
#[no_mangle]
pub extern "C" fn faber_review_offset_v1(offset: i64) -> bool {
    (0..=i64::MAX - 100).contains(&offset)
}
#[no_mangle]
pub extern "C" fn faber_review_values_v1(
    has_x: bool,
    has_y: bool,
    x: f64,
    y: f64,
    zoom: f64,
    after: i64,
    generation: i64,
) -> bool {
    contract::coordinates(
        has_x == has_y,
        (0.0..=1.0).contains(&x) && (0.0..=1.0).contains(&y),
        (1.0..=8.0).contains(&zoom),
        after >= 0,
        generation > 0,
    )
}

use faber_review_core::history::session as lifecycle;
#[no_mangle]
pub extern "C" fn faber_review_refresh_v1(
    revoked: bool,
    pending: bool,
    opening: bool,
    online: bool,
    cursor: bool,
) -> u8 {
    lifecycle::refresh(revoked, pending, opening, online, cursor)
}
#[no_mangle]
pub extern "C" fn faber_review_amend_v1(op: u8, permitted: bool) -> u8 {
    lifecycle::amend(op, permitted)
}
#[no_mangle]
pub extern "C" fn faber_review_advance_v1(
    current: bool,
    matching: bool,
    accepted: bool,
    cancelled: bool,
) -> bool {
    lifecycle::advance(current, matching, accepted, cancelled)
}
#[no_mangle]
pub extern "C" fn faber_review_preview_v1(known: bool, same: bool, elapsed: f64) -> bool {
    lifecycle::preview(known, same, (0.0..5.0).contains(&elapsed))
}
#[no_mangle]
pub extern "C" fn faber_review_expired_v1(agent: bool, expires: f64, now: f64) -> bool {
    agent && (!expires.is_finite() || expires <= now)
}
#[no_mangle]
pub extern "C" fn faber_review_point_v1(v: f64) -> f64 {
    v.clamp(0., 1.)
}
#[no_mangle]
pub extern "C" fn faber_review_reply_v1(op: u8) -> bool {
    matches!(op, 14 | 18)
}
