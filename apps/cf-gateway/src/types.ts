export interface Env {
  DEVICE_CACHE:  KVNamespace
  DEVICES_DB:    D1Database
  DEVICE_EVENTS: Queue
  WORKER_SECRET: string
}

// Shape stored in KV per device
// key: device:{api_key}
export interface DeviceCache {
  refresh_interval: number   // seconds
  image_url:        string   // fixed R2 URL — never changes
}

// Shape returned to device
export interface DisplayResponse {
  image_url:        string
  refresh_interval: number
  firmware_update:  string | null
}

// D1 device row
export interface DeviceRow {
  id:               number
  mac_address:      string
  api_key:          string
  firmware_version: string | null
  registered_at:    string
  last_seen_at:     string | null
  battery_level:    number | null
  wifi_rssi:        number | null
  rails_synced:     number
}
