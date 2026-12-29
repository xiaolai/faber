//! Typed query catalog. Each key includes the number of bound values so the
//! optional pin digest and guest generation select the correct statement here.
use super::*;

macro_rules! reservation {
    ($filter:literal) => {
        CStr::from_bytes_with_nul(concat!(
            "SELECT lease_id, host, guest, platform, workload_kind, boot_generation, job_id,
             ram_reserved_bytes, disk_reserved_bytes, guest_internal_ram_bytes, guest_internal_disk_bytes,
             requires_foreground, measured, state, created_at, updated_at,
             configured_host_ram_bytes, process_id, process_identity, cancel_requested
             FROM guest_reservations ", $filter, "\0"
        ).as_bytes()).expect("static reservation projection")
    };
}

macro_rules! catalog {
    ($(($name:literal, $arity:literal) => $sql:expr,)+) => {
        pub(super) fn lookup(name: &str, count: usize) -> Option<&'static CStr> {
            match (name, count) {
                $(($name, $arity) => Some($sql),)+
                _ => None,
            }
        }

        #[cfg(test)]
        const ALL: &[(&str, usize)] = &[$(($name, $arity),)+];
    }
}

catalog! {
    // SQLiteLedger
    ("createSession", 12) => c"INSERT INTO sessions(session_id,target_id,platform,device,posture,status,capture_kind,epoch,
                             created_at,updated_at,manifest_path,ram_reserved_bytes,disk_reserved_bytes)
        VALUES (?,?,?,?,?,?,?,1,?,?,?,?,?)",
    ("stopSessionWithReason", 3) => c"UPDATE sessions SET status='stopped',stop_reason=?1,updated_at=?2,ram_reserved_bytes=0,disk_reserved_bytes=0,pid=NULL
        WHERE session_id=?3 AND status IN ('running','suspended','paused','unverified')",
    ("deleteSuspendedGuest", 1) => c"DELETE FROM suspended_guests WHERE session_id=?",
    ("recordBootGCedSession", 7) => c"INSERT OR IGNORE INTO sessions(session_id,target_id,platform,device,posture,status,stop_reason,capture_kind,epoch,
                             ram_reserved_bytes,disk_reserved_bytes,created_at,updated_at)
        VALUES (?,?,?,?,?,'stopped','boot_gc','sampledPreview',1,0,0,?,?)",
    ("sessionRecordSummary", 1) => c"SELECT status,stop_reason FROM sessions WHERE session_id=?",
    ("sessions", 3) => c"SELECT session_id,target_id,platform,device,posture,capture_kind,epoch,status,manifest_path,
               ram_reserved_bytes,disk_reserved_bytes FROM sessions
        WHERE (status='running' OR (?3='1' AND status IN ('suspended','paused','unverified')))
          AND (?1 IS NULL OR target_id=?1) AND (?2 IS NULL OR platform=?2)
        ORDER BY rowid",
    ("sessionById", 1) => c"SELECT session_id,target_id,platform,device,posture,capture_kind,epoch,status,manifest_path,
               ram_reserved_bytes,disk_reserved_bytes FROM sessions
        WHERE session_id=?1 AND status='running' LIMIT 1",
    ("suspendedRAM", 1) => c"SELECT ram_bytes FROM suspended_guests WHERE session_id=?",
    ("advanceEpoch", 2) => c"UPDATE sessions SET epoch=epoch+1,updated_at=?
        WHERE session_id=? AND status='running' RETURNING epoch",
    ("updatePosture", 3) => c"UPDATE sessions SET posture=?,updated_at=? WHERE session_id=? AND status='running'",
    ("updateCapture", 3) => c"UPDATE sessions SET capture_kind=? WHERE session_id=? AND epoch=? AND status='running'",
    ("insertSnapshot", 13) => c"INSERT INTO snapshots(snapshot_ref,session_id,epoch,revision,route_observed,clean_sha256,som_sha256,
                              tree_json_sha256,consistency,skew_bound_ms,created_at,expires_at)
        SELECT ?,session_id,epoch,?,?,?,?,?,?,?,?,? FROM sessions
        WHERE session_id=? AND platform=? AND epoch=? AND status='running'",
    ("expireSnapshots", 2) => c"UPDATE snapshots SET expires_at=0 WHERE session_id=? AND epoch=? AND expires_at>0",
    ("snapshotDigests", 2) => c"SELECT tree_json_sha256,clean_sha256 FROM snapshots JOIN sessions USING(session_id,epoch)
        WHERE session_id=? AND snapshot_ref=? AND status='running'",
    ("latestSnapshot", 1) => c"SELECT snapshot_id,snapshot_ref,epoch,expires_at FROM snapshots JOIN sessions USING(session_id,epoch)
        WHERE session_id=? AND status='running' ORDER BY snapshot_id DESC LIMIT 1",
    ("actionReceipt", 1) => c"SELECT request_json,dispatch_state,effect_state,settle_state,result_json FROM actions WHERE action_id=?",
    ("reserveAction", 6) => c"INSERT INTO actions(action_id,session_id,epoch,snapshot_id,request_json,dispatch_state,effect_state,created_at)
        VALUES (?,?,?,?,?,'unknown','unknown',?)",
    ("rejectAction", 1) => c"UPDATE actions SET dispatch_state='notSent',effect_state='unverified' WHERE action_id=?",
    ("finishAction", 5) => c"UPDATE actions SET dispatch_state=?,effect_state=?,settle_state=?,result_json=? WHERE action_id=?",
    ("saveRun", 7) => c"INSERT INTO runs(run_id,project_id,kind,verdict,platforms_json,receipt_sha256,created_at)
        VALUES (?,?,?,?,?,?,?)",
    ("createPin", 17) => c"INSERT INTO pins(pin_id,project_id,session_id,target_id,platform,device_class,screen_id,scenario_json,
            nx,ny,node_json,measured_rule_ids_json,note,node_crop_sha256,context_crop_sha256,before_sha256,status,created_at)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,'open',?)",
    ("attachPin", 3) => c"INSERT INTO pin_sources(pin_id,snapshot_id,reproduce) VALUES(?,?,?)",
    ("pins", 2) => c"SELECT p.pin_id,p.project_id,p.session_id,p.target_id,p.platform,p.device_class,p.screen_id,p.scenario_json,
               p.nx,p.ny,p.node_json,p.measured_rule_ids_json,p.note,p.node_crop_sha256,p.context_crop_sha256,
               s.reproduce,p.before_sha256,p.after_sha256,p.verify_state,p.status,p.created_at,p.resolved_at,
               p.resolved_sha,o.tree_json_sha256
        FROM pins p JOIN pin_sources s USING(pin_id) JOIN snapshots o USING(snapshot_id)
        WHERE (?1 IS NULL OR p.project_id=?1) AND (?2 IS NULL OR p.pin_id=?2) ORDER BY p.rowid DESC",
    ("verifyPin", 3) => c"UPDATE pins SET after_sha256=?,verify_state=? WHERE pin_id=? AND status='open'",
    ("markPinVerification", 2) => c"UPDATE pins SET verify_state=? WHERE pin_id=? AND status='open'",
    ("resolvePin", 3) => c"UPDATE pins SET status='resolved',resolved_at=?,resolved_sha=?
        WHERE pin_id=? AND status='open'",
    ("resolvePin", 2) => c"UPDATE pins SET status='resolved',resolved_at=?,resolved_sha=COALESCE(after_sha256,before_sha256)
        WHERE pin_id=? AND status='open'",
    ("runtimeCapability", 1) => c"SELECT receipt_json FROM runtime_capabilities WHERE platform=?",
    ("invalidateCapability", 1) => c"INSERT OR REPLACE INTO runtime_capabilities(platform,receipt_json) VALUES (?, 'null')",
    ("actionExists", 1) => c"SELECT 1 FROM actions WHERE action_id=?",
    ("storeCapability", 2) => c"INSERT OR REPLACE INTO runtime_capabilities(platform, receipt_json) VALUES (?,?)",

    // DesignLedger
    ("saveFrameProvenance", 7) => c"INSERT OR REPLACE INTO design_frame_provenance(
            frame_digest, project_id, session_id, width, height, captured_at, expires_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?)",
    ("invalidVerifiedEvidence", 0) => c"SELECT id FROM design_evidence
         WHERE verified = 1 AND (kind IS NULL OR kind <> 'cold' OR receipt_digest IS NULL
               OR frame_digest IS NULL OR build_id IS NULL OR scene_digest IS NULL)",
    ("duplicateOperations", 0) => c"SELECT project_id, operation_id FROM design_ops
         GROUP BY project_id, operation_id HAVING count(*) > 1",
    ("orphanedOperations", 0) => c"SELECT o.operation_id FROM design_ops o
         LEFT JOIN design_sessions s ON o.session_id = s.id
         WHERE s.id IS NULL OR s.project_id <> o.project_id",
    ("mismatchedJobs", 0) => c"SELECT o.operation_id FROM design_ops o LEFT JOIN design_jobs j ON j.job_id = o.job_id
         WHERE o.job_id IS NOT NULL AND (j.job_id IS NULL OR j.project_id <> o.project_id
               OR j.operation_id <> o.operation_id)",
    ("designSessionExists", 1) => c"SELECT 1 FROM design_sessions WHERE id = ?",
    ("openDesignSession", 10) => c"INSERT INTO design_sessions(
            id, project_id, target_id, epoch, owner_id, writer_id, lease_generation,
            expires_at, revision, scene_digest, source_digest, build_id, frozen, closed, updated_at
        ) VALUES (?, ?, ?, 1, ?, ?, 1, ?, 0, ?, ?, ?, 0, 0, ?)",
    ("bindDesignSession", 2) => c"INSERT INTO design_live_bindings(design_id, live_id) VALUES (?,?)",
    ("renewDesignLease", 7) => c"UPDATE design_sessions
           SET lease_generation = ?, expires_at = ?, updated_at = ?
         WHERE id = ? AND project_id = ? AND epoch = ? AND lease_generation = ? AND closed = 0",
    ("closeDesignSession", 3) => c"UPDATE design_sessions SET closed = 1, updated_at = ? WHERE id = ? AND project_id = ?",
    ("registerLiveTarget", 3) => c"INSERT INTO design_live_targets(session_id, project_id, manifest_digest) VALUES (?,?,?)",
    ("findLiveTarget", 2) => c"SELECT session_id FROM design_live_targets JOIN sessions USING(session_id)
        WHERE project_id=? AND target_id=? AND status='running' LIMIT 2",
    ("boundSession", 2) => c"SELECT s.session_id, s.manifest_path, t.manifest_digest, s.status
        FROM design_sessions d JOIN design_live_bindings b ON d.id=b.design_id
        JOIN design_live_targets t ON b.live_id=t.session_id AND d.project_id=t.project_id
        JOIN sessions s ON s.session_id=b.live_id AND d.target_id=s.target_id
        WHERE d.id=? AND d.project_id=?",
    ("designSnapshot", 2) => c"SELECT snapshot_id,snapshot_ref,revision,tree_json_sha256,clean_sha256,expires_at,platform
        FROM snapshots JOIN sessions USING(session_id,epoch)
        WHERE session_id=? AND epoch=? AND status='running' ORDER BY snapshot_id DESC LIMIT 1",
    ("frameProvenance", 1) => c"SELECT project_id, session_id, captured_at, expires_at
          FROM design_frame_provenance
         WHERE frame_digest = ?",
    ("advanceDesignRevision", 10) => c"UPDATE design_sessions
           SET revision = ?, scene_digest = COALESCE(?, scene_digest),
               source_digest = COALESCE(?, source_digest), build_id = COALESCE(?, build_id),
               updated_at = ?
         WHERE id = ? AND project_id = ? AND epoch = ? AND lease_generation = ? AND revision = ? AND frozen = 0 AND closed = 0",
    ("insertEvidence", 11) => c"INSERT INTO design_evidence(
            id, session_id, revision, kind, scene_digest, source_digest,
            build_id, frame_digest, receipt_digest, verified, created_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
    ("linkObservation", 2) => c"INSERT INTO design_live_observations(evidence_id,snapshot_id) VALUES (?,?)",
    ("createJobSession", 10) => c"INSERT INTO design_sessions(
            id, project_id, target_id, epoch, owner_id, writer_id, lease_generation,
            expires_at, revision, scene_digest, source_digest, build_id, frozen, closed, updated_at
        ) VALUES (?, ?, ?, 1, ?, ?, 1, ?, 0, ?, ?, ?, 0, 0, ?)",
    ("jobReceipt", 1) => c"SELECT receipt_json FROM design_ops WHERE job_id=?",
    ("operationSession", 2) => c"SELECT session_id FROM design_ops WHERE project_id = ? AND operation_id = ?",
    ("latestDesignSession", 1) => c"SELECT id FROM design_sessions
         WHERE project_id = ?
         ORDER BY updated_at DESC, rowid DESC LIMIT 1",
    ("latestDesignJob", 1) => c"SELECT j.job_id FROM design_jobs j
          JOIN design_ops o ON o.project_id = j.project_id AND o.operation_id = j.operation_id
         WHERE o.session_id = ?
         ORDER BY j.updated_at DESC, j.rowid DESC LIMIT 1",
    ("operationStatus", 2) => c"SELECT session_id, phase, job_id, receipt_json, receipt_digest
          FROM design_ops
         WHERE project_id = ? AND operation_id = ?",
    ("evidence", 1) => c"SELECT e.id, e.session_id, e.revision, e.kind, e.scene_digest, e.source_digest,
               e.build_id, e.frame_digest, e.receipt_digest, e.verified, s.project_id
          FROM design_evidence e
          JOIN design_sessions s ON s.id = e.session_id
         WHERE e.id = ?",
    ("evidencePage", 4) => c"SELECT e.id, e.session_id, e.revision, e.kind, e.scene_digest, e.source_digest,
               e.build_id, e.frame_digest, e.receipt_digest, e.verified
          FROM design_evidence e
          JOIN design_sessions s ON s.id = e.session_id
         WHERE e.session_id = ? AND s.project_id = ?
         ORDER BY e.revision ASC, e.rowid ASC
         LIMIT ? OFFSET ?",
    ("cancellationRequested", 1) => c"SELECT cancel_requested FROM design_jobs WHERE job_id = ?",
    ("designLease", 1) => c"SELECT id, project_id, target_id, epoch, owner_id, writer_id, lease_generation,
               expires_at, revision, scene_digest, source_digest, build_id, frozen, closed
          FROM design_sessions
         WHERE id = ?",
    ("designJob", 1) => c"SELECT job_id, project_id, operation_id, input_digest, state, deadline,
               cancel_requested, effect, result_digest
          FROM design_jobs
         WHERE job_id = ?",

    // GuestReservationStore
    ("bootGeneration", 0) => c"SELECT value FROM reservation_meta WHERE key='boot_generation'",
    ("setBootGeneration", 1) => c"UPDATE reservation_meta SET value=? WHERE key='boot_generation'",
    ("carryPendingStarts", 2) => c"UPDATE guest_reservations SET boot_generation=? WHERE boot_generation=?
        AND host='local' AND workload_kind='vmGuest' AND state='reserving' AND job_id='vm-start-' || guest",
    ("carryStartingInstances", 2) => c"UPDATE guest_instances SET boot_generation=?1 WHERE boot_generation=?2
        AND host='local' AND guest IN (SELECT guest FROM guest_reservations WHERE host='local'
        AND workload_kind='vmGuest' AND state='reserving' AND job_id='vm-start-' || guest AND boot_generation=?1)",
    ("hostTotals", 2) => c"SELECT
          (SELECT COALESCE(SUM(host_ram_reserved_bytes),0) FROM guest_instances
            WHERE host=?1 AND guest<>?2 AND state IN ('reserving','running','paused','unverified','reprobeRequired')),
          (SELECT COALESCE(SUM(host_disk_reserved_bytes),0) FROM guest_instances
            WHERE host=?1 AND guest<>?2 AND state IN ('reserving','running','paused','unverified','reprobeRequired','suspended')),
          (SELECT COUNT(*) FROM guest_instances WHERE host=?1 AND guest<>?2
            AND platform IN ('macos','linux','windows') AND state IN ('reserving','running','paused','unverified','reprobeRequired')),
          COALESCE(SUM(CASE WHEN guest=?2 THEN guest_internal_ram_bytes ELSE 0 END),0),
          COALESCE(SUM(CASE WHEN guest=?2 THEN guest_internal_disk_bytes ELSE 0 END),0),
          COALESCE(SUM(guest_internal_disk_bytes),0)
        FROM guest_reservations
        WHERE host=?1 AND state IN ('reserving','running','paused','unverified','reprobeRequired')",
    ("markReservationUnverified", 4) => c"UPDATE guest_reservations SET state='unverified', ram_reserved_bytes=?,
            guest_internal_ram_bytes=?, updated_at=? WHERE lease_id=?",
    ("insertReservation", 20) => c"INSERT INTO guest_reservations(
            lease_id, host, guest, platform, workload_kind, boot_generation, job_id,
            ram_reserved_bytes, disk_reserved_bytes, guest_internal_ram_bytes, guest_internal_disk_bytes,
            requires_foreground, measured, state, created_at, updated_at,
            configured_host_ram_bytes, process_id, process_identity, cancel_requested
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
    ("updateInstanceProcess", 7) => c"UPDATE guest_instances SET state=?, process_id=COALESCE(?,process_id),
            process_identity=COALESCE(?,process_identity), updated_at=?
        WHERE host=? AND guest=? AND boot_generation=?",
    ("updateReservation", 14) => c"UPDATE guest_reservations
        SET guest=?, state=?, boot_generation=?, ram_reserved_bytes=?, disk_reserved_bytes=?,
            guest_internal_ram_bytes=?, guest_internal_disk_bytes=?, measured=?,
            configured_host_ram_bytes=?, process_id=?, process_identity=?, cancel_requested=?,
            updated_at=?
        WHERE lease_id=?",
    ("processLeases", 2) => c"SELECT lease_id FROM guest_reservations WHERE process_identity=? AND platform=?
          AND state IN ('reserving','running','paused','suspended','unverified','reprobeRequired')
        LIMIT 2",
    ("siblingStates", 3) => c"SELECT DISTINCT state FROM guest_reservations
        WHERE host=? AND guest=? AND lease_id<>?",
    ("flagUnverified", 2) => c"UPDATE guest_reservations SET state='unverified', updated_at=? WHERE lease_id=?",
    ("clearReservationResources", 3) => c"UPDATE guest_reservations SET state=?, ram_reserved_bytes=0, disk_reserved_bytes=0,
            guest_internal_ram_bytes=0, guest_internal_disk_bytes=0, updated_at=?
        WHERE lease_id=?",
    ("setInstanceState", 4) => c"UPDATE guest_instances SET state=?, updated_at=? WHERE host=? AND guest=?",
    ("requestCancellation", 2) => c"UPDATE guest_reservations
        SET cancel_requested=1, updated_at=?
        WHERE lease_id=?",
    ("cancelReservation", 2) => c"UPDATE guest_reservations
        SET state='cancelled',
            ram_reserved_bytes=0,
            disk_reserved_bytes=0,
            guest_internal_ram_bytes=0,
            guest_internal_disk_bytes=0,
            cancel_requested=1,
            updated_at=?
        WHERE lease_id=?
          AND state='queued'",
    ("promoteReservation", 8) => c"UPDATE guest_reservations
        SET state='reserving',
            boot_generation=?,
            ram_reserved_bytes=?,
            disk_reserved_bytes=?,
            guest_internal_ram_bytes=?,
            guest_internal_disk_bytes=?,
            updated_at=?
        WHERE lease_id=?
          AND state='queued'
          AND cancel_requested=0
          AND boot_generation=?",
    ("reservationsForJob", 1) => reservation!("WHERE job_id=?
        ORDER BY rowid ASC"),
    ("activeReservations", 2) => reservation!("WHERE state IN ('queued','reserving','running','paused','suspended','unverified','reprobeRequired')
          AND (?1 IS NULL OR host=?1)
          AND (?2 IS NULL OR guest=?2)
        ORDER BY rowid ASC"),
    ("queuedReservations", 0) => reservation!("WHERE state='queued'
        ORDER BY rowid ASC"),
    ("allReservations", 0) => reservation!("ORDER BY rowid ASC"),
    ("upsertInstance", 11) => c"INSERT INTO guest_instances(
            host, guest, platform, boot_generation, configured_ram_bytes,
            host_ram_reserved_bytes, host_disk_reserved_bytes,
            process_id, process_identity, state, updated_at
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(host, guest) DO UPDATE SET
            platform=excluded.platform,
            boot_generation=excluded.boot_generation,
            configured_ram_bytes=excluded.configured_ram_bytes,
            host_ram_reserved_bytes=excluded.host_ram_reserved_bytes,
            host_disk_reserved_bytes=excluded.host_disk_reserved_bytes,
            process_id=COALESCE(excluded.process_id, guest_instances.process_id),
            process_identity=COALESCE(excluded.process_identity, guest_instances.process_identity),
            state=excluded.state,
            updated_at=excluded.updated_at",
    ("listInstances", 1) => c"SELECT host, guest, platform, boot_generation, configured_ram_bytes,
               host_ram_reserved_bytes, host_disk_reserved_bytes,
               process_id, process_identity, state, updated_at
        FROM guest_instances
        WHERE state IN ('reserving','running','paused','suspended','unverified','reprobeRequired')
          AND (?1 IS NULL OR host=?1)
        ORDER BY rowid ASC",
    ("instanceHolders", 2) => c"SELECT 1 FROM guest_reservations WHERE host=? AND guest=?
        AND state IN ('reserving','running','paused','suspended','unverified','reprobeRequired') LIMIT 1",
    ("updateInstance", 10) => c"UPDATE guest_instances
        SET state=?, boot_generation=?, configured_ram_bytes=?,
            host_ram_reserved_bytes=?, host_disk_reserved_bytes=?,
            process_id=?, process_identity=?, updated_at=?
        WHERE host=? AND guest=?",
    ("deleteInstance", 2) => c"DELETE FROM guest_instances WHERE host=? AND guest=?",
    ("mergeInstance", 11) => c"INSERT INTO guest_instances(
            host, guest, platform, boot_generation, configured_ram_bytes,
            host_ram_reserved_bytes, host_disk_reserved_bytes,
            process_id, process_identity, state, updated_at
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(host, guest) DO UPDATE SET
            configured_ram_bytes=MAX(guest_instances.configured_ram_bytes, excluded.configured_ram_bytes),
            host_ram_reserved_bytes=MAX(guest_instances.host_ram_reserved_bytes, excluded.host_ram_reserved_bytes),
            host_disk_reserved_bytes=MAX(guest_instances.host_disk_reserved_bytes, excluded.host_disk_reserved_bytes),
            process_identity=COALESCE(excluded.process_identity, guest_instances.process_identity),
            state=excluded.state,
            updated_at=excluded.updated_at",
    ("foregroundReservation", 3) => reservation!("WHERE host=? AND guest=? AND boot_generation=?
          AND requires_foreground=1
          AND state IN ('reserving','running','paused','unverified','reprobeRequired')
        ORDER BY rowid ASC
        LIMIT 1"),
    ("foregroundReservation", 2) => reservation!("WHERE host=? AND guest=?
          AND requires_foreground=1
          AND state IN ('reserving','running','paused','unverified','reprobeRequired')
        ORDER BY rowid ASC
        LIMIT 1"),
    ("reservation", 1) => reservation!("WHERE lease_id=?"),
    ("guestInstance", 2) => c"SELECT host, guest, platform, boot_generation, configured_ram_bytes,
               host_ram_reserved_bytes, host_disk_reserved_bytes,
               process_id, process_identity, state, updated_at
        FROM guest_instances
        WHERE host=? AND guest=?",

    // ParityEvidence
    ("latestParityNotes", 1) => c"SELECT board, note_json FROM parity_notes WHERE rowid IN (
            SELECT MAX(rowid) FROM parity_notes WHERE profile=? GROUP BY board
        ) ORDER BY rowid DESC",
    ("consoleNotes", 2) => c"SELECT note_json FROM console_notes WHERE session_id=? AND epoch=? ORDER BY rowid DESC LIMIT 128",
    ("consoleReplay", 3) => c"SELECT note_json FROM console_notes WHERE session_id=? AND epoch=? AND activation=? ORDER BY rowid DESC LIMIT 128",
    ("appendConsoleNote", 5) => c"INSERT INTO console_notes(id,session_id,epoch,activation,note_json) VALUES (?,?,?,?,?)",
    ("parityHistory", 2) => c"SELECT note_json FROM parity_notes WHERE profile=? AND board=? ORDER BY rowid",
    ("parityOperation", 3) => c"SELECT request_sha FROM parity_notes WHERE profile=? AND board=? AND operation=?",
    ("appendParityNote", 5) => c"INSERT INTO parity_notes(profile,board,operation,request_sha,note_json) VALUES (?,?,?,?,?)",
}

/// # Safety
/// Name must be a valid NUL-terminated operation key. Returned SQL is static.
#[no_mangle]
pub unsafe extern "C" fn faber_sql_statement_v1(
    name: *const c_char,
    count: usize,
) -> *const c_char {
    if name.is_null() {
        return null();
    }
    unsafe { CStr::from_ptr(name) }
        .to_str()
        .ok()
        .and_then(|key| lookup(key, count))
        .map_or(null(), CStr::as_ptr)
}

#[test]
fn catalog_matches_schema_and_binding_contract() {
    let mut raw = null_mut();
    assert_eq!(
        unsafe { sqlite3_open_v2(c":memory:".as_ptr(), &mut raw, 6, null()) },
        0
    );
    let db = Connection::new(raw, false);
    assert!(db.migrate(0) && db.migrate(2));
    for &(key, count) in ALL {
        let sql = lookup(key, count).unwrap();
        let mut stmt = null_mut();
        let code = unsafe { sqlite3_prepare_v2(db.0, sql.as_ptr(), -1, &mut stmt, null_mut()) };
        assert_eq!(code, 0, "{key}: {sql:?}");
        let stmt = Statement(stmt);
        assert_eq!(
            unsafe { sqlite3_bind_parameter_count(stmt.0) } as usize,
            count,
            "{key}"
        );
    }
    assert!(lookup("resolvePin", 1).is_none());
    assert!(lookup("unknown", 0).is_none());
}
