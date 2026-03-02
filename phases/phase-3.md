# Phase 3: Rendering Pipeline

## Objective
Full end-to-end rendering: Rails Sidekiq job fetches data, detects if it
changed, renders an HTML template via Ferrum (headless Chrome), converts to
1-bit PNG via ImageMagick, uploads to R2, and syncs the result to CF KV.
After this phase, a device pointing at the CF Gateway will receive real images.

## Pre-conditions
- Phase 1 and Phase 2 committed and passing
- Read `../../CLAUDE.md` and `../../docs/architecture.md`
- Working directory: `apps/rails`
- Chrome/Chromium installed on the machine (`which chromium` or `which google-chrome`)
- ImageMagick installed (`which convert`)
- AWS-compatible R2 credentials available (account ID, key, secret, bucket)
- CF API token with KV write permission

---

## Step 3.1 — Add Required Config

Add to `config/application.rb`:
```ruby
config.active_job.queue_adapter = :sidekiq
```

Create `config/sidekiq.yml`:
```yaml
:concurrency: 10
:queues:
  - [rendering, 3]    # 3 threads for rendering jobs
  - [default, 5]
  - [low, 2]

:cron:
  scheduler_job:
    cron: "*/30 * * * * *"   # every 30 seconds
    class: SchedulerJob
    queue: default
```

Create `config/initializers/ferrum.rb`:
```ruby
# Single shared Chrome process — tabs are opened per render job
# Do NOT move this inside a job class or it creates a new process per job
FERRUM_BROWSER = Ferrum::Browser.new(
  headless:        true,
  window_size:     [800, 480],
  process_timeout: 20,
  timeout:         15,
  browser_options: {
    "no-sandbox":          nil,   # required in Docker/Fly.io
    "disable-gpu":         nil,
    "disable-dev-shm-usage": nil  # prevents /dev/shm issues in containers
  }
)

at_exit { FERRUM_BROWSER.quit rescue nil }
```

Add env vars to `.env.development`:
```
R2_BUCKET_NAME=eink-device-images
R2_ACCESS_KEY_ID=your_r2_key_id
R2_SECRET_ACCESS_KEY=your_r2_secret
R2_PUBLIC_URL=https://your-account.r2.dev
R2_ENDPOINT=https://your-account-id.r2.cloudflarestorage.com

CF_ACCOUNT_ID=your_cloudflare_account_id
CF_API_TOKEN=your_cf_api_token
CF_KV_NAMESPACE_ID=your_kv_namespace_id

INTERNAL_RENDER_SECRET=generate_a_long_random_string
BUS_TIMER_API_URL=https://your-existing-bus-timer-api.workers.dev
```

---

## Step 3.2 — R2 Service

Create `app/services/r2_storage_service.rb`:
```ruby
class R2StorageService
  class UploadError < StandardError; end

  def self.upload_device_image(device_id:, png_data:)
    client = build_client
    key    = "images/#{device_id}.png"

    client.put_object(
      bucket:       ENV.fetch("R2_BUCKET_NAME"),
      key:          key,
      body:         png_data,
      content_type: "image/png",
      cache_control: "no-cache"   # devices should always get fresh images
    )

    "#{ENV.fetch('R2_PUBLIC_URL')}/#{key}"
  rescue Aws::S3::Errors::ServiceError => e
    raise UploadError, "R2 upload failed: #{e.message}"
  end

  private

  def self.build_client
    Aws::S3::Client.new(
      endpoint:            ENV.fetch("R2_ENDPOINT"),
      access_key_id:       ENV.fetch("R2_ACCESS_KEY_ID"),
      secret_access_key:   ENV.fetch("R2_SECRET_ACCESS_KEY"),
      region:              "auto",
      force_path_style:    true
    )
  end
end
```

---

## Step 3.3 — CF KV Service

Create `app/services/cloudflare_kv_service.rb`:
```ruby
class CloudflareKvService
  class SyncError < StandardError; end

  BASE_URL = "https://api.cloudflare.com/client/v4"

  def self.put_device_cache(api_key:, refresh_interval:, image_url:)
    url = "#{BASE_URL}/accounts/#{ENV.fetch('CF_ACCOUNT_ID')}" \
          "/storage/kv/namespaces/#{ENV.fetch('CF_KV_NAMESPACE_ID')}" \
          "/values/device:#{api_key}"

    response = HTTPX.with(
      headers: {
        "Authorization" => "Bearer #{ENV.fetch('CF_API_TOKEN')}",
        "Content-Type"  => "application/json"
      }
    ).put(url, body: { refresh_interval: refresh_interval, image_url: image_url }.to_json)

    unless response.status == 200
      raise SyncError, "KV write failed: HTTP #{response.status} — #{response.body}"
    end

    true
  end
end
```

---

## Step 3.4 — Internal Render Route

The Ferrum browser navigates to an internal Rails route to render the widget
HTML. This route is NOT public — it's auth'd by a shared secret.

Add to routes:
```ruby
get "/internal/render/:device_id", to: "internal/renders#show"
```

Create `app/controllers/internal/renders_controller.rb`:
```ruby
module Internal
  class RendersController < ActionController::Base
    before_action :authenticate_internal!
    layout false

    def show
      @device = Device.includes(:widgets).find(params[:device_id])
      @data   = RenderDataFetcher.fetch(@device)

      # Render the appropriate template based on the first widget type
      # Phase 5 will expand this to support playlists
      widget = @device.widgets.first
      render template: "widgets/#{widget.widget_type}",
             locals:   { widget: widget, data: @data }
    rescue ActiveRecord::RecordNotFound
      render plain: "Device not found", status: :not_found
    end

    private

    def authenticate_internal!
      token = request.headers["X-Internal-Token"]
      unless ActiveSupport::SecurityUtils.secure_compare(
        token.to_s, ENV.fetch("INTERNAL_RENDER_SECRET")
      )
        render plain: "Unauthorized", status: :unauthorized
      end
    end
  end
end
```

Create `app/services/render_data_fetcher.rb`:
```ruby
class RenderDataFetcher
  def self.fetch(device)
    widget = device.widgets.first
    return {} unless widget

    case widget.widget_type
    when "bus_timing"
      fetch_bus_timings(widget.config)
    when "clock"
      { time: Time.current.in_time_zone(device.timezone) }
    else
      widget.config || {}
    end
  end

  private

  def self.fetch_bus_timings(config)
    bus_stop_id = config["bus_stop_id"]
    return { arrivals: [], error: "no bus stop configured" } unless bus_stop_id

    response = HTTPX.get(
      "#{ENV.fetch('BUS_TIMER_API_URL')}/arrivals",
      params: { stop_id: bus_stop_id }
    )

    if response.status == 200
      { arrivals: JSON.parse(response.body)["arrivals"] }
    else
      { arrivals: [], error: "API unavailable" }
    end
  rescue => e
    Rails.logger.error "Bus API fetch failed: #{e.message}"
    { arrivals: [], error: "fetch failed" }
  end
end
```

Create a simple bus timing widget template `app/views/widgets/bus_timing.html.erb`:
```erb
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <style>
    * { margin: 0; padding: 0; box-sizing: border-box; }
    body {
      width: 800px; height: 480px;
      background: white; color: black;
      font-family: 'Arial', sans-serif;
      overflow: hidden;
    }
    .header {
      padding: 20px 30px;
      font-size: 28px;
      font-weight: bold;
      border-bottom: 3px solid black;
    }
    .arrival {
      display: flex;
      justify-content: space-between;
      align-items: center;
      padding: 18px 30px;
      border-bottom: 1px solid #ccc;
      font-size: 22px;
    }
    .bus-number {
      font-weight: bold;
      font-size: 30px;
      min-width: 80px;
    }
    .destination { flex: 1; padding: 0 20px; }
    .eta {
      font-size: 34px;
      font-weight: bold;
      min-width: 100px;
      text-align: right;
    }
    .eta.arriving { color: black; }
    .updated {
      position: absolute;
      bottom: 10px;
      right: 20px;
      font-size: 14px;
      color: #666;
    }
  </style>
</head>
<body>
  <div class="header">
    <%= widget.config["stop_name"] || "Bus Arrivals" %>
  </div>

  <% if data[:error] %>
    <div style="padding: 40px; font-size: 24px; text-align: center;">
      <%= data[:error] %>
    </div>
  <% else %>
    <% data[:arrivals].first(6).each do |arrival| %>
      <div class="arrival">
        <span class="bus-number"><%= arrival["service_no"] %></span>
        <span class="destination"><%= arrival["destination"] %></span>
        <span class="eta <%= 'arriving' if arrival['eta_minutes'] <= 1 %>">
          <% if arrival["eta_minutes"] <= 1 %>
            Arr
          <% else %>
            <%= arrival["eta_minutes"] %> min
          <% end %>
        </span>
      </div>
    <% end %>
  <% end %>

  <div class="updated">Updated <%= Time.current.strftime("%H:%M") %></div>
</body>
</html>
```

---

## Step 3.5 — Image Renderer Service

Create `app/services/image_renderer.rb`:
```ruby
class ImageRenderer
  class RenderError < StandardError; end

  INTERNAL_BASE_URL = "http://localhost:#{ENV.fetch('PORT', 3000)}"

  def self.render_device(device_id)
    new(device_id).render
  end

  def initialize(device_id)
    @device_id = device_id
  end

  def render
    png_bytes = capture_screenshot
    convert_to_eink_format(png_bytes)
  end

  private

  def capture_screenshot
    page = nil
    begin
      page = FERRUM_BROWSER.create_page

      url = "#{INTERNAL_BASE_URL}/internal/render/#{@device_id}"
      page.headers.set("X-Internal-Token" => ENV.fetch("INTERNAL_RENDER_SECRET"))
      page.go_to(url)

      # Wait for content to be fully rendered
      page.network.wait_for_idle(timeout: 10)

      page.screenshot(format: :png, full: false)
    rescue Ferrum::TimeoutError => e
      raise RenderError, "Screenshot timed out for device #{@device_id}: #{e.message}"
    rescue Ferrum::Error => e
      raise RenderError, "Browser error for device #{@device_id}: #{e.message}"
    ensure
      page&.close rescue nil
    end
  end

  def convert_to_eink_format(png_bytes)
    # Convert to 1-bit (pure black/white) grayscale at exact 800×480
    processed = ImageProcessing::MiniMagick
      .source(StringIO.new(png_bytes))
      .resize_to_fill(800, 480)
      .convert("png")
      .apply([
        ["-colorspace", "Gray"],
        ["-type",       "Bilevel"],  # 1-bit black and white
        ["-dither",     "FloydSteinberg"]  # dithering for cleaner output
      ])
      .call(destination: StringIO.new)

    processed.string
  rescue MiniMagick::Error => e
    raise RenderError, "ImageMagick conversion failed: #{e.message}"
  end
end
```

---

## Step 3.6 — RenderDeviceJob

Create `app/jobs/render_device_job.rb`:
```ruby
class RenderDeviceJob < ApplicationJob
  queue_as :rendering
  sidekiq_options retry: 3, dead: false

  def perform(device_id)
    device = Device.includes(:widgets).find(device_id)

    # 1. Fetch live data
    data = RenderDataFetcher.fetch(device)

    # 2. Delta check — skip render if data is unchanged
    data_hash = Digest::SHA256.hexdigest(data.to_json)
    cache_key = "render:hash:#{device_id}"

    if Rails.cache.read(cache_key) == data_hash
      # Data unchanged — just update schedule, no render needed
      smart_ttl = calculate_smart_ttl(data, device)
      device.update!(next_render_at: smart_ttl.seconds.from_now)
      Rails.logger.info "Device #{device_id}: data unchanged, skipping render (ttl: #{smart_ttl}s)"
      return
    end

    # 3. Render → PNG
    Rails.logger.info "Device #{device_id}: rendering..."
    png_bytes = ImageRenderer.render_device(device_id)

    # 4. Upload to R2 (fixed URL, overwrites previous)
    image_url = R2StorageService.upload_device_image(
      device_id: device_id,
      png_data:  png_bytes
    )

    # 5. Update database
    smart_ttl = calculate_smart_ttl(data, device)
    device.rendered_images.create!(
      image_key:   "images/#{device_id}.png",
      image_url:   image_url,
      current:     true,
      rendered_at: Time.current,
      data_hash:   data_hash
    )
    device.update!(
      last_rendered_at: Time.current,
      next_render_at:   smart_ttl.seconds.from_now
    )

    # 6. Sync to CF KV — enables Gateway Worker to serve updated interval
    CloudflareKvService.put_device_cache(
      api_key:          device.api_key,
      refresh_interval: smart_ttl,
      image_url:        image_url
    )

    # 7. Cache data hash for next delta check
    Rails.cache.write(cache_key, data_hash, expires_in: 2.hours)

    Rails.logger.info "Device #{device_id}: rendered successfully (ttl: #{smart_ttl}s)"
  rescue ActiveRecord::RecordNotFound
    Rails.logger.error "Device #{device_id} not found — skipping render"
  rescue ImageRenderer::RenderError, R2StorageService::UploadError => e
    Rails.logger.error "Render failed for device #{device_id}: #{e.message}"
    raise  # Let Sidekiq retry
  rescue CloudflareKvService::SyncError => e
    # Image is uploaded and DB is updated — KV sync failure is non-fatal
    # Device will get correct interval on next render cycle
    Rails.logger.warn "KV sync failed for device #{device_id}: #{e.message}"
  end

  private

  def calculate_smart_ttl(data, device)
    # Override with data-aware TTL if widget supports it
    if data[:arrivals]&.any?
      soonest = data[:arrivals].map { |a| a["eta_seconds"].to_i }.min || 900
      case soonest
      when 0..60   then 20
      when 61..180 then 30
      when 181..600 then 60
      else 120
      end
    else
      device.refresh_interval_seconds
    end
  end
end
```

---

## Step 3.7 — Scheduler Job

Create `app/jobs/scheduler_job.rb`:
```ruby
class SchedulerJob < ApplicationJob
  queue_as :default

  def perform
    due_devices = Device.claimed.due_for_render.pluck(:id)

    if due_devices.empty?
      Rails.logger.debug "SchedulerJob: no devices due for render"
      return
    end

    Rails.logger.info "SchedulerJob: enqueueing #{due_devices.count} render jobs"
    due_devices.each do |device_id|
      RenderDeviceJob.perform_later(device_id)
    end
  end
end
```

---

## Step 3.8 — Tests

`spec/services/r2_storage_service_spec.rb`:
```ruby
RSpec.describe R2StorageService do
  describe ".upload_device_image" do
    let(:device_id) { 123 }
    let(:png_data)  { "fake_png_bytes" }

    before do
      stub_const("ENV", ENV.to_h.merge(
        "R2_BUCKET_NAME"      => "test-bucket",
        "R2_ACCESS_KEY_ID"    => "test-key",
        "R2_SECRET_ACCESS_KEY" => "test-secret",
        "R2_ENDPOINT"         => "https://test.r2.example.com",
        "R2_PUBLIC_URL"       => "https://pub.r2.example.com"
      ))
    end

    it "uploads to correct key and returns public URL" do
      s3_stub = instance_double(Aws::S3::Client)
      allow(Aws::S3::Client).to receive(:new).and_return(s3_stub)
      allow(s3_stub).to receive(:put_object).and_return(true)

      url = R2StorageService.upload_device_image(device_id: device_id, png_data: png_data)

      expect(url).to eq("https://pub.r2.example.com/images/#{device_id}.png")
      expect(s3_stub).to have_received(:put_object).with(
        hash_including(key: "images/#{device_id}.png")
      )
    end
  end
end
```

`spec/services/cloudflare_kv_service_spec.rb`:
```ruby
RSpec.describe CloudflareKvService do
  describe ".put_device_cache" do
    let(:api_key) { "dev_abc123" }

    before do
      stub_const("ENV", ENV.to_h.merge(
        "CF_ACCOUNT_ID"      => "acc123",
        "CF_API_TOKEN"       => "tok123",
        "CF_KV_NAMESPACE_ID" => "ns123"
      ))

      stub_request(:put, /cloudflare.com.*device:#{api_key}/)
        .to_return(status: 200, body: '{"success": true}')
    end

    it "makes PUT request to CF KV API" do
      result = CloudflareKvService.put_device_cache(
        api_key:          api_key,
        refresh_interval: 30,
        image_url:        "https://r2.example.com/images/123.png"
      )
      expect(result).to be true
      expect(WebMock).to have_requested(:put, /device:#{api_key}/)
    end

    it "raises SyncError on non-200 response" do
      stub_request(:put, /cloudflare.com.*device:#{api_key}/)
        .to_return(status: 503, body: "Service Unavailable")

      expect {
        CloudflareKvService.put_device_cache(
          api_key: api_key, refresh_interval: 30, image_url: "https://example.com/img.png"
        )
      }.to raise_error(CloudflareKvService::SyncError)
    end
  end
end
```

`spec/jobs/render_device_job_spec.rb`:
```ruby
RSpec.describe RenderDeviceJob, type: :job do
  let(:device) { create(:device, :claimed, :with_widget) }

  let(:bus_data) do
    { arrivals: [{ "service_no" => "65", "eta_seconds" => 120, "eta_minutes" => 2 }] }
  end

  before do
    allow(RenderDataFetcher).to receive(:fetch).and_return(bus_data)
    allow(ImageRenderer).to receive(:render_device).and_return("fake_png_bytes")
    allow(R2StorageService).to receive(:upload_device_image)
      .and_return("https://r2.example.com/images/#{device.id}.png")
    allow(CloudflareKvService).to receive(:put_device_cache)
  end

  describe "full render cycle" do
    it "creates a RenderedImage record" do
      expect {
        described_class.perform_now(device.id)
      }.to change { device.rendered_images.count }.by(1)
    end

    it "marks new image as current" do
      described_class.perform_now(device.id)
      expect(device.rendered_images.last.current).to be true
    end

    it "updates last_rendered_at and next_render_at" do
      freeze_time do
        described_class.perform_now(device.id)
        device.reload
        expect(device.last_rendered_at).to eq(Time.current)
        expect(device.next_render_at).to be > Time.current
      end
    end

    it "syncs to CF KV" do
      described_class.perform_now(device.id)
      expect(CloudflareKvService).to have_received(:put_device_cache)
        .with(hash_including(api_key: device.api_key))
    end
  end

  describe "delta detection" do
    it "skips render when data hash is unchanged" do
      data_hash = Digest::SHA256.hexdigest(bus_data.to_json)
      Rails.cache.write("render:hash:#{device.id}", data_hash)

      described_class.perform_now(device.id)

      expect(ImageRenderer).not_to have_received(:render_device)
      expect(R2StorageService).not_to have_received(:upload_device_image)
    end

    it "renders when data hash has changed" do
      Rails.cache.write("render:hash:#{device.id}", "old_hash")

      described_class.perform_now(device.id)

      expect(ImageRenderer).to have_received(:render_device)
    end
  end

  describe "smart TTL calculation" do
    it "uses short TTL when bus is arriving soon" do
      allow(RenderDataFetcher).to receive(:fetch).and_return({
        arrivals: [{ "eta_seconds" => 45 }]
      })
      described_class.perform_now(device.id)
      expect(device.reload.next_render_at).to be_within(5.seconds).of(20.seconds.from_now)
    end

    it "uses longer TTL when next bus is far away" do
      allow(RenderDataFetcher).to receive(:fetch).and_return({
        arrivals: [{ "eta_seconds" => 700 }]
      })
      described_class.perform_now(device.id)
      expect(device.reload.next_render_at).to be_within(5.seconds).of(120.seconds.from_now)
    end
  end

  describe "KV sync failure" do
    it "does not raise when KV sync fails (non-fatal)" do
      allow(CloudflareKvService).to receive(:put_device_cache)
        .and_raise(CloudflareKvService::SyncError, "KV down")

      expect {
        described_class.perform_now(device.id)
      }.not_to raise_error
    end

    it "still creates RenderedImage even if KV sync fails" do
      allow(CloudflareKvService).to receive(:put_device_cache)
        .and_raise(CloudflareKvService::SyncError)

      expect {
        described_class.perform_now(device.id)
      }.to change { device.rendered_images.count }.by(1)
    end
  end

  describe "error handling" do
    it "raises on render error so Sidekiq retries" do
      allow(ImageRenderer).to receive(:render_device)
        .and_raise(ImageRenderer::RenderError, "Chrome crashed")

      expect {
        described_class.perform_now(device.id)
      }.to raise_error(ImageRenderer::RenderError)
    end
  end
end
```

`spec/jobs/scheduler_job_spec.rb`:
```ruby
RSpec.describe SchedulerJob, type: :job do
  it "enqueues RenderDeviceJob for each due device" do
    due_device  = create(:device, :claimed, next_render_at: 2.minutes.ago)
    not_yet     = create(:device, :claimed, next_render_at: 2.minutes.from_now)
    unclaimed   = create(:device, user: nil, next_render_at: 2.minutes.ago)

    expect {
      described_class.perform_now
    }.to have_enqueued_job(RenderDeviceJob).with(due_device.id).exactly(:once)

    expect {
      described_class.perform_now
    }.not_to have_enqueued_job(RenderDeviceJob).with(not_yet.id)

    expect {
      described_class.perform_now
    }.not_to have_enqueued_job(RenderDeviceJob).with(unclaimed.id)
  end
end
```

---

## Step 3.9 — Run Tests and Commit

```bash
bundle exec rspec spec/services spec/jobs --format progress

# All tests must pass before committing
```

If all green:
```bash
git add -A
git commit -m "feat(phase-3): Rendering pipeline — Ferrum + ImageMagick + R2 + KV sync

- ImageRenderer: Ferrum headless Chrome → PNG screenshot at 800×480
- ImageMagick: convert to 1-bit grayscale (e-ink compatible)
- R2StorageService: upload PNG to fixed key images/{device_id}.png
- CloudflareKvService: sync refresh_interval to CF KV after render
- RenderDeviceJob: full render cycle with delta detection
- SchedulerJob: sidekiq-cron every 30s, queries due devices
- Smart TTL from bus arrival ETA data
- KV sync failure is non-fatal (image still served)
- Full test suite passing with WebMock"
```

---

## Phase 3 Complete ✓

**What works:**
- End-to-end rendering pipeline fully operational
- Delta detection skips unnecessary renders
- Smart TTL adjusts device poll frequency based on data
- Devices served real images via CF Gateway → R2

**What's not done yet:**
- Dashboard UI for configuring widgets (Phase 5)
- Multiple widget types beyond bus_timing (Phase 5)
- ESP32 firmware (Phase 6)

**Next:** Phase 4 — Integration Testing & End-to-End Verification
