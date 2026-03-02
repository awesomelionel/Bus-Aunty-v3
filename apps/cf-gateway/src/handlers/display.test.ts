import { describe, it, expect, beforeEach, beforeAll } from "vitest"
import { env, createExecutionContext, waitOnExecutionContext } from "cloudflare:test"
import app from "../index"

describe("GET /api/device/display", () => {
  const validKey = "dev_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  const kvKey    = `device:${validKey}`

  beforeAll(async () => {
    await env.DEVICES_DB.prepare("CREATE TABLE IF NOT EXISTS devices (id INTEGER PRIMARY KEY AUTOINCREMENT, mac_address TEXT NOT NULL UNIQUE, api_key TEXT NOT NULL UNIQUE, firmware_version TEXT, registered_at TEXT NOT NULL DEFAULT (datetime('now')), last_seen_at TEXT, battery_level INTEGER, wifi_rssi INTEGER, rails_synced INTEGER NOT NULL DEFAULT 0)").run()
  })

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
      image_url:        "https://r2.example.com/images/device-123.png",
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
