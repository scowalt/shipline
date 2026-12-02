CREATE TABLE shipment_items (
  shipment_id TEXT NOT NULL REFERENCES shipments (id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  PRIMARY KEY (shipment_id, title)
);
