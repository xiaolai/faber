CREATE TABLE IF NOT EXISTS reservation_meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS guest_reservations (
    lease_id TEXT PRIMARY KEY,
    host TEXT NOT NULL,
    guest TEXT NOT NULL,
    platform TEXT NOT NULL,
    workload_kind TEXT NOT NULL,
    boot_generation INTEGER NOT NULL,
    job_id TEXT NOT NULL,
    ram_reserved_bytes INTEGER NOT NULL,
    disk_reserved_bytes INTEGER NOT NULL,
    guest_internal_ram_bytes INTEGER NOT NULL,
    guest_internal_disk_bytes INTEGER NOT NULL,
    requires_foreground INTEGER NOT NULL,
    measured INTEGER NOT NULL,
    state TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    configured_host_ram_bytes INTEGER,
    process_id INTEGER,
    process_identity TEXT,
    cancel_requested INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS guest_instances (
    host TEXT NOT NULL,
    guest TEXT NOT NULL,
    platform TEXT NOT NULL,
    boot_generation INTEGER NOT NULL,
    configured_ram_bytes INTEGER NOT NULL,
    host_ram_reserved_bytes INTEGER NOT NULL,
    host_disk_reserved_bytes INTEGER NOT NULL,
    process_id INTEGER,
    process_identity TEXT,
    state TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (host, guest)
);
