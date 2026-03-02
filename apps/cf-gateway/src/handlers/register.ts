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

  // Check if already registered — idempotent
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
