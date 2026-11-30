ALTER TABLE shipments ADD COLUMN next_poll_at INTEGER;
ALTER TABLE shipments ADD COLUMN poll_requested_at INTEGER;
ALTER TABLE shipments ADD COLUMN poll_claimed_at INTEGER;
ALTER TABLE shipments ADD COLUMN last_polled_at INTEGER;
ALTER TABLE shipments ADD COLUMN last_error TEXT;

CREATE INDEX shipments_next_poll_at ON shipments (next_poll_at) WHERE archived_at IS NULL;
CREATE INDEX shipments_poll_requested_at ON shipments (poll_requested_at) WHERE poll_requested_at IS NOT NULL;
