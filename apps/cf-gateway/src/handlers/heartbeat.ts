import type { Context } from "hono"
import type { Env } from "../types"

export async function handleHeartbeat(c: Context<{ Bindings: Env }>) {
  const apiKey = c.req.header("X-API-Key")
  if (!apiKey) return c.json({ error: "unauthorized" }, 401)

  const body = await c.req.json<{
    battery?:  number
    rssi?:     number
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
