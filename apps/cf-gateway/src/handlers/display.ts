import type { Context } from "hono"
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
