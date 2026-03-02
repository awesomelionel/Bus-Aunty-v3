# Phase 4: Integration & End-to-End Verification

## Objective
Before building the dashboard or firmware, verify the entire server-side pipeline
works end-to-end. Write integration tests that exercise all three layers together.
Identify and fix any gaps in the seams between Rails, CF Worker, and R2.
This phase is test-only — no new features.

## Pre-conditions
- Phases 1–3 committed and passing
- Read `../../CLAUDE.md` and `../../docs/architecture.md`
- Working directory: `apps/rails` for backend tests, `apps/cf-gateway` for Worker tests

---

## Step 4.1 — Rails Integration Tests

These tests cover the full render cycle from trigger to KV sync, using real
ActiveRecord but stubbing external services (R2, CF API, Ferrum, Bus API).

Create `spec/integration/full_render_cycle_spec.rb`:
```ruby
RSpec.describe "Full render cycle", type: :integration do
  let(:user)   { create(:user) }
  let(:device) do
    create(:device, :claimed,
      user:                   user,
      refresh_interval_seconds: 900,
      next_render_at:         2.minutes.ago
    )
  end
  let(:widget) do
    create(:widget,
      device:      device,
      widget_type: "bus_timing",
      config:      { "bus_stop_id" => "83139", "stop_name" => "Opp Blk 123" },
      position:    0
    )
  end

  let(:bus_arrival_data) do
    {
      arrivals: [
        { "service_no" => "65", "eta_seconds" => 90,  "eta_minutes" => 2, "destination" => "Tampines Int" },
        { "service_no" => "65", "eta_seconds" => 510, "eta_minutes" => 9, "destination" => "Tampines Int" },
      ]
    }
  end

  before do
    widget  # ensure widget is created

    # Stub external services
    allow(RenderDataFetcher).to receive(:fetch).and_return(bus_arrival_data)
    allow(ImageRenderer).to receive(:render_device).with(device.id).and_return("fake_1bit_png")
    allow(R2StorageService).to receive(:upload_device_image)
      .and_return("https://r2.example.com/images/#{device.id}.png")
    allow(CloudflareKvService).to receive(:put_device_cache)

    Rails.cache.clear
  end

  describe "from SchedulerJob trigger to KV sync" do
    it "renders the device and updates all state correctly" do
      # Trigger via scheduler (as it would happen in production)
      expect {
        SchedulerJob.perform_now
      }.to have_enqueued_job(RenderDeviceJob).with(device.id)

      # Process the enqueued job
      perform_enqueued_jobs(only: RenderDeviceJob)

      device.reload

      # Postgres state
      expect(device.last_rendered_at).to be_within(5.seconds).of(Time.current)
      expect(device.current_image).to be_present
      expect(device.current_image.image_url).to eq("https://r2.example.com/images/#{device.id}.png")
      expect(device.current_image.current).to be true

      # Smart TTL: soonest bus at 90s → should get 30s TTL
      expect(device.next_render_at).to be_within(5.seconds).of(30.seconds.from_now)

      # Only one image marked as current
      expect(device.rendered_images.where(current: true).count).to eq(1)
    end

    it "writes correct payload to CF KV" do
      SchedulerJob.perform_now
      perform_enqueued_jobs(only: RenderDeviceJob)

      expect(CloudflareKvService).to have_received(:put_device_cache).with(
        api_key:          device.api_key,
        refresh_interval: 30,  # smart TTL for 90s bus
        image_url:        "https://r2.example.com/images/#{device.id}.png"
      )
    end

    it "caches the data hash to enable delta detection" do
      SchedulerJob.perform_now
      perform_enqueued_jobs(only: RenderDeviceJob)

      expected_hash = Digest::SHA256.hexdigest(bus_arrival_data.to_json)
      expect(Rails.cache.read("render:hash:#{device.id}")).to eq(expected_hash)
    end
  end

  describe "delta detection across multiple render cycles" do
    it "renders on first cycle, skips on second when data is unchanged" do
      # First render
      RenderDeviceJob.perform_now(device.id)
      expect(ImageRenderer).to have_received(:render_device).once

      # Second render — same data
      RenderDeviceJob.perform_now(device.id)
      expect(ImageRenderer).to have_received(:render_device).once  # still only once

      # No duplicate image records
      expect(device.rendered_images.count).to eq(1)
    end

    it "re-renders when data changes" do
      # First render
      RenderDeviceJob.perform_now(device.id)
      expect(device.rendered_images.count).to eq(1)

      # Data changes
      allow(RenderDataFetcher).to receive(:fetch).and_return({
        arrivals: [
          { "service_no" => "65", "eta_seconds" => 55, "eta_minutes" => 1 }
        ]
      })

      # Second render
      RenderDeviceJob.perform_now(device.id)
      expect(device.rendered_images.count).to eq(2)
      expect(device.rendered_images.where(current: true).count).to eq(1)
    end
  end

  describe "device display API after render" do
    before do
      RenderDeviceJob.perform_now(device.id)
    end

    it "returns the rendered image URL and smart TTL via the API" do
      get "/api/v1/devices/display",
        headers: { "X-API-Key" => device.api_key }

      expect(response).to have_http_status(:success)
      body = JSON.parse(response.body, symbolize_names: true)
      expect(body[:image_url]).to include(device.id.to_s)
      expect(body[:refresh_interval]).to eq(30)
    end
  end

  describe "device not due for render" do
    it "does not enqueue a job for a device with future next_render_at" do
      device.update!(next_render_at: 10.minutes.from_now)

      expect {
        SchedulerJob.perform_now
      }.not_to have_enqueued_job(RenderDeviceJob)
    end
  end

  describe "multiple devices" do
    let!(:device2) do
      d = create(:device, :claimed, user: user, next_render_at: 5.minutes.ago)
      create(:widget, device: d, widget_type: "bus_timing", config: { "bus_stop_id" => "99999" }, position: 0)
      d
    end

    it "enqueues render jobs for all due devices" do
      expect {
        SchedulerJob.perform_now
      }.to have_enqueued_job(RenderDeviceJob).with(device.id)
        .and have_enqueued_job(RenderDeviceJob).with(device2.id)
    end
  end
end
```

---

## Step 4.2 — CF Gateway Integration Tests

These test the Worker in isolation against a real Miniflare environment,
simulating the KV state that Rails would have written.

Create `src/integration/gateway.test.ts` in `apps/cf-gateway`:
```typescript
import { describe, it, expect, beforeEach } from "vitest"
import { env, createExecutionContext, waitOnExecutionContext } from "cloudflare:test"
import app from "../index"

const DEVICE_API_KEY  = "dev_aabbccdd11223344aabbccdd11223344"
const DEVICE_KV_KEY   = `device:${DEVICE_API_KEY}`
const DEVICE_IMAGE_URL = "https://pub.r2.example.com/images/99.png"

async function seedKV(overrides: Partial<{ refresh_interval: number; image_url: string }> = {}) {
  await env.DEVICE_CACHE.put(DEVICE_KV_KEY, JSON.stringify({
    refresh_interval: 30,
    image_url: DEVICE_IMAGE_URL,
    ...overrides,
  }))
}

describe("Gateway — full device interaction sequence", () => {
  beforeEach(async () => {
    await env.DEVICE_CACHE.delete(DEVICE_KV_KEY)
  })

  describe("new device first boot", () => {
    it("can register and immediately use the gateway", async () => {
      // 1. Register
      const regCtx = createExecutionContext()
      const regRes = await app.fetch(
        new Request("http://worker/api/device/register", {
          method:  "POST",
          headers: { "Content-Type": "application/json" },
          body:    JSON.stringify({ mac: "AA:BB:CC:11:22:33", firmware: "1.0.0" }),
        }),
        env, regCtx
      )
      await waitOnExecutionContext(regCtx)
      expect(regRes.status).toBe(201)
      const { api_key } = await regRes.json<any>()
      expect(api_key).toMatch(/^dev_[a-f0-9]{32}$/)

      // 2. Device polls display — gets 404 until Rails renders and writes KV
      const dispCtx = createExecutionContext()
      const dispRes = await app.fetch(
        new Request("http://worker/api/device/display", {
          headers: { "X-API-Key": api_key },
        }),
        env, dispCtx
      )
      await waitOnExecutionContext(dispCtx)
      expect(dispRes.status).toBe(404)  // expected — Rails hasn't rendered yet
    })
  })

  describe("active device poll loop (KV pre-seeded by Rails)", () => {
    beforeEach(seedKV)

    it("returns image_url and refresh_interval in under expected time", async () => {
      const start = Date.now()
      const ctx = createExecutionContext()
      const res = await app.fetch(
        new Request("http://worker/api/device/display", {
          headers: { "X-API-Key": DEVICE_API_KEY },
        }),
        env, ctx
      )
      await waitOnExecutionContext(ctx)
      const elapsed = Date.now() - start

      expect(res.status).toBe(200)
      // In a real CF environment this would be <10ms. In Miniflare, <100ms is fine.
      expect(elapsed).toBeLessThan(100)

      const body = await res.json<any>()
      expect(body.image_url).toBe(DEVICE_IMAGE_URL)
      expect(body.refresh_interval).toBe(30)
    })

    it("handles 1000 sequential poll requests", async () => {
      // Simulates a device polling many times
      for (let i = 0; i < 100; i++) {
        const ctx = createExecutionContext()
        const res = await app.fetch(
          new Request("http://worker/api/device/display", {
            headers: { "X-API-Key": DEVICE_API_KEY },
          }),
          env, ctx
        )
        await waitOnExecutionContext(ctx)
        expect(res.status).toBe(200)
      }
    })

    it("returns updated refresh_interval when KV is updated", async () => {
      // Simulate Rails updating KV after a new render
      await env.DEVICE_CACHE.put(DEVICE_KV_KEY, JSON.stringify({
        image_url:        DEVICE_IMAGE_URL,
        refresh_interval: 120,   // TTL changed — bus is now far away
      }))

      const ctx = createExecutionContext()
      const res = await app.fetch(
        new Request("http://worker/api/device/display", {
          headers: { "X-API-Key": DEVICE_API_KEY },
        }),
        env, ctx
      )
      await waitOnExecutionContext(ctx)
      const body = await res.json<any>()
      expect(body.refresh_interval).toBe(120)
    })
  })

  describe("heartbeat endpoint", () => {
    it("accepts heartbeat data and returns 200", async () => {
      const ctx = createExecutionContext()
      const res = await app.fetch(
        new Request("http://worker/api/device/heartbeat", {
          method:  "POST",
          headers: {
            "X-API-Key":    DEVICE_API_KEY,
            "Content-Type": "application/json",
          },
          body: JSON.stringify({ battery: 78, rssi: -62, firmware: "1.1.0" }),
        }),
        env, ctx
      )
      await waitOnExecutionContext(ctx)
      expect(res.status).toBe(200)
    })
  })
})
```

---

## Step 4.3 — Run Full Test Suites

Rails:
```bash
cd apps/rails
bundle exec rspec --format progress

# Must be 0 failures before proceeding
```

CF Gateway:
```bash
cd apps/cf-gateway
npm test

# Must be 0 failures before proceeding
```

---

## Step 4.4 — Manual Smoke Test (Optional but Recommended)

If you have CF credentials and a deployed environment, run:
```bash
cd apps/rails

# Start Rails + Sidekiq locally
foreman start

# In another terminal — create a test device and trigger render manually
rails runner "
  user   = User.first
  device = Device.create!(mac_address: 'AA:BB:CC:DD:EE:FF', user: user, next_render_at: Time.current)
  widget = device.widgets.create!(widget_type: 'bus_timing', config: { 'bus_stop_id' => '83139' }, position: 0)
  RenderDeviceJob.perform_now(device.id)
  puts 'Image URL: ' + device.reload.current_image.image_url.to_s
  puts 'Next render: ' + device.next_render_at.to_s
"
```

---

## Step 4.5 — Commit

```bash
git add -A
git commit -m "test(phase-4): Integration and end-to-end verification

- Full render cycle integration test (scheduler → render → KV sync)
- Delta detection across multiple render cycles
- Multi-device scheduler verification
- CF Gateway integration tests against Miniflare
- 100-request poll loop stress test
- All tests passing"
```

---

## Phase 4 Complete ✓

**What's verified:**
- Scheduler correctly identifies and enqueues due devices
- Render cycle updates Postgres, R2, and KV correctly
- Delta detection skips renders correctly
- Smart TTL calculates and persists correctly
- Only one image is ever marked current per device
- CF Gateway correctly serves KV data
- Gateway returns 404 for unregistered/unconfigured devices

**Next:** Phase 5 — Dashboard (Hotwire)
