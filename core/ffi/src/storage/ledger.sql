CREATE TABLE IF NOT EXISTS sessions (
    session_id TEXT PRIMARY KEY NOT NULL, target_id TEXT NOT NULL, platform TEXT NOT NULL,
    device TEXT, posture TEXT, host TEXT, manifest_path TEXT, status TEXT NOT NULL, capture_kind TEXT NOT NULL,
    epoch INTEGER NOT NULL, ram_reserved_bytes INTEGER NOT NULL DEFAULT 0,
    disk_reserved_bytes INTEGER NOT NULL DEFAULT 0, pid INTEGER, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
    stop_reason TEXT
);
CREATE TABLE IF NOT EXISTS suspended_guests (
    session_id TEXT PRIMARY KEY NOT NULL REFERENCES sessions(session_id), ram_bytes INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS snapshots (
    snapshot_id INTEGER PRIMARY KEY, snapshot_ref TEXT NOT NULL,
    session_id TEXT NOT NULL REFERENCES sessions(session_id), epoch INTEGER NOT NULL, revision INTEGER NOT NULL,
    route_observed TEXT, clean_sha256 TEXT, som_sha256 TEXT, tree_json_sha256 TEXT,
    consistency TEXT NOT NULL, skew_bound_ms INTEGER, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL,
    UNIQUE (session_id, epoch, snapshot_ref)
);
CREATE INDEX IF NOT EXISTS snapshots_latest ON snapshots(session_id,epoch,snapshot_id);
CREATE TABLE IF NOT EXISTS actions (
    action_id TEXT PRIMARY KEY NOT NULL, session_id TEXT NOT NULL REFERENCES sessions(session_id),
    epoch INTEGER NOT NULL, snapshot_id INTEGER NOT NULL REFERENCES snapshots(snapshot_id),
    request_json TEXT NOT NULL, dispatch_state TEXT NOT NULL, effect_state TEXT NOT NULL,
    settle_state TEXT, result_json TEXT, created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS pins (
    pin_id TEXT PRIMARY KEY NOT NULL, project_id TEXT, session_id TEXT, target_id TEXT, platform TEXT,
    device_class TEXT, screen_id TEXT, scenario_json TEXT, nx REAL, ny REAL, node_json TEXT,
    measured_rule_ids_json TEXT, note TEXT, node_crop_sha256 TEXT, context_crop_sha256 TEXT,
    before_sha256 TEXT, after_sha256 TEXT, verify_state TEXT, resolved_sha TEXT, status TEXT,
    created_at INTEGER, resolved_at INTEGER
);
CREATE TABLE IF NOT EXISTS parity_notes (
    profile TEXT NOT NULL, board TEXT NOT NULL, operation TEXT NOT NULL, request_sha TEXT NOT NULL,
    note_json TEXT NOT NULL, PRIMARY KEY(profile, board, operation)
);
CREATE TABLE IF NOT EXISTS pin_sources (
    pin_id TEXT PRIMARY KEY REFERENCES pins(pin_id),
    snapshot_id INTEGER NOT NULL REFERENCES snapshots(snapshot_id), reproduce TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS runtime_capabilities (
    platform TEXT PRIMARY KEY NOT NULL, receipt_json TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS runs (
    run_id TEXT PRIMARY KEY NOT NULL, project_id TEXT, kind TEXT, verdict TEXT, platforms_json TEXT,
    receipt_sha256 TEXT, git_sha TEXT, created_at INTEGER
);
CREATE TABLE IF NOT EXISTS baselines (
    baseline_id TEXT PRIMARY KEY NOT NULL, project_id TEXT, platform TEXT, target_id TEXT, route_id TEXT,
    scenario_hash TEXT, png_sha256 TEXT, ax_sha256 TEXT, metadata_json TEXT, created_at INTEGER
);

-- Visual evidence cannot satisfy a measured audit or authorize an AX action.
CREATE TABLE IF NOT EXISTS console_notes (
    id TEXT PRIMARY KEY NOT NULL,
    session_id TEXT NOT NULL REFERENCES sessions(session_id),
    epoch INTEGER NOT NULL,
    activation TEXT NOT NULL,
    note_json TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS console_notes_session ON console_notes(session_id,epoch,activation);
