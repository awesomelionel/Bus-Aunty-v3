import { describe, it, expect, beforeAll } from "vitest"
import { env, createExecutionContext, waitOnExecutionContext } from "cloudflare:test"
import app from "../index"

describe("POST /api/device/register", () => {
  const mac = "AA:BB:CC:DD:EE:FF"

  beforeAll(async () => {
    await env.DEVICES_DB.prepare("CREATE TABLE IF NOT EXISTS devices (id INTEGER PRIMARY KEY AUTOINCREMENT, mac_address TEXT NOT NULL UNIQUE, api_key TEXT NOT NULL UNIQUE, firmware_version TEXT, registered_at TEXT NOT NULL DEFAULT (datetime('now')), last_seen_at TEXT, battery_level INTEGER, wifi_rssi INTEGER, rails_synced INTEGER NOT NULL DEFAULT 0)").run()
  })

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
