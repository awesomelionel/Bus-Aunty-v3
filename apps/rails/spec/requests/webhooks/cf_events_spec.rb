require "rails_helper"

RSpec.describe "Webhooks::CfEvents", type: :request do
  let(:secret) { "test-consumer-secret" }
  let(:valid_headers) { { "Authorization" => "Bearer #{secret}", "Content-Type" => "application/json" } }

  let(:registration_payload) do
    {
      messages: [
        { body: { event_type: "device.registered", mac: "AA:BB:CC:DD:EE:FF", firmware: "1.0.0" } }
      ]
    }.to_json
  end

  before do
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("CF_QUEUE_CONSUMER_SECRET", "").and_return(secret)
  end

  describe "POST /webhooks/cf_events" do
    context "with valid token and device.registered event" do
      it "returns 200 with acked count" do
        post "/webhooks/cf_events", params: registration_payload, headers: valid_headers
        expect(response).to have_http_status(:ok)
        expect(json_body[:acked]).to eq(1)
      end

      it "enqueues DeviceRegisteredJob" do
        expect {
          post "/webhooks/cf_events", params: registration_payload, headers: valid_headers
        }.to have_enqueued_job(DeviceRegisteredJob).with("AA:BB:CC:DD:EE:FF", "1.0.0")
      end
    end

    context "with wrong token" do
      it "returns 401" do
        post "/webhooks/cf_events",
          params: registration_payload,
          headers: { "Authorization" => "Bearer wrong-secret", "Content-Type" => "application/json" }
        expect(response).to have_http_status(:unauthorized)
      end

      it "does not enqueue any job" do
        expect {
          post "/webhooks/cf_events",
            params: registration_payload,
            headers: { "Authorization" => "Bearer wrong-secret", "Content-Type" => "application/json" }
        }.not_to have_enqueued_job(DeviceRegisteredJob)
      end
    end

    context "with missing token" do
      it "returns 401" do
        post "/webhooks/cf_events", params: registration_payload,
          headers: { "Content-Type" => "application/json" }
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "with unknown event type" do
      let(:unknown_payload) do
        { messages: [{ body: { event_type: "device.updated", mac: "AA:BB:CC:DD:EE:FF" } }] }.to_json
      end

      it "returns 200 and acks the message" do
        post "/webhooks/cf_events", params: unknown_payload, headers: valid_headers
        expect(response).to have_http_status(:ok)
        expect(json_body[:acked]).to eq(1)
      end

      it "does not enqueue any job" do
        expect {
          post "/webhooks/cf_events", params: unknown_payload, headers: valid_headers
        }.not_to have_enqueued_job(DeviceRegisteredJob)
      end
    end

    context "with multiple messages" do
      let(:batch_payload) do
        {
          messages: [
            { body: { event_type: "device.registered", mac: "AA:BB:CC:DD:EE:01", firmware: "1.0.0" } },
            { body: { event_type: "device.registered", mac: "AA:BB:CC:DD:EE:02", firmware: "1.0.1" } },
            { body: { event_type: "unknown.event" } }
          ]
        }.to_json
      end

      it "acks all messages" do
        post "/webhooks/cf_events", params: batch_payload, headers: valid_headers
        expect(json_body[:acked]).to eq(3)
      end

      it "enqueues a job for each device.registered event" do
        expect {
          post "/webhooks/cf_events", params: batch_payload, headers: valid_headers
        }.to have_enqueued_job(DeviceRegisteredJob).twice
      end
    end
  end
end
