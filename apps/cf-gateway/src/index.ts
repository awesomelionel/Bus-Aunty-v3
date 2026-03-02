import { Hono }            from "hono"
import { handleDisplay }   from "./handlers/display"
import { handleRegister }  from "./handlers/register"
import { handleHeartbeat } from "./handlers/heartbeat"
import type { Env }        from "./types"

const app = new Hono<{ Bindings: Env }>()

// Device endpoints
app.post("/api/device/register",  handleRegister)
app.get( "/api/device/display",   handleDisplay)
app.post("/api/device/heartbeat", handleHeartbeat)

// Health check
app.get("/health", (c) => c.json({ ok: true }))

export default app
