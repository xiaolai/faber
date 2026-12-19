//! State transitions for a single authorized output. The adapter compares
//! opaque identities and reads the current head under the transaction lock.
pub mod records;
pub mod session;
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Mutation {
    Open,
    Observe,
    Follow,
    Stop,
    Revoke,
    Issue,
    Deliver,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct Tracking {
    pub following: bool,
    pub foreground: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Observation {
    pub same_head: bool,
    pub success: bool,
    pub same_digest: bool,
    pub problem_changed: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Change {
    pub op: Mutation,
    pub current: Tracking,
    pub requested: Tracking,
    pub sequence: u64,
    pub is_new: bool,
    pub automatic: bool,
    pub observation: Observation,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Plan {
    pub tracking: Tracking,
    pub revoked: bool,
    pub refresh_activity: bool,
    pub insert_revision: bool,
    pub sequence: u64,
    pub append_event: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Failure {
    Conflict,
    Gap,
    Invalid,
}

/// Both cursor and sequence must fit the signed SQLite integer range.
fn advance(value: u64, append: bool) -> Result<u64, Failure> {
    value
        .checked_add(u64::from(append))
        .filter(|n| *n <= i64::MAX as u64)
        .ok_or(Failure::Invalid)
}

impl Change {
    pub fn plan(self) -> Result<Plan, Failure> {
        use Mutation::*;
        if (self.automatic && self.op != Observe) || (self.is_new && self.op != Open) {
            return Err(Failure::Invalid);
        }
        let image = self.observation;
        let capture = matches!(self.op, Open | Observe);
        if capture && (!image.same_head || (self.automatic && !self.current.following)) {
            return Err(Failure::Conflict);
        }
        if self.is_new && !image.success {
            return Err(Failure::Gap);
        }
        if self.is_new && (self.sequence != 0 || image.same_digest) {
            return Err(Failure::Invalid);
        }
        let tracking = match self.op {
            Open => {
                let persistent = !self.is_new && self.current.following && !self.current.foreground;
                Tracking {
                    foreground: self.requested.foreground && !persistent,
                    ..self.requested
                }
            }
            Follow => Tracking {
                following: true,
                ..self.requested
            },
            Stop | Revoke => Tracking {
                following: false,
                ..self.current
            },
            _ => self.current,
        };
        let insert_revision = capture && image.success && !image.same_digest;
        Ok(Plan {
            tracking,
            revoked: self.op == Revoke,
            refresh_activity: tracking.following && tracking.foreground,
            insert_revision,
            sequence: advance(self.sequence, insert_revision)?,
            append_event: !self.automatic || insert_revision || image.problem_changed,
        })
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Receipt {
    pub cursor: u64,
    pub include_output: bool,
    pub include_revision: bool,
    pub save_operation: bool,
}

impl Mutation {
    pub fn receipt(self, cursor: u64, append: bool, automatic: bool) -> Result<Receipt, Failure> {
        if (!append && !automatic) || (automatic && self != Self::Observe) {
            return Err(Failure::Invalid);
        }
        Ok(Receipt {
            cursor: advance(cursor, append)?,
            include_output: self != Self::Revoke,
            include_revision: !matches!(self, Self::Revoke | Self::Deliver),
            save_operation: !automatic,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn preserve_history_at_signed_boundary() {
        let max = i64::MAX as u64;
        assert_eq!(
            Mutation::Observe.receipt(max, false, true).unwrap().cursor,
            max
        );
        assert_eq!(
            Mutation::Observe.receipt(max, true, true),
            Err(Failure::Invalid)
        );
        assert_eq!(
            Mutation::Revoke.receipt(0, true, false).unwrap(),
            Receipt {
                cursor: 1,
                include_output: false,
                include_revision: false,
                save_operation: true
            }
        );
        assert!(
            !Mutation::Deliver
                .receipt(0, true, false)
                .unwrap()
                .include_revision
        );
    }
}
