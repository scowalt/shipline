ALTER TABLE shipments ADD COLUMN merchant TEXT;
ALTER TABLE shipments ADD COLUMN order_url TEXT;

CREATE TABLE pending_orders (
  id TEXT PRIMARY KEY,
  merchant TEXT,
  order_id TEXT,
  label TEXT,
  estimated_delivery TEXT,
  destination TEXT,
  destination_manual INTEGER NOT NULL DEFAULT 0,
  order_url TEXT,
  ordered_at TEXT NOT NULL,
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  archived_at TEXT
);

CREATE INDEX pending_orders_order_id ON pending_orders (lower(order_id)) WHERE order_id IS NOT NULL;

CREATE TABLE pending_order_items (
  order_row_id TEXT NOT NULL REFERENCES pending_orders (id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  image_url TEXT,
  PRIMARY KEY (order_row_id, title)
);
