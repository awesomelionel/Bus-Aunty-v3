# apps/cf-gateway

Cloudflare Worker. Device-facing only. No business logic.

## Key rules
- GET /api/device/display: pure KV read. No D1. No external calls.
- D1 writes (heartbeat) use ctx.waitUntil() — response sent first
- KV key: device:{api_key} → { image_url, refresh_interval }

## Testing: Vitest + Miniflare. npm test must pass before commit.
