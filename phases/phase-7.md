# Phase 7: Hardening & Production Readiness

## Objective
The system works end-to-end. This phase closes the gaps that matter at scale:
error observability, rate limiting, graceful degradation, render concurrency
control, and deployment configuration. Everything must be tested.

## Pre-conditions
- Phases 1–6 committed and passing
- Read `../../CLAUDE.md` and `../../docs/architecture.md`

---

## Step 7.1 — Render Concurrency Control

At peak, 1000 devices could all become due for render simultaneously after a
restart. Without throttling, Sidekiq would launch 1000 Chrome tabs at once,
exhausting memory. Add concurrency control.

`app/jobs/render_device_job.rb` — add at top:
```ruby
sidekiq_options queue:       :rendering,
                retry:       3,
                dead:        false,
                concurrency: 8  # max 8 render jobs at once
```

Update `config/sidekiq.yml`:
```yaml
:concurrency: 20        # total Sidekiq threads
:queues:
  - [rendering, 8]      # 8 threads for rendering (matches concurrency limit)
  - [default, 8]
  - [low, 4]
```

Add render queue monitoring to the dashboard:
```ruby
# app/helpers/dashboard_helper.rb
def render_queue_depth
  Sidekiq::Queue.new("rendering").size
end
```

---

## Step 7.2 — Device Health Tracking

Track render failures per device so the dashboard can surface stuck devices.

Add migration:
```ruby
add_column :devices, :render_failed_at, :datetime
add_column :devices, :render_error_count, :integer, default: 0, null: false
```

Update `RenderDeviceJob` error handling:
```ruby
rescue ImageRenderer::RenderError, R2StorageService::UploadError => e
  device.increment!(:render_error_count)
  device.update!(render_failed_at: Time.current)
  Rails.logger.error "Render failed for device #{device_id}: #{e.message}"
  raise  # let Sidekiq retry

# On success, clear failure state:
device.update!(render_failed_at: nil, render_error_count: 0)
```

Add to dashboard device card:
```erb
<% if device.render_failed_at %>
  <span class="badge badge-error" title="Last render failed <%= time_ago_in_words(device.render_failed_at) %> ago">
    ⚠ Render error
  </span>
<% end %>
```

---

## Step 7.3 — Rate Limiting the Gateway Worker

Protect against a runaway device hammering the Worker (firmware bug, stuck in
a tight loop without deep sleep).

Add to `apps/cf-gateway/src/middleware/rate_limit.ts`:
```typescript
export async function rateLimitDevice(
  apiKey:  string,
  kv:      KVNamespace,
  limit:   number = 10,   // max requests per window
  window:  number = 60    // window in seconds
): Promise<boolean> {
  const key = `ratelimit:${apiKey}`
  const current = parseInt(await kv.get(key) ?? "0")

  if (current >= limit) return false  // rate limited

  await kv.put(key, String(current + 1), { expirationTtl: window })
  return true
}
```

Apply in display handler:
```typescript
const allowed = await rateLimitDevice(apiKey, c.env.DEVICE_CACHE)
if (!allowed) {
  return c.json({ error: "rate limited" }, 429)
}
```

---

## Step 7.4 — Graceful Rendering Degradation

If the bus API is down during a render, show the last known data rather than an
error screen. Cache the last successful data payload per device.

Update `RenderDeviceJob`:
```ruby
def perform(device_id)
  device = Device.includes(:widgets).find(device_id)

  # Fetch data — fall back to cached if API unavailable
  data = begin
    RenderDataFetcher.fetch(device).tap do |fresh|
      # Cache successful fetch for fallback
      Rails.cache.write("render:last_data:#{device_id}", fresh, expires_in: 24.hours)
    end
  rescue => e
    Rails.logger.warn "Data fetch failed, using cached: #{e.message}"
    Rails.cache.read("render:last_data:#{device_id}") || { arrivals: [], error: "Data unavailable" }
  end

  # rest of job...
end
```

---

## Step 7.5 — Fly.io Deployment Config

Create `apps/rails/fly.toml`:
```toml
app    = "eink-system"
region = "sin"    # Singapore — closest to your devices

[build]
  dockerfile = "Dockerfile"

[env]
  RAILS_ENV          = "production"
  RAILS_LOG_TO_STDOUT = "true"
  RAILS_SERVE_STATIC_FILES = "true"

[processes]
  web    = "bundle exec puma -C config/puma.rb"
  worker = "bundle exec sidekiq -C config/sidekiq.yml"

[[services]]
  internal_port = 3000
  protocol      = "tcp"

  [services.concurrency]
    type       = "requests"
    hard_limit = 25
    soft_limit = 20

  [[services.ports]]
    handlers = ["http"]
    port     = 80

  [[services.ports]]
    handlers = ["tls", "http"]
    port     = 443

[[vm]]
  size   = "performance-4x"   # 4 vCPU, 8GB RAM

[mounts]
  source = "eink_data"
  destination = "/data"
```

Create `apps/rails/Dockerfile`:
```dockerfile
FROM ruby:3.3-slim AS base

RUN apt-get update -qq && apt-get install -y \
    build-essential \
    libpq-dev \
    curl \
    git \
    # Chrome dependencies
    chromium \
    chromium-driver \
    fonts-liberation \
    fonts-noto \
    libglib2.0-0 \
    libnss3 \
    libatk1.0-0 \
    libatk-bridge2.0-0 \
    libdrm2 \
    libxcomposite1 \
    libxdamage1 \
    libxrandr2 \
    libgbm1 \
    libxss1 \
    libasound2 \
    # ImageMagick
    imagemagick \
    && rm -rf /var/lib/apt/lists/*

ENV CHROME_PATH=/usr/bin/chromium
ENV WORKDIR /rails

WORKDIR $WORKDIR

COPY Gemfile Gemfile.lock ./
RUN bundle install --jobs 4 --retry 3

COPY . .

RUN bundle exec rails assets:precompile

EXPOSE 3000
```

---

## Step 7.6 — CF Gateway Deployment

Create `apps/cf-gateway/.github/workflows/deploy.yml`:
```yaml
name: Deploy CF Gateway
on:
  push:
    branches: [main]
    paths:    ["apps/cf-gateway/**"]

jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: "20"
      - run: npm ci
        working-directory: apps/cf-gateway
      - run: npm test
        working-directory: apps/cf-gateway
      - run: npx wrangler deploy
        working-directory: apps/cf-gateway
        env:
          CLOUDFLARE_API_TOKEN: ${{ secrets.CF_API_TOKEN }}
```

---

## Step 7.7 — Hardening Tests

`spec/jobs/render_device_job_hardening_spec.rb`:
```ruby
RSpec.describe "RenderDeviceJob hardening", type: :job do
  let(:device) { create(:device, :claimed, :with_widget) }

  describe "data fetch fallback" do
    it "renders with cached data when bus API is down" do
      cached = { arrivals: [{ "service_no" => "65", "eta_seconds" => 300 }] }
      Rails.cache.write("render:last_data:#{device.id}", cached)

      allow(RenderDataFetcher).to receive(:fetch).and_raise(StandardError, "API down")
      allow(ImageRenderer).to receive(:render_device).and_return("png")
      allow(R2StorageService).to receive(:upload_device_image).and_return("https://r2.example.com/img.png")
      allow(CloudflareKvService).to receive(:put_device_cache)

      expect {
        RenderDeviceJob.perform_now(device.id)
      }.not_to raise_error

      expect(ImageRenderer).to have_received(:render_device)
    end

    it "renders error state when API is down and no cache" do
      allow(RenderDataFetcher).to receive(:fetch).and_raise(StandardError, "API down")
      allow(ImageRenderer).to receive(:render_device).and_return("png")
      allow(R2StorageService).to receive(:upload_device_image).and_return("https://r2.example.com/img.png")
      allow(CloudflareKvService).to receive(:put_device_cache)
      Rails.cache.delete("render:last_data:#{device.id}")

      RenderDeviceJob.perform_now(device.id)
      # Should render with error state data, not crash
      expect(ImageRenderer).to have_received(:render_device)
    end
  end

  describe "failure tracking" do
    it "increments render_error_count on failure" do
      allow(RenderDataFetcher).to receive(:fetch).and_return({ arrivals: [] })
      allow(ImageRenderer).to receive(:render_device)
        .and_raise(ImageRenderer::RenderError, "Chrome OOM")
      allow(Rails.cache).to receive(:read).and_return(nil)

      expect {
        RenderDeviceJob.perform_now(device.id) rescue nil
      }.to change { device.reload.render_error_count }.by(1)

      expect(device.reload.render_failed_at).to be_present
    end

    it "clears failure state on successful render" do
      device.update!(render_error_count: 3, render_failed_at: 1.hour.ago)

      allow(RenderDataFetcher).to receive(:fetch).and_return({ arrivals: [] })
      allow(ImageRenderer).to receive(:render_device).and_return("png")
      allow(R2StorageService).to receive(:upload_device_image).and_return("https://r2.example.com/img.png")
      allow(CloudflareKvService).to receive(:put_device_cache)

      RenderDeviceJob.perform_now(device.id)

      device.reload
      expect(device.render_error_count).to eq(0)
      expect(device.render_failed_at).to be_nil
    end
  end
end
```

`src/middleware/rate_limit.test.ts` in `apps/cf-gateway`:
```typescript
import { describe, it, expect, beforeEach } from "vitest"
import { env } from "cloudflare:test"
import { rateLimitDevice } from "../src/middleware/rate_limit"

describe("rateLimitDevice", () => {
  const apiKey = "dev_testkey"

  beforeEach(async () => {
    await env.DEVICE_CACHE.delete(`ratelimit:${apiKey}`)
  })

  it("allows requests under the limit", async () => {
    for (let i = 0; i < 9; i++) {
      const allowed = await rateLimitDevice(apiKey, env.DEVICE_CACHE, 10, 60)
      expect(allowed).toBe(true)
    }
  })

  it("blocks requests over the limit", async () => {
    for (let i = 0; i < 10; i++) {
      await rateLimitDevice(apiKey, env.DEVICE_CACHE, 10, 60)
    }
    const blocked = await rateLimitDevice(apiKey, env.DEVICE_CACHE, 10, 60)
    expect(blocked).toBe(false)
  })

  it("different devices have independent limits", async () => {
    const key2 = "dev_otherkey"
    for (let i = 0; i < 10; i++) {
      await rateLimitDevice(apiKey, env.DEVICE_CACHE, 10, 60)
    }
    const key2Allowed = await rateLimitDevice(key2, env.DEVICE_CACHE, 10, 60)
    expect(key2Allowed).toBe(true)
  })
})
```

---

## Step 7.8 — Final Full Test Run

Before the final commit, run everything:

```bash
# Rails
cd apps/rails
bundle exec rspec --format progress
# expect: 0 failures, >90% coverage

# CF Gateway
cd apps/cf-gateway
npm test
# expect: 0 failures

# Type check
npm run check
# expect: 0 errors
```

---

## Step 7.9 — Commit

```bash
git add -A
git commit -m "feat(phase-7): Hardening and production readiness

- Sidekiq render concurrency capped at 8 (prevents Chrome OOM at peak)
- Device render_failed_at + render_error_count tracking
- Dashboard shows ⚠ badge for devices with render errors
- Data fetch fallback: use cached data when bus API is down
- CF Gateway rate limiting: 10 req/min per device (runaway firmware protection)
- Fly.io deployment config (performance-4x, Singapore region)
- Dockerfile with Chrome + ImageMagick on slim Ruby base
- CF Worker GitHub Actions deploy workflow
- Hardening test suite: fallback, failure tracking, rate limiting
- Full test suites passing: Rails RSpec + CF Worker Vitest"
```

---

## Phase 7 Complete ✓

**What's production-ready:**
- Render concurrency won't OOM under burst load
- Failed renders are visible on the dashboard
- Bus API downtime degrades gracefully (cached data)
- Runaway devices are rate-limited at the gateway
- Deployed to Fly.io (Singapore) + CF Workers

**Ongoing from here:**
- Add more widget types (weather, clock, custom text)
- Add real e-ink driver to firmware (swap DisplayStub)
- OTA firmware updates (esp_https_ota is already included)
- Billing/multi-tenant if you open it to more users
