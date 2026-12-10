CREATE TABLE relay_heartbeat (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  last_polled_at INTEGER NOT NULL
);
