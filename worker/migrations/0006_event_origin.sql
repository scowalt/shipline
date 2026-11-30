ALTER TABLE tracking_events ADD COLUMN origin TEXT NOT NULL DEFAULT 'carrier';

UPDATE tracking_events SET origin = 'device'
WHERE shipment_id IN (SELECT id FROM shipments WHERE carrier IN ('ups', 'fedex', 'usps') AND source = 'device');

UPDATE shipments SET source = 'relay' WHERE carrier IN ('ups', 'fedex', 'usps') AND source = 'device';
