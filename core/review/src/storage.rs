//! SQLite transaction protocol. A failed BEGIN belongs to no transaction.
//! An unsuccessful COMMIT may still hold the write lock.
#[repr(u32)]
#[derive(Debug, Eq, PartialEq, Copy, Clone)]
pub enum Step {
    Begin,
    Apply,
    Commit,
    Rollback,
    Done,
    Failed,
}
impl Step {
    pub fn next(self, success: bool) -> Self {
        use Step::*;
        match (self, success) {
            (Begin, true) => Apply,
            (Apply, true) => Commit,
            (Commit, true) => Done,
            (Apply | Commit, false) => Rollback,
            _ => Failed,
        }
    }
}

pub fn transact(mut run: impl FnMut(Step) -> bool) -> bool {
    let mut step = Step::Begin;
    loop {
        match step {
            Step::Done => return true,
            Step::Failed => return false,
            _ => step = step.next(run(step)),
        }
    }
}

pub fn fits(used: u64, bytes: u64) -> bool {
    bytes > 0 && used.checked_add(bytes).is_some_and(|v| v <= 1 << 31)
}

pub const PAGE: u64 = 100;
pub fn more(count: u64) -> bool {
    count > PAGE
}

#[cfg(test)]
mod tests {
    use super::{transact, Step::*};

    #[test]
    fn abort_only_owned_transactions_and_never_replay_body() {
        for (failure, expected) in [
            (Begin, vec![Begin]),
            (Apply, vec![Begin, Apply, Rollback]),
            (Commit, vec![Begin, Apply, Commit, Rollback]),
            (Failed, vec![Begin, Apply, Commit]),
        ] {
            let mut seen = vec![];
            let ok = transact(|s| {
                seen.push(s);
                s != failure && s != Rollback
            });
            assert_eq!(seen, expected);
            assert_eq!(ok, failure == Failed);
        }
    }
}
