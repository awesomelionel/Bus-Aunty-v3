# Architectural Decision Records

## ADR-001: Rendering on Rails/Sidekiq, not Cloudflare Workers

**Date:** Initial design  
**Status:** Decided

**Context:** Server-side rendering needed for 1000+ devices. Cloudflare Workers
bills per CPU-ms. Satori + resvg-wasm renders cost 200-500ms each. At 1000
devices with 30s intervals this would cost $89,000-$518,000/month.

**Decision:** Run rendering on Fly.io via Ferrum (headless Chrome) + ImageMagick.
Flat monthly cost (~$62/month) regardless of render volume.

**Consequences:** Need to run Chrome on the server. Concurrency managed by
Sidekiq thread count. Cannot use CF Worker features (DOs, KV bindings) for rendering.

---

## ADR-002: Fixed R2 URL per device

**Date:** Initial design  
**Status:** Decided

**Context:** Naive approach creates new R2 object per render → unbounded storage growth.

**Decision:** Each device has exactly one R2 object: `images/{device_id}.png`.
Every render overwrites it. URL never changes.

**Consequences:** KV entry for gateway is stable (image_url never changes, only
refresh_interval does). No cleanup jobs needed. Old images are automatically
replaced.

---

## ADR-003: Gateway Worker does zero rendering, zero business logic

**Date:** Initial design  
**Status:** Decided

**Context:** 30M+ device requests/month. Must be fast and cheap.

**Decision:** Gateway Worker is a pure KV read. No D1 queries on the hot path.
No rendering. No config logic. D1 writes (heartbeat) happen via waitUntil()
after response is sent.

**Consequences:** KV must be kept in sync by Rails after every render.
If KV write fails, device gets stale refresh_interval until next render.

---

## ADR-004: Delta detection before every render

**Date:** Initial design  
**Status:** Decided

**Context:** Bus arrival data changes frequently but not on every tick.
Rendering unchanged data wastes CPU and Chrome invocations.

**Decision:** Before every render, SHA256 hash the fetched data payload.
Compare against Redis-cached hash. Skip render (but update next_render_at)
if hash matches.

**Consequences:** Devices may show slightly stale data during unchanged periods.
Acceptable — they're showing the same image they'd get from a fresh render anyway.

---
<!-- Add new ADRs below this line -->
