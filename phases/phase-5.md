# Phase 5: Dashboard (Hotwire)

## Objective
A clean, functional web dashboard for device management and widget configuration.
Users can see their devices, configure widgets, trigger re-renders, and preview
the last rendered image. Built with Hotwire (Turbo + Stimulus) — no React, no
heavy JS. Tested with system specs.

## Pre-conditions
- Phases 1–4 committed and passing
- Read `../../CLAUDE.md` and `../../docs/architecture.md`
- Working directory: `apps/rails`

---

## Step 5.1 — Add Hotwire

```bash
bundle add turbo-rails stimulus-rails
rails turbo:install
rails stimulus:install
```

Add to Gemfile:
```ruby
gem "propshaft"   # or keep sprockets — either works
```

---

## Step 5.2 — Routes

```ruby
Rails.application.routes.draw do
  devise_for :users

  authenticated :user do
    root to: "dashboard#index"

    resources :devices, only: [:index, :show, :edit, :update] do
      member do
        post  :claim
        post  :render_now   # triggers immediate render
        get   :preview      # shows current image
      end

      resources :widgets, only: [:new, :create, :edit, :update, :destroy] do
        collection do
          patch :reorder
        end
      end
    end

    get "claim", to: "claim#show", as: :claim_device
  end

  # Internal render route (Ferrum navigates here)
  get "/internal/render/:device_id", to: "internal/renders#show"

  # CF Queue webhook (receives device registration events from CF)
  post "/webhooks/cf_queue", to: "webhooks/cf_queue#receive"

  # API
  namespace :api do
    namespace :v1 do
      post "devices/register",  to: "devices#register"
      get  "devices/display",   to: "devices#display"
      post "devices/heartbeat", to: "devices#heartbeat"
    end
  end
end
```

---

## Step 5.3 — Dashboard Pages

### Dashboard (device list)

`app/controllers/dashboard_controller.rb`:
```ruby
class DashboardController < ApplicationController
  before_action :authenticate_user!

  def index
    @devices = current_user.devices
                            .includes(:current_image, :widgets)
                            .order(created_at: :desc)
  end
end
```

`app/views/dashboard/index.html.erb`:
```erb
<div class="dashboard">
  <div class="dashboard-header">
    <h1>My Devices</h1>
    <span class="device-count"><%= @devices.count %> device<%= "s" if @devices.count != 1 %></span>
  </div>

  <% if @devices.empty? %>
    <div class="empty-state">
      <p>No devices yet. Power on your device and scan the QR code to claim it.</p>
    </div>
  <% else %>
    <div class="device-grid">
      <% @devices.each do |device| %>
        <%= render "devices/card", device: device %>
      <% end %>
    </div>
  <% end %>
</div>
```

`app/views/devices/_card.html.erb`:
```erb
<div class="device-card" id="<%= dom_id(device) %>">
  <div class="device-card-preview">
    <% if device.current_image %>
      <%= image_tag device.current_image.image_url, alt: device.name, class: "device-preview-img" %>
    <% else %>
      <div class="device-no-image">No image yet</div>
    <% end %>
  </div>
  <div class="device-card-info">
    <h3><%= device.name || device.mac_address %></h3>
    <div class="device-meta">
      <span class="battery" title="Battery">
        <%= device.battery_level ? "#{device.battery_level}%" : "—" %>
      </span>
      <span class="last-seen" title="Last seen">
        <%= device.last_seen_at ? time_ago_in_words(device.last_seen_at) + " ago" : "Never" %>
      </span>
    </div>
    <%= link_to "Configure", device_path(device), class: "btn btn-secondary" %>
  </div>
</div>
```

---

### Device Config Page

`app/controllers/devices_controller.rb` (extend from Phase 1):
```ruby
class DevicesController < ApplicationController
  before_action :authenticate_user!
  before_action :set_device

  def show
    @widgets = @device.widgets.order(:position)
  end

  def edit; end

  def update
    if @device.update(device_params)
      # Sync new refresh_interval to KV if it changed
      if @device.saved_change_to_refresh_interval_seconds?
        RenderDeviceJob.perform_later(@device.id)
      end
      redirect_to device_path(@device), notice: "Device settings saved"
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def render_now
    RenderDeviceJob.perform_later(@device.id)
    redirect_to device_path(@device), notice: "Render queued"
  end

  def preview
    @image = @device.current_image
  end

  def claim
    if @device.claimed?
      redirect_to devices_path, alert: "Device already claimed"
      return
    end
    @device.claim!(current_user)
    RenderDeviceJob.perform_later(@device.id)
    redirect_to device_path(@device), notice: "Device claimed! First render queued."
  end

  private

  def set_device
    @device = current_user.devices.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    # Unclaimed device — allow claiming
    @device = Device.find(params[:id])
    redirect_to devices_path, alert: "Not your device" if @device.user && @device.user != current_user
  end

  def device_params
    params.require(:device).permit(:name, :refresh_interval_seconds, :timezone)
  end
end
```

`app/views/devices/show.html.erb`:
```erb
<div class="device-page">
  <div class="device-header">
    <h1><%= @device.name || @device.mac_address %></h1>
    <div class="device-actions">
      <%= link_to "Settings", edit_device_path(@device), class: "btn btn-secondary" %>
      <%= button_to "Re-render Now", render_now_device_path(@device),
            method: :post, class: "btn btn-primary",
            data: { turbo_confirm: "Queue a fresh render?" } %>
    </div>
  </div>

  <%# Current image preview %>
  <div class="device-preview-section">
    <%= turbo_frame_tag "device-preview-#{@device.id}" do %>
      <%= render "preview_frame", device: @device %>
    <% end %>
  </div>

  <%# Widget configuration %>
  <div class="widgets-section">
    <div class="widgets-header">
      <h2>Widgets</h2>
      <%= link_to "+ Add Widget", new_device_widget_path(@device), class: "btn btn-secondary" %>
    </div>

    <%= turbo_frame_tag "widget-list" do %>
      <%= render "widgets/list", device: @device, widgets: @widgets %>
    <% end %>
  </div>
</div>
```

---

### Widget Management

`app/controllers/widgets_controller.rb`:
```ruby
class WidgetsController < ApplicationController
  before_action :authenticate_user!
  before_action :set_device
  before_action :set_widget, only: [:edit, :update, :destroy]

  def new
    @widget = @device.widgets.build(position: @device.widgets.count)
    @widget_type = params[:type] || "bus_timing"
  end

  def create
    @widget = @device.widgets.build(widget_params)

    if @widget.save
      RenderDeviceJob.perform_later(@device.id)
      redirect_to device_path(@device), notice: "Widget added"
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit; end

  def update
    if @widget.update(widget_params)
      # Clear render cache so delta detection triggers a fresh render
      Rails.cache.delete("render:hash:#{@device.id}")
      RenderDeviceJob.perform_later(@device.id)
      redirect_to device_path(@device), notice: "Widget updated"
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @widget.destroy
    RenderDeviceJob.perform_later(@device.id)
    redirect_to device_path(@device), notice: "Widget removed"
  end

  private

  def set_device
    @device = current_user.devices.find(params[:device_id])
  end

  def set_widget
    @widget = @device.widgets.find(params[:id])
  end

  def widget_params
    params.require(:widget).permit(:widget_type, :name, :position, config: {})
  end
end
```

`app/views/widgets/new.html.erb`:
```erb
<h2>Add Widget</h2>

<%# Widget type selector — uses Turbo Frame to swap config form %>
<div class="widget-type-selector">
  <% Widget::TYPES.each do |type| %>
    <%= link_to type.humanize,
          new_device_widget_path(@device, type: type),
          class: "type-btn #{'active' if @widget_type == type}",
          data: { turbo_frame: "widget-config-form" } %>
  <% end %>
</div>

<%= turbo_frame_tag "widget-config-form" do %>
  <%= render "config_form", device: @device, widget: @widget, widget_type: @widget_type %>
<% end %>
```

`app/views/widgets/_config_form.html.erb`:
```erb
<%= form_with(model: [@device, @widget], html: { class: "widget-form" }) do |f| %>
  <%= f.hidden_field :widget_type, value: widget_type %>
  <%= f.hidden_field :position %>

  <div class="form-group">
    <%= f.label :name, "Widget Label" %>
    <%= f.text_field :name, placeholder: "e.g. Downstairs stop" %>
  </div>

  <%# Dynamic config fields based on widget type %>
  <%= render "widgets/config/#{widget_type}", f: f, widget: @widget %>

  <%= f.submit "Save Widget", class: "btn btn-primary" %>
<% end %>
```

`app/views/widgets/config/_bus_timing.html.erb`:
```erb
<div class="config-fields">
  <div class="form-group">
    <label>Bus Stop ID</label>
    <%= f.text_field "config[bus_stop_id]",
          value: f.object.config&.dig("bus_stop_id"),
          placeholder: "e.g. 83139" %>
    <p class="hint">Find your stop ID at busrouter.sg</p>
  </div>
  <div class="form-group">
    <label>Stop Name (display label)</label>
    <%= f.text_field "config[stop_name]",
          value: f.object.config&.dig("stop_name"),
          placeholder: "e.g. Opp Blk 123" %>
  </div>
</div>
```

---

## Step 5.4 — CF Queue Webhook Consumer

This is how Rails receives the "device registered" event from the CF Worker.

Create `app/controllers/webhooks/cf_queue_controller.rb`:
```ruby
module Webhooks
  class CfQueueController < ActionController::API
    before_action :authenticate_webhook!

    def receive
      events = Array(params[:events] || [params])

      events.each do |event|
        case event[:type]
        when "device.registered"
          handle_device_registered(event)
        end
      end

      head :ok
    end

    private

    def handle_device_registered(event)
      device = Device.find_or_create_by!(mac_address: event[:mac]) do |d|
        d.api_key = event[:api_key]
      end
      Rails.logger.info "CF Queue: device #{device.id} (#{device.mac_address}) synced"
    end

    def authenticate_webhook!
      token = request.headers["Authorization"]&.sub(/\ABearer /, "")
      unless ActiveSupport::SecurityUtils.secure_compare(
        token.to_s, ENV.fetch("INTERNAL_RENDER_SECRET")
      )
        head :unauthorized
      end
    end
  end
end
```

---

## Step 5.5 — System Tests

Add to Gemfile:
```ruby
group :test do
  gem "capybara"
  gem "selenium-webdriver"
end
```

`spec/system/device_management_spec.rb`:
```ruby
RSpec.describe "Device management", type: :system do
  let(:user) { create(:user) }
  before do
    allow(RenderDeviceJob).to receive(:perform_later)
    sign_in user
  end

  describe "viewing devices" do
    context "with no devices" do
      it "shows empty state" do
        visit root_path
        expect(page).to have_text("No devices yet")
      end
    end

    context "with a claimed device" do
      let!(:device) { create(:device, :claimed, user: user, name: "Hallway Display") }

      it "shows device card" do
        visit root_path
        expect(page).to have_text("Hallway Display")
      end

      it "links to device config page" do
        visit root_path
        click_link "Configure"
        expect(page).to have_current_path(device_path(device))
      end
    end
  end

  describe "adding a widget" do
    let!(:device) { create(:device, :claimed, user: user) }

    it "allows adding a bus timing widget" do
      visit device_path(device)
      click_link "+ Add Widget"

      fill_in "config[bus_stop_id]", with: "83139"
      fill_in "config[stop_name]",   with: "Opp Blk 123"
      fill_in "name", with: "Front stop"
      click_button "Save Widget"

      expect(page).to have_current_path(device_path(device))
      expect(device.reload.widgets.count).to eq(1)
      expect(RenderDeviceJob).to have_received(:perform_later).with(device.id)
    end
  end

  describe "triggering a re-render" do
    let!(:device) { create(:device, :claimed, user: user) }

    it "queues a render job" do
      visit device_path(device)
      click_button "Re-render Now"

      expect(RenderDeviceJob).to have_received(:perform_later).with(device.id)
      expect(page).to have_text("Render queued")
    end
  end

  describe "claiming a device" do
    let!(:device) { create(:device, user: nil) }

    it "allows claiming via the claim URL" do
      visit claim_device_path(mac: device.mac_address)
      click_button "Claim Device"

      expect(device.reload.user).to eq(user)
      expect(page).to have_text("Device claimed")
      expect(RenderDeviceJob).to have_received(:perform_later)
    end
  end
end
```

`spec/requests/webhooks/cf_queue_spec.rb`:
```ruby
RSpec.describe "CF Queue webhook", type: :request do
  let(:secret) { ENV.fetch("INTERNAL_RENDER_SECRET", "test_secret") }
  let(:headers) { { "Authorization" => "Bearer #{secret}", "Content-Type" => "application/json" } }

  describe "POST /webhooks/cf_queue" do
    it "creates a device when receiving device.registered event" do
      expect {
        post "/webhooks/cf_queue",
          params: { type: "device.registered", mac: "AA:BB:CC:11:22:33", api_key: "dev_abc123" }.to_json,
          headers: headers
      }.to change(Device, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(Device.find_by(mac_address: "AA:BB:CC:11:22:33")).to be_present
    end

    it "is idempotent — does not create duplicates" do
      create(:device, mac_address: "AA:BB:CC:11:22:33", api_key: "dev_abc123")

      expect {
        post "/webhooks/cf_queue",
          params: { type: "device.registered", mac: "AA:BB:CC:11:22:33", api_key: "dev_abc123" }.to_json,
          headers: headers
      }.not_to change(Device, :count)
    end

    it "returns 401 without auth" do
      post "/webhooks/cf_queue",
        params: { type: "device.registered", mac: "AA:BB:CC:11:22:33" }.to_json,
        headers: { "Content-Type" => "application/json" }
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
```

---

## Step 5.6 — Run Tests and Commit

```bash
bundle exec rspec spec/system spec/requests/webhooks --format documentation

# All must pass
bundle exec rspec --format progress  # full suite
```

```bash
git add -A
git commit -m "feat(phase-5): Hotwire dashboard for device and widget management

- Dashboard index: device grid with preview thumbnails
- Device config page: settings + widget list + re-render button
- Widget CRUD: add/edit/remove widgets with type-specific config forms
- Bus timing widget config form
- Turbo Frames for widget type switching (no page reload)
- Device claiming flow via QR URL
- CF Queue webhook consumer (device.registered events)
- System tests for device management flows
- Webhook integration tests
- Full test suite passing"
```

---

## Phase 5 Complete ✓

**What works:**
- Full user-facing dashboard
- Device claiming via QR code
- Widget configuration with type-specific forms
- Manual re-render trigger
- CF Queue webhook receives device registration from CF Worker

**Next:** Phase 6 — ESP32 Firmware
