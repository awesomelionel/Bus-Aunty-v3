# System Architecture Reference

## Traffic Flows

### Hot Path (31M requests/month)
```
ESP32 wakes from deep sleep
  → GET /api/device/display (X-API-Key header)
  → CF Gateway Worker reads KV: device:{api_key}
  → Returns { image_url, refresh_interval } immediately
  → waitUntil: writes last_seen_at to D1 (async, doesn't block response)
  → ESP32 downloads PNG directly from R2 (fixed URL)
  → ESP32 pushes pixels to e-ink panel
  → ESP32 deep sleeps for refresh_interval seconds
```

### Rendering Pipeline
```
Trigger: SchedulerJob (every 30s) finds devices where next_render_at <= now
  → enqueues RenderDeviceJob(device_id) per device due
  → RenderDeviceJob fetches device + widget config from Postgres
  → Calls data source (e.g. bus-timer API) to get live data
  → Computes SHA256 hash of data payload
  → Compares against cached hash in Redis
  → If SAME: skip render, update next_render_at only
  → If DIFFERENT:
      → Rails renders HTML widget template with data injected
      → Ferrum (headless Chrome) screenshots at 800×480
      → ImageMagick converts to 1-bit grayscale PNG
      → Uploads to R2: images/{device_id}.png (overwrites)
      → Writes to KV: device:{api_key} = { image_url, refresh_interval }
      → Updates Device.next_render_at and Device.last_rendered_at in Postgres
      → Caches new data hash in Redis
```

### Device Registration
```
ESP32 first boot (no NVS credentials)
  → Starts SoftAP + captive portal
  → User connects phone, enters WiFi + server URL
  → ESP32 reboots onto home WiFi
  → POST /api/device/register { mac, firmware } to CF Worker
  → CF Worker creates device record in D1, returns api_key
  → CF Worker enqueues device.registered event to CF Queue
  → Rails consumes Queue message, creates Device in Postgres
  → ESP32 stores api_key in NVS flash
  → ESP32 renders QR code: yourapp.com/claim?mac=...
```

### Claiming Flow
```
User scans QR code → yourapp.com/claim?mac=...
  → Logs in if not already
  → Rails links Device to User (device.update! user: current_user)
  → Rails enqueues RenderDeviceJob immediately (first render)
  → After render: KV is populated, device gets real image on next poll
```

## Data Ownership

| Data                          | Store          | Written By      | Read By          |
|-------------------------------|----------------|-----------------|------------------|
| Users, Devices, Widgets       | Postgres       | Rails           | Rails, Sidekiq   |
| Widget config, render schedule| Postgres       | Rails           | Sidekiq          |
| current image_url + interval  | Workers KV     | Rails (Sidekiq) | CF Gateway Worker|
| Device heartbeat, last_seen   | D1             | CF Worker       | Rails (via API)  |
| Rendered PNG images           | R2             | Sidekiq         | ESP32 (direct)   |
| Data hash cache               | Redis          | Sidekiq         | Sidekiq          |

## Key Constraints

- **Render concurrency target**: 8 simultaneous Ferrum renders at peak
- **Peak render rate**: ~14 renders/second (1000 devices, smart TTL distribution)
- **Chrome**: One persistent process, multiple tabs (NOT one process per render)
- **Smart TTL**: Render interval derived from data content, not fixed schedule
  - Bus arriving < 2min  → 20s
  - Bus arriving 2-5min  → 30s  
  - Bus arriving 5-10min → 60s
  - Bus arriving > 10min → 120s
  - Static content       → 900s

## Environment Variables (Rails)
```
DATABASE_URL          Postgres connection string
REDIS_URL             Redis for Sidekiq + render hash cache
CF_ACCOUNT_ID         Cloudflare account ID
CF_API_TOKEN          Cloudflare API token (KV write access)
CF_KV_NAMESPACE_ID    Workers KV namespace ID
CF_QUEUE_CONSUMER_SECRET  Bearer token for CF→Rails webhook
R2_BUCKET             R2 bucket name
R2_ACCOUNT_ID         R2 account ID
R2_ACCESS_KEY_ID      R2 credentials
R2_SECRET_ACCESS_KEY  R2 credentials
R2_PUBLIC_URL         Public base URL for R2 images
BUS_TIMER_API_URL     URL of the existing bus-timer-api CF Worker
INTERNAL_RENDER_SECRET  Bearer token for CF Worker → Rails calls
```

## Environment Variables (CF Gateway Worker)
```
KV binding: DEVICE_CACHE       Workers KV namespace
D1 binding: DEVICES_DB         D1 database
Queue binding: DEVICE_EVENTS   CF Queue for device events
WORKER_SECRET                  Bearer token for internal Worker calls
RAILS_WEBHOOK_URL              URL for CF→Rails Queue consumer endpoint
```
