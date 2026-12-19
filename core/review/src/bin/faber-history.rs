use faber_review_core::history::{Change, Failure, Mutation, Observation, Tracking};
use std::io::{self, BufRead};
fn main() -> io::Result<()> {
    if std::env::args().nth(1).as_deref() != Some("--json") {
        std::process::exit(2)
    }
    for row in io::stdin().lock().lines() {
        let row = row?;
        use faber_review_core::contract;
        let (row, key) = row.rsplit_once(' ').unwrap();
        let (row, op) = row.rsplit_once(' ').unwrap();
        let op = op.parse().unwrap();
        let access = contract::access(op);
        let field = contract::field(op, key.parse().unwrap());
        let bits: Vec<_> = row
            .split_whitespace()
            .map(|v| match v {
                "1" => true,
                "0" => false,
                _ => std::process::exit(2),
            })
            .collect();
        let [same_head, automatic, following, success, same_digest, problem_changed] = bits[..]
        else {
            std::process::exit(2)
        };
        use faber_review_core::history::session::{Input, Session};
        // Reuse the six independent bits as a second Cartesian product.
        let p = Session {
            revoked: same_head,
            draft: following,
            ..Default::default()
        }
        .plan(Input {
            cancelled: automatic,
            selected: success,
            moved: same_digest,
            expired: problem_changed,
            ..Default::default()
        });
        let frame = u8::from(p.install);
        let reload = u8::from(p.reload);
        use faber_review_core::history::records::*;
        let bound = bind(same_head, automatic, following, success) as u8;
        let charge = object(same_head, automatic, same_digest, problem_changed);
        let png = image(success, same_digest, same_head, following) as u8;
        let coordinates =
            contract::coordinates(same_head, automatic, following, success, same_digest) as u8;
        let response = contract::response(same_head, automatic, following, success);
        use faber_review_core::history::session as lifecycle;
        let refresh = lifecycle::refresh(same_head, automatic, following, success, same_digest);
        let amend = lifecycle::amend(op, same_head);
        let advance = lifecycle::advance(same_head, automatic, following, success) as u8;
        let preview = lifecycle::preview(same_head, automatic, following) as u8;
        let frame_plan = fetch(same_head, automatic, following, success, same_digest);
        match (Change {
            op: Mutation::Observe,
            current: Tracking {
                following,
                foreground: false,
            },
            requested: Tracking::default(),
            sequence: 1,
            is_new: false,
            automatic,
            observation: Observation {
                same_head,
                success,
                same_digest,
                problem_changed,
            },
        })
        .plan()
        {
            Ok(p) => println!(
                "[0,{},{},{frame},{reload},{bound},{charge},{png},{frame_plan},{access},{field},{coordinates},{response},{refresh},{amend},{advance},{preview}]",
                u8::from(p.insert_revision),
                u8::from(p.append_event)
            ),
            Err(Failure::Conflict) => {
                println!("[1,0,0,{frame},{reload},{bound},{charge},{png},{frame_plan},{access},{field},{coordinates},{response},{refresh},{amend},{advance},{preview}]")
            }
            _ => std::process::exit(1),
        }
    }
    Ok(())
}
