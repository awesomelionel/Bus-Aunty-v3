CREATE TABLE IF NOT EXISTS devices (
  id               INTEGER PRIMARY KEY AUTOINCREMENT,
  mac_address      TEXT    NOT NULL UNIQUE,
  api_key          TEXT    NOT NULL UNIQUE,
  firmware_version TEXT,
  registered_at    TEXT    NOT NULL DEFAULT (datetime('now')),
  last_seen_at     TEXT,
  battery_level    INTEGER,
  wifi_rssi        INTEGER,
  rails_synced     INTEGER NOT NULL DEFAULT 0  -- 0=pending, 1=synced
);

CREATE INDEX IF NOT EXISTS idx_devices_api_key  ON devices(api_key);
CREATE INDEX IF NOT EXISTS idx_devices_mac      ON devices(mac_address);
CREATE INDEX IF NOT EXISTS idx_devices_unsynced ON devices(rails_synced) WHERE rails_synced = 0;
