CREATE INDEX IF NOT EXISTS idx_guest_reservations_host_guest_state
    ON guest_reservations(host, guest, state);
CREATE INDEX IF NOT EXISTS idx_guest_reservations_job_id
    ON guest_reservations(job_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_guest_reservations_unique_active_fg
    ON guest_reservations(host, guest, boot_generation)
    WHERE requires_foreground = 1
      AND state IN ('reserving', 'running', 'paused', 'unverified', 'reprobeRequired');
