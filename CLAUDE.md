# EInk Device System — Monorepo

## What This Project Is
A server-managed e-ink display system for ESP32 devices. Users configure their
devices via a Rails dashboard. A rendering service generates PNGs from live data
and stores them in R2. Devices poll a Cloudflare Gateway Worker to get their
image URL and sleep interval, then download the image directly from R2.

## Project Structure
```
apps/rails/        Human-facing Rails app (dashboard, config, rendering)
apps/cf-worker/    Cloudflare Workers (gateway only — no rendering)
apps/firmware/     ESP32-IDF C++ firmware
docs/              Architecture reference and phase instructions
```

## Critical Architecture Rules
- **Devices NEVER talk to Rails directly.** All device requests go through the CF Gateway Worker.
- **Rendering happens in Rails/Sidekiq only.** Never in Cloudflare Workers (CPU billing).
- **R2 image URL per device is FIXED.** Format: `images/{device_id}.png` — overwrite, never create new files.
- **KV is a read cache only.** Rails writes to it after every render. The Gateway reads it. Nothing else touches it.
- **Rails is source of truth.** Postgres holds all config. D1 holds only device heartbeat data written by the Gateway Worker.

## Shared Conventions
- Device API key format: `dev_` + 32 hex chars (e.g. `dev_a1b2c3...`)
- KV key format: `device:{api_key}` → `{ "image_url": "...", "refresh_interval": 30 }`
- R2 image path: `images/{device_id}.png` (always overwrite, never timestamp)
- All timestamps: UTC ISO 8601
- Device auth: `X-API-Key` header on all device→Worker requests
- Internal auth (Rails→CF): `Authorization: Bearer {secret}` header

## Package Boundaries — Never Cross These
- `apps/rails` has NO knowledge of CF Worker internals
- `apps/cf-worker` has NO business logic — it only reads KV and returns data
- `apps/firmware` has NO business logic beyond display + sleep
- Do not import or reference code across package boundaries

## Workflow Rules
1. **Read the phase instruction file before starting any phase.**
   Phase files are in `docs/phases/`. Always read the current phase file first.
2. **Read the package CLAUDE.md before touching that package.**
3. **Tests must pass before committing.** Never commit failing tests.
4. **Commit after every phase completes** using the exact commit message in the phase file.
5. **Run the verification checklist** at the end of each phase before committing.
6. If a test fails, fix it before moving on. Do not skip or comment out tests.
7. Do not move to the next phase until the current phase checklist is fully green.

## Test Philosophy
- Every API endpoint must have a request spec
- Every Sidekiq job must have a job spec
- Every service object must have a unit spec
- Use WebMock to stub all external HTTP calls in tests
- Tests must run in under 60 seconds total per package

## If You Are Unsure
Stop and ask rather than assuming. Especially for:
data model changes, new dependencies, security-related code.
