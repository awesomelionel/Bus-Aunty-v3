require "rails_helper"

RSpec.describe "POST /internal/render/:device_id", type: :request do
  let(:device) { create(:device) }
  let(:secret) { "test-internal-secret" }

  before do
    stub_const("ENV", ENV.to_h.merge("INTERNAL_RENDER_SECRET" => secret))
  end

  context "with valid Bearer token" do
    it "returns 202 and queues RenderDeviceJob" do
      expect {
        post "/internal/render/#{device.id}",
             headers: { "Authorization" => "Bearer #{secret}" }
      }.to have_enqueued_job(RenderDeviceJob).with(device.id)

      expect(response).to have_http_status(:accepted)
      expect(JSON.parse(response.body)).to eq("queued" => true)
    end
  end

  context "without Authorization header" do
    it "returns 401" do
      post "/internal/render/#{device.id}"
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "with wrong token" do
    it "returns 401" do
      post "/internal/render/#{device.id}",
           headers: { "Authorization" => "Bearer wrong-secret" }
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "when device does not exist" do
    it "returns 404" do
      post "/internal/render/999999",
           headers: { "Authorization" => "Bearer #{secret}" }
      expect(response).to have_http_status(:not_found)
    end
  end
end
