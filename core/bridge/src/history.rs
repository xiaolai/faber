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
