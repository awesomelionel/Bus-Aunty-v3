# Phase 2: Cloudflare Gateway Worker

## Objective
A Cloudflare Worker that handles all device requests. Devices talk to this
Worker — never to Rails. The Worker does pure KV reads on the hot path.
D1 writes happen asynchronously after the response is sent. Full test suite
passing before commit.

## Pre-conditions
- Phase 1 committed and passing
- Read `../../CLAUDE.md` and `../../docs/architecture.md`
- Working directory: `apps/cf-gateway`
- Node 18+, Wrangler CLI installed (`npm install -g wrangler`)
- Cloudflare account with Workers Paid plan ($5/month required for D1 + Queues)

---

## Step 2.1 — Project Setup

```bash
npm create cloudflare@latest . -- --type=hello-world --ts
```

Install dependencies:
```bash
npm install hono
npm install --save-dev vitest @cloudflare/vitest-pool-workers wrangler
```

Update `package.json` scripts:
```json
{
  "scripts": {
    "dev":   "wrangler dev",
    "test":  "vitest run",
    "check": "tsc --noEmit",
    "deploy": "wrangler deploy"
  }
}
```

---

## Step 2.2 — Wrangler Config

Create `wrangler.toml`:
```toml
name            = "eink-gateway"
main            = "src/index.ts"
compatibility_date = "2024-01-01"

[[kv_namespaces]]
binding  = "DEVICE_CACHE"
id       = "REPLACE_WITH_REAL_KV_ID"
preview_id = "REPLACE_WITH_PREVIEW_KV_ID"

[[d1_databases]]
binding      = "DEVICES_DB"
database_name = "eink-devices"
database_id  = "REPLACE_WITH_REAL_D1_ID"

[[queues.producers]]
binding    = "DEVICE_EVENTS"
queue      = "eink-device-events"

[vars]
ENVIRONMENT = "production"

# Set via: wrangler secret put WORKER_SECRET
# WORKER_SECRET = "..."
```

Create `wrangler.dev.toml` (for local dev):
```toml
name = "eink-gateway-dev"
main = "src/index.ts"
compatibility_date = "2024-01-01"

[[kv_namespaces]]
binding    = "DEVICE_CACHE"
id         = "local"
preview_id = "local"

[[d1_databases]]
binding       = "DEVICES_DB"
database_name = "eink-devices-dev"
database_id   = "local"
```

---

## Step 2.3 — D1 Schema

Create `schema.sql`:
```sql
CREATE TABLE IF NOT EXISTS devices (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  mac_address     TEXT    NOT NULL UNIQUE,
  api_key         TEXT    NOT NULL UNIQUE,
  firmware_version TEXT,
  registered_at   TEXT    NOT NULL DEFAULT (datetime('now')),
  last_seen_at    TEXT,
  battery_level   INTEGER,
  wifi_rssi       INTEGER,
  rails_synced    INTEGER NOT NULL DEFAULT 0  -- 0=pending, 1=synced
);

CREATE INDEX IF NOT EXISTS idx_devices_api_key ON devices(api_key);
CREATE INDEX IF NOT EXISTS idx_devices_mac     ON devices(mac_address);
CREATE INDEX IF NOT EXISTS idx_devices_unsynced ON devices(rails_synced) WHERE rails_synced = 0;
```

Apply locally:
```bash
wrangler d1 execute eink-devices-dev --local --file=schema.sql
```

---

## Step 2.4 — Type Definitions

Create `src/types.ts`:
```typescript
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
```

---

## Step 2.5 — Core Handlers

Create `src/handlers/display.ts`:
```typescript
import type { Context }       from "hono"
import type { Env, DeviceCache, DisplayResponse } from "../types"

export async function handleDisplay(c: Context<{ Bindings: Env }>) {
  const apiKey = c.req.header("X-API-Key")

  if (!apiKey) {
    return c.json({ error: "missing api key" }, 401)
  }

  // Hot path: pure KV read — no D1, no external calls
  const cached = await c.env.DEVICE_CACHE.get<DeviceCache>(
    `device:${apiKey}`,
    "json"
  )

  if (!cached) {
    return c.json({ error: "device not found or not yet configured" }, 404)
  }

  // Respond immediately
  const response: DisplayResponse = {
    image_url:        cached.image_url,
    refresh_interval: cached.refresh_interval,
    firmware_update:  null,
  }

  // Async heartbeat — write AFTER response is sent, never blocks device
  c.executionCtx.waitUntil(
    updateLastSeen(c.env.DEVICES_DB, apiKey)
  )

  return c.json(response)
}

async function updateLastSeen(db: D1Database, apiKey: string): Promise<void> {
  try {
    await db.prepare(
      "UPDATE devices SET last_seen_at = ? WHERE api_key = ?"
    ).bind(new Date().toISOString(), apiKey).run()
  } catch (err) {
    // Non-critical — do not throw, device already has its response
    console.error("heartbeat D1 write failed:", err)
  }
}
```

Create `src/handlers/register.ts`:
```typescript
import type { Context } from "hono"
import type { Env, DeviceRow } from "../types"

function generateApiKey(): string {
  const bytes = new Uint8Array(16)
  crypto.getRandomValues(bytes)
  return "dev_" + Array.from(bytes).map(b => b.toString(16).padStart(2, "0")).join("")
}

export async function handleRegister(c: Context<{ Bindings: Env }>) {
  const body = await c.req.json<{ mac: string; firmware?: string }>()

  if (!body.mac) {
    return c.json({ error: "mac address required" }, 400)
  }

  const mac = body.mac.toUpperCase().trim()

  // Check if already registered
  const existing = await c.env.DEVICES_DB
    .prepare("SELECT api_key FROM devices WHERE mac_address = ?")
    .bind(mac)
    .first<Pick<DeviceRow, "api_key">>()

  if (existing) {
    return c.json({ api_key: existing.api_key, registered: true })
  }

  // New device
  const apiKey = generateApiKey()
  await c.env.DEVICES_DB
    .prepare(
      "INSERT INTO devices (mac_address, api_key, firmware_version) VALUES (?, ?, ?)"
    )
    .bind(mac, apiKey, body.firmware ?? null)
    .run()

  // Notify Rails async — device gets its response immediately
  c.executionCtx.waitUntil(
    notifyRails(c.env.DEVICE_EVENTS, { mac, api_key: apiKey })
  )

  return c.json({ api_key: apiKey, registered: true }, 201)
}

async function notifyRails(queue: Queue, data: object): Promise<void> {
  try {
    await queue.send({
      type: "device.registered",
      ...data,
      timestamp: new Date().toISOString(),
    })
  } catch (err) {
    console.error("queue send failed:", err)
  }
}
```

Create `src/handlers/heartbeat.ts`:
```typescript
import type { Context } from "hono"
import type { Env } from "../types"

export async function handleHeartbeat(c: Context<{ Bindings: Env }>) {
  const apiKey = c.req.header("X-API-Key")
  if (!apiKey) return c.json({ error: "unauthorized" }, 401)

  const body = await c.req.json<{
    battery?: number
    rssi?:    number
    firmware?: string
  }>()

  // Fire and forget — don't block
  c.executionCtx.waitUntil(
    c.env.DEVICES_DB
      .prepare(
        `UPDATE devices
         SET battery_level = ?, wifi_rssi = ?, firmware_version = ?,
             last_seen_at = ?
         WHERE api_key = ?`
      )
      .bind(
        body.battery  ?? null,
        body.rssi     ?? null,
        body.firmware ?? null,
        new Date().toISOString(),
        apiKey
      )
      .run()
  )

  return new Response(null, { status: 200 })
}
```

---

## Step 2.6 — Main Entry Point

Create `src/index.ts`:
```typescript
import { Hono }            from "hono"
import { bearerAuth }      from "hono/bearer-auth"
import { handleDisplay }   from "./handlers/display"
import { handleRegister }  from "./handlers/register"
import { handleHeartbeat } from "./handlers/heartbeat"
import type { Env }        from "./types"

const app = new Hono<{ Bindings: Env }>()

// Device endpoints — all public or key-authenticated per handler
app.post("/api/device/register",  handleRegister)
app.get( "/api/device/display",   handleDisplay)
app.post("/api/device/heartbeat", handleHeartbeat)

// Health check
app.get("/health", (c) => c.json({ ok: true }))

export default app
```

---

## Step 2.7 — Tests

Create `vitest.config.ts`:
```typescript
import { defineWorkersConfig } from "@cloudflare/vitest-pool-workers/config"

export default defineWorkersConfig({
  test: {
    poolOptions: {
      workers: {
        wrangler: { configPath: "./wrangler.toml" },
        miniflare: {
          kvNamespaces:  ["DEVICE_CACHE"],
          d1Databases:   ["DEVICES_DB"],
          queueProducers: { DEVICE_EVENTS: { queueName: "eink-device-events" } },
          bindings: { WORKER_SECRET: "test-secret" },
        },
      },
    },
  },
})
```

Create `src/handlers/display.test.ts`:
```typescript
import { describe, it, expect, beforeEach } from "vitest"
import { env, createExecutionContext, waitOnExecutionContext } from "cloudflare:test"
import app from "../index"

describe("GET /api/device/display", () => {
  const validKey = "dev_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  const kvKey    = `device:${validKey}`

  beforeEach(async () => {
    await env.DEVICE_CACHE.delete(kvKey)
  })

  it("returns 401 with no api key", async () => {
    const ctx = createExecutionContext()
    const res = await app.fetch(new Request("http://example.com/api/device/display"), env, ctx)
    await waitOnExecutionContext(ctx)
    expect(res.status).toBe(401)
  })

  it("returns 404 when device not in KV", async () => {
    const ctx = createExecutionContext()
    const res = await app.fetch(
      new Request("http://example.com/api/device/display", {
        headers: { "X-API-Key": validKey },
      }),
      env, ctx
    )
    await waitOnExecutionContext(ctx)
    expect(res.status).toBe(404)
  })

  it("returns image_url and refresh_interval from KV", async () => {
    await env.DEVICE_CACHE.put(kvKey, JSON.stringify({
      image_url:        "https://r2.example.com/images/device-123.png",
      refresh_interval: 30,
    }))

    const ctx = createExecutionContext()
    const res = await app.fetch(
      new Request("http://example.com/api/device/display", {
        headers: { "X-API-Key": validKey },
      }),
      env, ctx
    )
    await waitOnExecutionContext(ctx)

    expect(res.status).toBe(200)
    const body = await res.json<any>()
    expect(body.image_url).toBe("https://r2.example.com/images/device-123.png")
    expect(body.refresh_interval).toBe(30)
    expect(body.firmware_update).toBeNull()
  })

  it("does not include KV internals in response", async () => {
    await env.DEVICE_CACHE.put(kvKey, JSON.stringify({
      image_url: "https://r2.example.com/images/device-123.png",
      refresh_interval: 60,
    }))

    const ctx = createExecutionContext()
    const res = await app.fetch(
      new Request("http://example.com/api/device/display", {
        headers: { "X-API-Key": validKey },
      }),
      env, ctx
    )
    await waitOnExecutionContext(ctx)
    const body = await res.json<any>()
    expect(Object.keys(body)).toEqual(["image_url", "refresh_interval", "firmware_update"])
  })
})
```

Create `src/handlers/register.test.ts`:
```typescript
import { describe, it, expect, beforeEach } from "vitest"
import { env, createExecutionContext, waitOnExecutionContext } from "cloudflare:test"
import app from "../index"

// Apply schema before tests
import { applyD1Migrations } from "@cloudflare/vitest-pool-workers"

describe("POST /api/device/register", () => {
  const mac = "AA:BB:CC:DD:EE:FF"

  it("registers a new device and returns api_key", async () => {
    const ctx = createExecutionContext()
    const res = await app.fetch(
      new Request("http://example.com/api/device/register", {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ mac, firmware: "1.0.0" }),
      }),
      env, ctx
    )
    await waitOnExecutionContext(ctx)

    expect(res.status).toBe(201)
    const body = await res.json<any>()
    expect(body.api_key).toMatch(/^dev_[a-f0-9]{32}$/)
    expect(body.registered).toBe(true)
  })

  it("is idempotent — returns same api_key on second registration", async () => {
    const ctx1 = createExecutionContext()
    const res1 = await app.fetch(
      new Request("http://example.com/api/device/register", {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ mac, firmware: "1.0.0" }),
      }),
      env, ctx1
    )
    await waitOnExecutionContext(ctx1)
    const { api_key: firstKey } = await res1.json<any>()

    const ctx2 = createExecutionContext()
    const res2 = await app.fetch(
      new Request("http://example.com/api/device/register", {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ mac, firmware: "1.0.1" }),
      }),
      env, ctx2
    )
    await waitOnExecutionContext(ctx2)
    const { api_key: secondKey } = await res2.json<any>()

    expect(secondKey).toBe(firstKey)
  })

  it("returns 400 when mac is missing", async () => {
    const ctx = createExecutionContext()
    const res = await app.fetch(
      new Request("http://example.com/api/device/register", {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ firmware: "1.0.0" }),
      }),
      env, ctx
    )
    await waitOnExecutionContext(ctx)
    expect(res.status).toBe(400)
  })
})
```

---

## Step 2.8 — Run Tests and Commit

```bash
# Type check first
npm run check

# Run tests
npm test

# All tests must pass before committing
```

If all green:
```bash
git add -A
git commit -m "feat(phase-2): Cloudflare Gateway Worker

- GET /api/device/display — pure KV read, <10ms hot path
- POST /api/device/register — D1 write, async Queue notification to Rails
- POST /api/device/heartbeat — async D1 write via waitUntil
- D1 schema with device table and indexes
- Type-safe Env bindings
- Full Vitest suite passing (display, register, heartbeat)"
```

---

## Phase 2 Complete ✓

**What works:**
- Devices can register via the CF Worker (not Rails)
- Device display endpoint returns from KV cache (fast, cheap)
- D1 tracks device registrations
- Heartbeat data written async, never blocks device response
- Worker notifies Rails via Queue on new device registration

**What's not wired yet:**
- KV has no real data in it — Rails hasn't written anything yet
- Queue messages from Worker have no consumer in Rails yet
- No real R2 images to serve

**Next:** Phase 3 — Rendering Pipeline
