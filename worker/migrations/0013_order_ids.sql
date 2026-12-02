CREATE TABLE shipment_orders (
  shipment_id TEXT NOT NULL REFERENCES shipments (id) ON DELETE CASCADE,
  order_id TEXT NOT NULL,
  PRIMARY KEY (shipment_id, order_id)
);
INSERT INTO shipment_orders (shipment_id, order_id) SELECT id, order_id FROM shipments WHERE order_id IS NOT NULL;
