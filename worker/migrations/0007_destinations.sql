ALTER TABLE shipments ADD COLUMN destination TEXT;
ALTER TABLE shipments ADD COLUMN destination_city TEXT;
ALTER TABLE shipments ADD COLUMN destination_manual INTEGER NOT NULL DEFAULT 0;
