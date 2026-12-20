use faber_resources::*;
use std::io::{self, BufRead};

fn main() -> Result<(), &'static str> {
    if !std::env::args().skip(1).eq(["--json"]) {
        return Err("expected --json");
    }
    for row in io::stdin().lock().lines() {
        let line = row.map_err(|_| "read error")?;
        let mut fields = line.split_whitespace();
        let mut values = [0u64; 17];
        for n in &mut values {
            *n = fields
                .next()
                .ok_or("short row")?
                .parse()
                .map_err(|_| "invalid integer")?;
        }
        let [p, h, a, s, r, q, l, d, f, n, b, u, w, i, t, j, v] = values;
        if p > 2 || d > 2 || h | b | u | w > 1 {
            return Err("invalid row");
        }
        let admit = faber_admission_v1(p as u8, h as u8, a, s, r, q, l, d as u8, f, n);
        let eligible = faber_evictable_v1(p as u8, b as u8, u as u8, w as u8);
        let before = faber_evict_before_v1(p as u8, i, t, j, v);
        if fields.clone().next().is_none() {
            println!("[{admit},{eligible},{before}]");
            continue;
        }
        use scheduling::*;
        let mut facts = [0u8; 12];
        for n in &mut facts {
            *n = fields
                .next()
                .ok_or("short facts")?
                .parse()
                .map_err(|_| "invalid fact")?;
        }
        let [state, web, zero, probe, cancel, verified, release, queued, occupied, fg, blocked, stage] =
            facts;
        if web | zero | cancel | verified | release | queued | occupied | fg | blocked > 1 {
            return Err("invalid facts");
        }
        let lease = LeaseState::decode(state).ok_or("invalid state")?;
        let signal = *[Probe::Pending, Probe::Alive, Probe::Unknown, Probe::Exited]
            .get(probe as usize)
            .ok_or("invalid probe")?;
        let stage = *[
            QueueStage::Waiting,
            QueueStage::CapacityShortage,
            QueueStage::LostClaim,
            QueueStage::Contended,
            QueueStage::Promoted,
        ]
        .get(stage as usize)
        .ok_or("invalid stage")?;
        let next = lease
            .recover(web == 1, zero == 1, signal, cancel == 1)
            .map_or(9, |x| x as u8);
        let cancel_plan = lease.cancel() as u8;
        let refund = exit_plan(
            verified == 1,
            cancel == 1,
            release == 1,
            queued == 1,
            occupied == 1,
        ) as u8;
        let schedule = queue_plan(stage, fg == 1, blocked == 1, cancel == 1) as u8;
        let prefix =
            format!("{admit},{eligible},{before},{next},{cancel_plan},{refund},{schedule}");
        if fields.clone().next().is_none() {
            println!("[{prefix}]");
            continue;
        }
        let mut vm = [0u8; 4];
        for n in &mut vm {
            *n = fields
                .next()
                .ok_or("short VM facts")?
                .parse()
                .map_err(|_| "invalid VM fact")?;
        }
        let [op, status, step, outcome] = vm;
        let effect = checkpoint(op, status, step, outcome).ok_or("invalid VM facts")? as u8;
        let occupancy = lease.occupancy();
        if fields.clone().next().is_none() {
            println!("[{prefix},{effect},{occupancy}]");
            continue;
        }
        let mut launch = [0u8; 4];
        for v in &mut launch {
            *v = fields
                .next()
                .ok_or("short launch facts")?
                .parse()
                .map_err(|_| "invalid launch fact")?;
        }
        let [phase, durable, flag, kind] = launch;
        if fields.next().is_some() || phase > 3 || durable > 1 || flag > 1 || kind > 13 {
            return Err("invalid reservation facts");
        }
        let plan = faber_vm_reservation_v1(phase, durable, flag, kind);
        let charge = budget::charge(state, web != 0);
        let reuse = budget::reuse(web != 0, zero != 0);
        let budget = budget::budget(
            web != 0,
            zero != 0,
            cancel != 0,
            verified != 0,
            release != 0,
        );
        let queue = budget::queue(
            d as u8,
            cancel != 0,
            verified != 0,
            release != 0,
            queued != 0,
            occupied != 0,
            fg != 0,
        );
        let fits = budget::faber_capacity_fits_v1(l, r, q, a, s) as u8;
        let capacity = budget::faber_capacity_v1(
            web != 0,
            zero != 0,
            blocked != 0,
            state,
            cancel != 0,
            verified != 0,
            release != 0,
        );
        let retained = budget::faber_retained_v1(web != 0, r, q);
        let placement = budget::faber_placement_v1(state, web != 0, zero != 0);
        let source = budget::faber_memory_source_v1(web != 0, zero != 0, verified != 0);
        let memory = budget::memory(r, q);
        let decisions = [
            lease_workflow::faber_resource_resume_claim_v1(web == 1, zero == 1, cancel == 1) as u8,
            lease_workflow::faber_resource_lease_fields_v1(
                zero == 1,
                cancel == 1,
                verified == 1,
                release == 1,
            ) as u8,
            lease_workflow::faber_resource_foreground_claim_v1(cancel == 1, verified == 1) as u8,
            lease_workflow::faber_resource_synchronize_v1(verified == 1, release == 1) as u8,
            lease_workflow::faber_resource_stop_claim_v1(
                release == 1,
                queued == 1,
                occupied == 1,
                fg == 1,
            ) as u8,
            lease_workflow::faber_resource_stop_owner_v1(queued == 1, occupied == 1) as u8,
            lease_workflow::faber_resource_settle_claim_v1(
                occupied == 1,
                fg == 1,
                blocked == 1,
                web == 1,
            ) as u8,
            lease_workflow::faber_resource_promote_claim_v1(fg == 1, blocked == 1, web == 1) as u8,
            lease_workflow::faber_resource_instance_fields_v1(
                blocked == 1,
                web == 1,
                zero == 1,
                cancel == 1,
            ) as u8,
            lease_workflow::faber_resource_release_fenced_v1(web == 1, zero == 1) as u8,
            lease_workflow::faber_resource_repair_match_v1(zero == 1, cancel == 1, verified == 1)
                as u8,
            lease_workflow::faber_resource_repair_unique_v1(cancel == 1, verified == 1) as u8,
            lease_workflow::faber_resource_guest_orphan_v1(verified == 1, release == 1) as u8,
            lease_workflow::faber_resource_stop_receipt_v1(release == 1, queued == 1, occupied == 1)
                as u8,
            lease_workflow::faber_resource_checkpoint_tag_v1(queued == 1, occupied == 1) as u8,
            lease_workflow::faber_resource_checkpoint_name_v1(occupied == 1, fg == 1) as u8,
            lease_workflow::faber_resource_tart_state_v1(fg == 1, blocked == 1) as u8,
            lease_workflow::faber_resource_tart_ready_v1(blocked == 1, web == 1) as u8,
            lease_workflow::faber_resource_tart_discard_v1(web == 1, zero == 1) as u8,
            lease_workflow::faber_resource_lima_state_v1(zero == 1, cancel == 1) as u8,
            lease_workflow::faber_resource_lima_snapshot_v1(cancel == 1, verified == 1) as u8,
            lease_workflow::faber_resource_canary_ios_v1(verified == 1, release == 1, queued == 1)
                as u8,
            lease_workflow::faber_resource_canary_pair_v1(
                release == 1,
                queued == 1,
                occupied == 1,
                fg == 1,
            ) as u8,
            lease_workflow::faber_resource_canary_frame_v1(
                queued == 1,
                occupied == 1,
                fg == 1,
                blocked == 1,
            ) as u8,
            lease_workflow::faber_resource_canary_idle_v1(occupied == 1, fg == 1) as u8,
            lease_workflow::faber_resource_canary_browser_v1(fg == 1, blocked == 1, web == 1) as u8,
            lease_workflow::faber_resource_canary_boot_v1(blocked == 1, web == 1) as u8,
            lease_workflow::faber_resource_canary_bound_v1(web == 1, zero == 1) as u8,
            lease_workflow::faber_resource_canary_child_v1(zero == 1, cancel == 1) as u8,
            lease_workflow::faber_resource_canary_match_v1(cancel == 1, verified == 1, release == 1)
                as u8,
            lease_workflow::faber_resource_canary_memory_v1(verified == 1, release == 1) as u8,
            lease_workflow::faber_resource_preflight_queue_v1(release == 1, queued == 1) as u8,
            lease_workflow::faber_resource_queue_owner_v1(queued == 1, occupied == 1) as u8,
            lease_workflow::faber_resource_restore_owner_v1(occupied == 1, fg == 1) as u8,
            lease_workflow::faber_resource_settle_target_v1(fg == 1, blocked == 1) as u8,
            lease_workflow::faber_resource_stop_peer_v1(blocked == 1, web == 1) as u8,
            lease_workflow::faber_resource_release_idle_v1(verified == 1, blocked == 1, web == 1)
                as u8,
            lease_workflow::faber_resource_linux_preview_v1(blocked == 1, web == 1) as u8,
            lease_workflow::faber_resource_launch_match_v1(web == 1, zero == 1) as u8,
            lease_workflow::faber_resource_sync_instance_v1(zero == 1, cancel == 1),
            lease_workflow::faber_resource_os_probe_v1(cancel == 1, verified == 1, release == 1),
            lease_workflow::faber_resource_vm_probe_v1(
                verified == 1,
                release == 1,
                queued == 1,
                occupied == 1,
            ),
            lease_workflow::faber_resource_host_probe_v1(
                release == 1,
                queued == 1,
                occupied == 1,
                fg == 1,
            ) as u8,
            lease_workflow::faber_resource_checkpoint_backend_v1(queued == 1, occupied == 1),
            lease_workflow::faber_resource_lima_action_v1(
                occupied == 1,
                fg == 1,
                blocked == 1,
                web == 1,
            ),
            lease_workflow::faber_resource_checkpoint_verb_v1(
                fg == 1,
                blocked == 1,
                web == 1,
                zero == 1,
            ),
            lease_workflow::faber_resource_canary_source_v1(
                blocked == 1,
                web == 1,
                zero == 1,
                cancel == 1,
            ),
            lease_workflow::faber_resource_canary_status_v1(web == 1, zero == 1),
            lease_workflow::faber_resource_tart_resume_v1(zero == 1, cancel == 1, verified == 1),
            lease_workflow::faber_resource_canary_driver_v1(
                cancel == 1,
                verified == 1,
                release == 1,
            ),
        ];
        println!("[{prefix},{effect},{occupancy},{plan},{charge},{reuse},{budget},{queue},{fits},{capacity},{retained},{placement},{source},{memory},{decisions:?}]");
    }
    Ok(())
}
