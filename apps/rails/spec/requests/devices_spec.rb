require "rails_helper"

RSpec.describe "Devices (dashboard)", type: :request do
  let(:user)       { create(:user) }
  let(:other_user) { create(:user) }

  def sign_in_as(u)
    post "/users/sign_in",
      params: { user: { email: u.email, password: "password123" } }
  end

  describe "GET /devices" do
    let!(:my_device)    { create(:device, :claimed, user: user) }
    let!(:other_device) { create(:device, :claimed, user: other_user) }

    it "returns 404 for unauthenticated users (route is restricted)" do
      get "/devices"
      expect(response).to have_http_status(:not_found)
    end

    it "lists only the current user's devices" do
      sign_in_as(user)
      get "/devices"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(my_device.mac_address)
      expect(response.body).not_to include(other_device.mac_address)
    end
  end

  describe "GET /devices/:id" do
    let!(:my_device) { create(:device, :claimed, user: user) }

    it "shows the device" do
      sign_in_as(user)
      get "/devices/#{my_device.id}"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(my_device.mac_address)
    end
  end

  describe "POST /devices/:id/claim" do
    let!(:unclaimed_device) { create(:device) }

    it "claims the device and redirects" do
      sign_in_as(user)
      post "/devices/#{unclaimed_device.id}/claim"
      expect(unclaimed_device.reload.user).to eq(user)
      expect(response).to redirect_to(device_path(unclaimed_device))
    end

    it "enqueues RenderDeviceJob after claiming" do
      sign_in_as(user)
      expect {
        post "/devices/#{unclaimed_device.id}/claim"
      }.to have_enqueued_job(RenderDeviceJob).with(unclaimed_device.id)
    end

    it "redirects with alert if device already claimed" do
      sign_in_as(user)
      unclaimed_device.claim!(other_user)
      post "/devices/#{unclaimed_device.id}/claim"
      expect(response).to redirect_to(devices_path)
    end
  end

  describe "GET /claim" do
    let!(:unclaimed_device) { create(:device, mac_address: "AA:BB:CC:DD:EE:FF") }

    it "returns 404 for unauthenticated users (route is restricted)" do
      get "/claim"
      expect(response).to have_http_status(:not_found)
    end

    it "shows device details when MAC is found" do
      sign_in_as(user)
      get "/claim", params: { mac: "AA:BB:CC:DD:EE:FF" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("AA:BB:CC:DD:EE:FF")
    end

    it "shows not-found message for unknown MAC" do
      sign_in_as(user)
      get "/claim", params: { mac: "00:00:00:00:00:00" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("00:00:00:00:00:00")
    end

    it "does not show already-claimed devices" do
      unclaimed_device.claim!(other_user)
      sign_in_as(user)
      get "/claim", params: { mac: "AA:BB:CC:DD:EE:FF" }
      expect(response.body).not_to include("Claim this device")
    end
  end
end
