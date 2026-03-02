require "rails_helper"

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
