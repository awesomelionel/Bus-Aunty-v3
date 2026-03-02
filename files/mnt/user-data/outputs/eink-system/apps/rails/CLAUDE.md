# Rails App — Package Context

## What This Package Does
Human-facing dashboard and background rendering. This package handles:
- User authentication (Devise)
- Device claiming and configuration
- Widget management per device
- Background rendering via Sidekiq + Ferrum + ImageMagick
- Scheduling renders (sidekiq-cron)
- Uploading rendered PNGs to R2
- Syncing device config to CF Workers KV

## What This Package Does NOT Do
- Handle live device poll requests (those go to CF Gateway Worker)
- Store images (images go to R2)
- Use Satori, resvg-wasm, or any WASM rendering

## Tech Stack
- Rails 8, PostgreSQL, Sidekiq + sidekiq-cron, Redis
- Devise for auth, Hotwire (Turbo + Stimulus) for UI
- Ferrum for headless Chrome screenshots
- ImageMagick (via mini_magick + image_processing) for 1-bit conversion
- aws-sdk-s3 for R2 uploads (S3-compatible)
- HTTParty for outbound HTTP
- RSpec + FactoryBot + WebMock for testing

## Naming Conventions
- Models: singular PascalCase (Device, Widget, RenderedImage)
- Controllers: plural (DevicesController, WidgetsController)
- Services: descriptive noun (CloudflareKvService, R2Service, Renderer)
- Jobs: verb + noun + Job (RenderDeviceJob, DeviceSchedulerJob)
- Data fetchers: DataFetchers::{WidgetType} module

## Key ENV Variables (must be set, never hardcoded)
- DATABASE_URL, REDIS_URL
- CF_ACCOUNT_ID, CF_API_TOKEN, CF_KV_NAMESPACE_ID
- R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY
- R2_BUCKET_NAME, R2_PUBLIC_URL_BASE
- BUS_TIMER_API_URL
- RENDER_INTERNAL_TOKEN
- SIDEKIQ_WEB_USER, SIDEKIQ_WEB_PASSWORD

## Testing Rules — Non-Negotiable
- ALL tests use WebMock — no real HTTP calls ever
- Chrome is NEVER spawned in tests — Renderer.render is always mocked
- R2 uploads are NEVER made in tests — R2Service is stubbed
- CF KV API calls are NEVER made — stubbed with WebMock

## R2 Key Convention (CRITICAL)
Always: images/{device_id}.png — fixed key, always overwritten.
Never add timestamps or sequence numbers. URL per device never changes.

## KV Sync Rule
Call CloudflareKvService.put AFTER R2 upload succeeds and Postgres updated.
If KV sync fails: log error, do not fail the job. Will retry next render.

## Current Phase
Run: git log --oneline -10
Then read: docs/phases/PHASE_N.md for the next incomplete phase.
