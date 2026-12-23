CREATE TABLE IF NOT EXISTS design_schema_meta (
    key TEXT PRIMARY KEY NOT NULL,
    value TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS design_sessions (
    id TEXT PRIMARY KEY NOT NULL,
    project_id TEXT NOT NULL,
    target_id TEXT,
    epoch INTEGER NOT NULL,
    owner_id TEXT NOT NULL,
    writer_id TEXT NOT NULL,
    lease_generation INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    revision INTEGER NOT NULL DEFAULT 0,
    scene_digest TEXT,
    source_digest TEXT,
    build_id TEXT,
    frozen INTEGER NOT NULL DEFAULT 0,
    closed INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS design_sessions_project ON design_sessions(project_id, id);
CREATE TABLE IF NOT EXISTS design_live_targets (
    session_id TEXT PRIMARY KEY REFERENCES sessions(session_id),
    project_id TEXT NOT NULL, manifest_digest TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS design_live_bindings (
    design_id TEXT PRIMARY KEY REFERENCES design_sessions(id),
    live_id TEXT NOT NULL REFERENCES design_live_targets(session_id)
);
CREATE TABLE IF NOT EXISTS design_live_observations (
    evidence_id TEXT PRIMARY KEY REFERENCES design_evidence(id),
    snapshot_id INTEGER NOT NULL REFERENCES snapshots(snapshot_id)
);
CREATE TABLE IF NOT EXISTS design_ops (
    project_id TEXT NOT NULL,
    operation_id TEXT NOT NULL,
    request_digest TEXT NOT NULL,
    session_id TEXT NOT NULL REFERENCES design_sessions(id),
    phase TEXT NOT NULL,
    job_id TEXT,
    receipt_digest TEXT,
    receipt_json TEXT,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (project_id, operation_id)
);
CREATE INDEX IF NOT EXISTS design_ops_session ON design_ops(session_id, updated_at);
CREATE TABLE IF NOT EXISTS design_evidence (
    id TEXT PRIMARY KEY NOT NULL,
    session_id TEXT NOT NULL REFERENCES design_sessions(id),
    revision INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('preview', 'warm', 'cold')),
    scene_digest TEXT,
    source_digest TEXT,
    build_id TEXT,
    frame_digest TEXT,
    receipt_digest TEXT,
    verified INTEGER NOT NULL DEFAULT 0 CHECK (
        verified = 0 OR (
            verified = 1 AND kind = 'cold'
            AND receipt_digest IS NOT NULL
            AND frame_digest IS NOT NULL
            AND build_id IS NOT NULL
            AND scene_digest IS NOT NULL
        )
    ),
    created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS design_evidence_session ON design_evidence(session_id, revision);
CREATE TABLE IF NOT EXISTS design_jobs (
    job_id TEXT PRIMARY KEY NOT NULL,
    project_id TEXT NOT NULL,
    operation_id TEXT NOT NULL,
    input_digest TEXT NOT NULL,
    state TEXT NOT NULL CHECK (
        state IN (
            'queued', 'running', 'cancelling', 'reconciling',
            'succeeded', 'failed', 'cancelled_before_dispatch', 'cancelled', 'outcome_unknown'
        )
    ),
    deadline INTEGER NOT NULL,
    cancel_requested INTEGER NOT NULL DEFAULT 0,
    effect TEXT,
    result_digest TEXT,
    updated_at INTEGER NOT NULL,
    FOREIGN KEY (project_id, operation_id) REFERENCES design_ops(project_id, operation_id)
);
CREATE INDEX IF NOT EXISTS design_jobs_project_op ON design_jobs(project_id, operation_id);
CREATE TABLE IF NOT EXISTS design_frame_provenance (
    frame_digest TEXT NOT NULL,
    project_id TEXT NOT NULL,
    session_id TEXT NOT NULL REFERENCES design_sessions(id),
    width INTEGER NOT NULL CHECK (width > 0),
    height INTEGER NOT NULL CHECK (height > 0),
    captured_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    PRIMARY KEY (frame_digest, session_id)
);
CREATE INDEX IF NOT EXISTS design_frame_provenance_digest ON design_frame_provenance(frame_digest);
