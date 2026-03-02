require "rails_helper"

RSpec.describe CloudflareKvService do
  let(:service) { described_class.new }

  before do
    stub_const("ENV", ENV.to_h.merge(
      "CF_ACCOUNT_ID"      => "acct-123",
      "CF_KV_NAMESPACE_ID" => "ns-abc",
      "CF_API_TOKEN"       => "tok-xyz",
    ))
  end

  describe "#write_device_cache" do
    let(:kv_url) do
      "https://api.cloudflare.com/client/v4/accounts/acct-123/storage/kv/namespaces/ns-abc/values/device:dev_abc123"
    end

    it "PUTs correct payload to CF KV API" do
      stub = stub_request(:put, kv_url)
        .with(
          headers: {
            "Authorization" => "Bearer tok-xyz",
            "Content-Type"  => "application/json",
          },
          body: { image_url: "https://r2.example.com/images/1.png", refresh_interval: 30 }.to_json,
        )
        .to_return(status: 200, body: '{"success":true}')

      service.write_device_cache(
        api_key:          "dev_abc123",
        image_url:        "https://r2.example.com/images/1.png",
        refresh_interval: 30,
      )

      expect(stub).to have_been_requested
    end

    it "raises on non-200 response" do
      stub_request(:put, kv_url).to_return(status: 403, body: "Forbidden")

      expect {
        service.write_device_cache(
          api_key:          "dev_abc123",
          image_url:        "https://r2.example.com/images/1.png",
          refresh_interval: 30,
        )
      }.to raise_error(/CF KV write failed/)
    end
  end
end
