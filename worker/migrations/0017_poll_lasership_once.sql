UPDATE shipments SET poll_requested_at = CAST(strftime('%s', 'now') AS INTEGER)
WHERE carrier = 'lasership' AND archived_at IS NULL AND poll_requested_at IS NULL;
