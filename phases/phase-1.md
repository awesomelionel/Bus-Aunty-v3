# Phase 1: Rails Foundation

## Objective
A working Rails app with authentication, core data models, device API endpoints,
and the claiming flow. No real rendering yet — display endpoint returns a
placeholder response. Everything tested and committed.

## Pre-conditions
- Read `../../CLAUDE.md` and `../../docs/architecture.md` before starting
- Working directory: `apps/rails`
- Ruby 3.3+, PostgreSQL, Redis available

---

## Step 1.1 — App Scaffold

Create a new Rails 8 app:

```bash
rails new . --database=postgresql --skip-action-mailer --skip-action-cable \
  --skip-action-text --skip-active-storage --skip-hotwire
```

> Note: We skip Hotwire here and add it properly in Phase 5. Skipping avoids
> the default importmap setup which we'll replace with a proper asset pipeline.

Add to Gemfile:
```ruby
# Auth
gem "devise"

# Background jobs
gem "sidekiq"
gem "sidekiq-cron"

# HTTP client (for CF KV + R2 + bus API calls)
gem "httpx"

# Image processing
gem "mini_magick"
gem "image_processing"

# Headless browser rendering
gem "ferrum"

# AWS SDK for R2 (S3-compatible)
gem "aws-sdk-s3"

# Testing
group :test do
  gem "rspec-rails"
  gem "factory_bot_rails"
  gem "faker"
  gem "webmock"
  gem "shoulda-matchers"
  gem "simplecov", require: false
end

group :development, :test do
  gem "dotenv-rails"
end
```

Run setup:
```bash
bundle install
rails generate rspec:install
rails generate devise:install
```

---

## Step 1.2 — Database Configuration

Create `config/database.yml` using `DATABASE_URL` env var.

Run:
```bash
rails db:create
```

---

## Step 1.3 — Models

Generate and implement these models in order. Write migrations carefully —
get the schema right before moving on.

### User
```bash
rails generate devise User
```
Add to User model:
```ruby
has_many :devices, dependent: :destroy
```

### Device
```bash
rails generate model Device \
  mac_address:string:uniq \
  api_key:string:uniq \
  name:string \
  user:references \
  refresh_interval_seconds:integer \
  timezone:string \
  last_seen_at:datetime \
  last_rendered_at:datetime \
  next_render_at:datetime \
  battery_level:integer \
  firmware_version:string \
  claimed_at:datetime
```

Implement in `app/models/device.rb`:
```ruby
class Device < ApplicationRecord
  belongs_to :user, optional: true
  has_many :widgets, -> { order(:position) }, dependent: :destroy
  has_one :current_image, -> { where(current: true) }, class_name: "RenderedImage"

  before_create :generate_api_key

  scope :claimed, -> { where.not(user_id: nil) }
  scope :unclaimed, -> { where(user_id: nil) }
  scope :due_for_render, -> { where("next_render_at <= ?", Time.current) }

  def claimed?
    user_id.present?
  end

  def claim!(user)
    update!(user: user, claimed_at: Time.current)
  end

  private

  def generate_api_key
    self.api_key = "dev_#{SecureRandom.hex(16)}"
  end
end
```

Add DB constraints in migration:
- `mac_address`: NOT NULL, unique index
- `api_key`: NOT NULL, unique index  
- `refresh_interval_seconds`: default 900, NOT NULL
- `timezone`: default "UTC"
- `user_id`: nullable (nil = unclaimed)

### Widget
```bash
rails generate model Widget \
  device:references \
  widget_type:string \
  config:jsonb \
  position:integer \
  duration_seconds:integer \
  name:string
```

Implement in `app/models/widget.rb`:
```ruby
class Widget < ApplicationRecord
  belongs_to :device

  TYPES = %w[bus_timing clock weather custom_text].freeze

  validates :widget_type, inclusion: { in: TYPES }
  validates :position, presence: true, numericality: { greater_than_or_equal_to: 0 }

  default_scope { order(:position) }
end
```

### RenderedImage
```bash
rails generate model RenderedImage \
  device:references \
  image_key:string \
  image_url:string \
  current:boolean \
  rendered_at:datetime \
  data_hash:string
```

Implement in `app/models/rendered_image.rb`:
```ruby
class RenderedImage < ApplicationRecord
  belongs_to :device

  scope :current, -> { where(current: true) }

  before_create :deactivate_previous

  private

  def deactivate_previous
    device.rendered_images.update_all(current: false)
  end
end
```

Run migrations:
```bash
rails db:migrate
```

---

## Step 1.4 — Device API Endpoints

Create `app/controllers/api/v1/base_controller.rb`:
```ruby
module Api
  module V1
    class BaseController < ActionController::API
      before_action :authenticate_device!

      private

      def authenticate_device!
        api_key = request.headers["X-API-Key"]
        @current_device = Device.find_by(api_key: api_key)
        render json: { error: "unauthorized" }, status: :unauthorized unless @current_device
      end
    end
  end
end
```

Create `app/controllers/api/v1/devices_controller.rb`:
```ruby
module Api
  module V1
    class DevicesController < ActionController::API

      # POST /api/v1/devices/register
      # Called by device on first boot — no auth required
      def register
        device = Device.find_or_initialize_by(mac_address: params[:mac])
        device.firmware_version = params[:firmware]
        device.save!

        # Async: notify Rails internals that a new device registered
        # (will trigger Rails-side provisioning in Phase 3)
        DeviceRegisteredJob.perform_later(device.id) if device.previously_new_record?

        render json: { api_key: device.api_key, registered: true }
      end

      # GET /api/v1/devices/display
      # Hot path — returns image URL and sleep interval
      before_action :authenticate_device!, only: [:display, :heartbeat]

      def display
        @current_device.touch(:last_seen_at)

        image = @current_device.current_image
        render json: {
          image_url:        image&.image_url || placeholder_image_url,
          refresh_interval: @current_device.refresh_interval_seconds,
          firmware_update:  nil
        }
      end

      # POST /api/v1/devices/heartbeat
      def heartbeat
        @current_device.update!(
          battery_level:    params[:battery],
          firmware_version: params[:firmware],
          last_seen_at:     Time.current
        )
        head :ok
      end

      private

      def authenticate_device!
        api_key = request.headers["X-API-Key"]
        @current_device = Device.find_by(api_key: api_key)
        render json: { error: "unauthorized" }, status: :unauthorized unless @current_device
      end

      def placeholder_image_url
        # Returns a static placeholder from R2 or Rails assets
        # Replace with real placeholder in Phase 3
        "#{ENV.fetch('R2_PUBLIC_URL', '')}/placeholder.png"
      end
    end
  end
end
```

Add stub job `app/jobs/device_registered_job.rb`:
```ruby
class DeviceRegisteredJob < ApplicationJob
  queue_as :default

  def perform(device_id)
    # Phase 3 will flesh this out — trigger first render
    Rails.logger.info "Device #{device_id} registered"
  end
end
```

Add routes:
```ruby
namespace :api do
  namespace :v1 do
    post "devices/register",  to: "devices#register"
    get  "devices/display",   to: "devices#display"
    post "devices/heartbeat", to: "devices#heartbeat"
  end
end
```

---

## Step 1.5 — Device Claiming

Add to routes:
```ruby
authenticated :user do
  resources :devices, only: [:index, :show] do
    post :claim, on: :member
  end
  get "claim", to: "claim#show"
end
```

Create `app/controllers/claim_controller.rb`:
```ruby
class ClaimController < ApplicationController
  before_action :authenticate_user!

  def show
    @device = Device.find_by!(mac_address: params[:mac])
    if @device.claimed?
      redirect_to devices_path, alert: "Device already claimed"
    end
  end
end
```

Create `app/controllers/devices_controller.rb`:
```ruby
class DevicesController < ApplicationController
  before_action :authenticate_user!
  before_action :set_device

  def claim
    if @device.claimed?
      render json: { error: "already claimed" }, status: :unprocessable_entity
      return
    end
    @device.claim!(current_user)
    redirect_to device_path(@device), notice: "Device claimed successfully"
  end

  private

  def set_device
    @device = Device.find(params[:id])
  end
end
```

---

## Step 1.6 — Tests

Write tests for everything above. These must all pass before committing.

### Model specs

`spec/models/device_spec.rb`:
```ruby
RSpec.describe Device, type: :model do
  describe "api_key generation" do
    it "generates an api_key with dev_ prefix on create" do
      device = create(:device)
      expect(device.api_key).to match(/\Adev_[a-f0-9]{32}\z/)
    end

    it "does not change api_key on update" do
      device = create(:device)
      original_key = device.api_key
      device.update!(name: "new name")
      expect(device.api_key).to eq(original_key)
    end
  end

  describe "#claimed?" do
    it "returns false when no user" do
      expect(build(:device, user: nil)).not_to be_claimed
    end

    it "returns true when user assigned" do
      expect(build(:device, user: build(:user))).to be_claimed
    end
  end

  describe "#claim!" do
    it "assigns user and sets claimed_at" do
      device = create(:device)
      user = create(:user)
      device.claim!(user)
      expect(device.user).to eq(user)
      expect(device.claimed_at).to be_present
    end
  end

  describe ".due_for_render" do
    it "returns devices where next_render_at is in the past" do
      due = create(:device, next_render_at: 1.minute.ago)
      not_due = create(:device, next_render_at: 1.minute.from_now)
      expect(Device.due_for_render).to include(due)
      expect(Device.due_for_render).not_to include(not_due)
    end
  end
end
```

`spec/models/rendered_image_spec.rb`:
```ruby
RSpec.describe RenderedImage, type: :model do
  describe "deactivating previous images" do
    it "marks previous images as not current when new one is created" do
      device = create(:device)
      old_image = create(:rendered_image, device: device, current: true)
      new_image = create(:rendered_image, device: device, current: true)
      expect(old_image.reload.current).to be false
      expect(new_image.reload.current).to be true
    end
  end
end
```

### Request specs

`spec/requests/api/v1/devices_spec.rb`:
```ruby
RSpec.describe "Api::V1::Devices", type: :request do
  describe "POST /api/v1/devices/register" do
    let(:mac) { "AA:BB:CC:DD:EE:FF" }

    it "creates a device and returns api_key" do
      post "/api/v1/devices/register", params: { mac: mac, firmware: "1.0.0" }
      expect(response).to have_http_status(:success)
      expect(json_body[:api_key]).to match(/\Adev_/)
      expect(Device.find_by(mac_address: mac)).to be_present
    end

    it "is idempotent — returns same api_key on second call" do
      post "/api/v1/devices/register", params: { mac: mac, firmware: "1.0.0" }
      first_key = json_body[:api_key]
      post "/api/v1/devices/register", params: { mac: mac, firmware: "1.0.1" }
      expect(json_body[:api_key]).to eq(first_key)
    end
  end

  describe "GET /api/v1/devices/display" do
    let(:device) { create(:device) }

    it "returns 401 without api key" do
      get "/api/v1/devices/display"
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns 401 with wrong api key" do
      get "/api/v1/devices/display", headers: { "X-API-Key" => "dev_wrong" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns image_url and refresh_interval" do
      get "/api/v1/devices/display", headers: { "X-API-Key" => device.api_key }
      expect(response).to have_http_status(:success)
      expect(json_body).to have_key(:image_url)
      expect(json_body).to have_key(:refresh_interval)
    end

    it "updates last_seen_at" do
      freeze_time do
        get "/api/v1/devices/display", headers: { "X-API-Key" => device.api_key }
        expect(device.reload.last_seen_at).to eq(Time.current)
      end
    end
  end

  describe "POST /api/v1/devices/heartbeat" do
    let(:device) { create(:device) }

    it "updates battery_level and firmware_version" do
      post "/api/v1/devices/heartbeat",
        params: { battery: 87, firmware: "1.2.0" },
        headers: { "X-API-Key" => device.api_key }
      expect(response).to have_http_status(:ok)
      expect(device.reload.battery_level).to eq(87)
      expect(device.reload.firmware_version).to eq("1.2.0")
    end
  end
end
```

Add `spec/support/request_helpers.rb`:
```ruby
module RequestHelpers
  def json_body
    JSON.parse(response.body, symbolize_names: true)
  end
end

RSpec.configure do |config|
  config.include RequestHelpers, type: :request
end
```

### Factories

`spec/factories/devices.rb`:
```ruby
FactoryBot.define do
  factory :device do
    mac_address { "#{SecureRandom.hex(1).upcase}:#{SecureRandom.hex(1).upcase}:AA:BB:CC:DD" }
    firmware_version { "1.0.0" }
    refresh_interval_seconds { 900 }
    timezone { "UTC" }

    trait :claimed do
      association :user
      claimed_at { Time.current }
    end

    trait :with_widget do
      after(:create) do |device|
        create(:widget, device: device)
      end
    end
  end
end
```

---

## Step 1.7 — Run Tests and Commit

```bash
# Run full suite
bundle exec rspec --format progress

# All tests must pass. If any fail, fix before proceeding.

# Check coverage (should be >90% for new code)
open coverage/index.html
```

If all green:
```bash
git add -A
git commit -m "feat(phase-1): Rails foundation with device models and API endpoints

- Devise auth, User model
- Device, Widget, RenderedImage models
- POST /api/v1/devices/register (no auth, idempotent)
- GET /api/v1/devices/display (api key auth, returns placeholder)
- POST /api/v1/devices/heartbeat
- Device claiming flow
- Full RSpec suite passing"
```

---

## Phase 1 Complete ✓

**What works:**
- User auth (register, login, logout)
- Device registration via API (no auth needed)
- Device display endpoint (returns placeholder URL)
- Device claiming via web UI
- All tests passing

**What's stubbed:**
- `image_url` returns a placeholder — no real rendering yet
- `DeviceRegisteredJob` just logs — no CF integration yet
- No Sidekiq scheduler yet

**Next:** Phase 2 — Cloudflare Gateway Worker
