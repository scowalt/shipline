CREATE TABLE shipments (
  id TEXT PRIMARY KEY,
  carrier TEXT NOT NULL,
  tracking_number TEXT NOT NULL,
  label TEXT,
  status TEXT NOT NULL DEFAULT 'unknown',
  estimated_delivery TEXT,
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  archived_at TEXT,
  UNIQUE (carrier, tracking_number)
);

CREATE TABLE tracking_events (
  shipment_id TEXT NOT NULL REFERENCES shipments (id) ON DELETE CASCADE,
  occurred_at TEXT NOT NULL,
  status TEXT NOT NULL,
  description TEXT NOT NULL,
  location TEXT,
  PRIMARY KEY (shipment_id, occurred_at, description)
);
