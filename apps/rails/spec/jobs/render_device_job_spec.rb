require "rails_helper"

RSpec.describe RenderDeviceJob, type: :job do
  let(:user)   { create(:user) }
  let(:device) { create(:device, :claimed, user: user, next_render_at: 1.minute.ago) }
  let!(:widget) do
    create(:widget, device: device, widget_type: "bus_timing",
           config: { "bus_stop_id" => "83139", "service_no" => "107" })
  end

  let(:bus_data) do
    { device.widgets.first.id => { "arrivals" => [{ "minutes_away" => 3 }] } }
  end
  let(:png_data) { "fake-png-bytes" }
  let(:image_url) { "https://pub.example.com/images/#{device.id}.png" }

  let(:fetcher)    { instance_double(RenderDataFetcher, fetch: bus_data) }
  let(:renderer)   { instance_double(ImageRenderer, render: png_data) }
  let(:r2_service) { instance_double(R2StorageService, upload: image_url) }
  let(:kv_service) { instance_double(CloudflareKvService, write_device_cache: nil) }
  let(:redis)      { instance_double(Redis, get: nil, set: nil) }

  before do
    allow(RenderDataFetcher).to receive(:new).and_return(fetcher)
    allow(ImageRenderer).to receive(:new).and_return(renderer)
    allow(R2StorageService).to receive(:new).and_return(r2_service)
    allow(CloudflareKvService).to receive(:new).and_return(kv_service)
    allow($redis).to receive(:get).and_return(nil)
    allow($redis).to receive(:set)
  end

  it "fetches data, renders, uploads to R2, and writes to KV" do
    described_class.perform_now(device.id)

    expect(fetcher).to have_received(:fetch).with(device)
    expect(renderer).to have_received(:render).with(device, bus_data)
    expect(r2_service).to have_received(:upload).with(device_id: device.id, png_data: png_data)
    expect(kv_service).to have_received(:write_device_cache).with(
      api_key:          device.api_key,
      image_url:        image_url,
      refresh_interval: 30,  # 3 min arrival → 30s interval
    )
  end

  it "updates last_rendered_at and next_render_at on the device" do
    freeze_time do
      described_class.perform_now(device.id)
      device.reload
      expect(device.last_rendered_at).to be_within(1.second).of(Time.current)
      expect(device.next_render_at).to be_within(1.second).of(30.seconds.from_now)
    end
  end

  it "caches the data hash in Redis" do
    described_class.perform_now(device.id)
    expect($redis).to have_received(:set).with(
      "render_hash:#{device.id}",
      an_instance_of(String),
      ex: RenderDeviceJob::HASH_EXPIRY.to_i,
    )
  end

  context "when data hash is unchanged (delta detection)" do
    before do
      expected_hash = Digest::SHA256.hexdigest(bus_data.to_json)
      allow($redis).to receive(:get).with("render_hash:#{device.id}").and_return(expected_hash)
    end

    it "skips render and upload" do
      described_class.perform_now(device.id)
      expect(renderer).not_to have_received(:render)
      expect(r2_service).not_to have_received(:upload)
      expect(kv_service).not_to have_received(:write_device_cache)
    end

    it "still updates next_render_at" do
      freeze_time do
        described_class.perform_now(device.id)
        device.reload
        expect(device.next_render_at).to be_within(1.second).of(30.seconds.from_now)
      end
    end
  end

  context "when device is unclaimed" do
    let(:device) { create(:device) }

    it "does nothing" do
      described_class.perform_now(device.id)
      expect(fetcher).not_to have_received(:fetch)
    end
  end

  describe "smart_interval" do
    [
      [1,   20],
      [3,   30],
      [7,   60],
      [15, 120],
    ].each do |minutes, expected_interval|
      it "returns #{expected_interval}s when bus is #{minutes} min away" do
        data = { device.widgets.first.id => { "arrivals" => [{ "minutes_away" => minutes }] } }
        allow(fetcher).to receive(:fetch).and_return(data)

        described_class.perform_now(device.id)

        expect(kv_service).to have_received(:write_device_cache).with(
          hash_including(refresh_interval: expected_interval)
        )
      end
    end
  end
end
