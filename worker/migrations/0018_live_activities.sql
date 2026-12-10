CREATE TABLE live_activity_start_tokens (
  device_token TEXT PRIMARY KEY NOT NULL,
  push_token TEXT NOT NULL,
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

CREATE TABLE live_activity_starts (
  activity_key TEXT PRIMARY KEY NOT NULL,
  day TEXT NOT NULL,
  place TEXT,
  started_at INTEGER NOT NULL,
  content TEXT NOT NULL,
  ended_at INTEGER
);

CREATE INDEX live_activity_starts_running ON live_activity_starts (ended_at, day);

CREATE TABLE live_activities (
  activity_key TEXT NOT NULL,
  device_token TEXT NOT NULL,
  push_token TEXT NOT NULL,
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  PRIMARY KEY (activity_key, device_token)
);
