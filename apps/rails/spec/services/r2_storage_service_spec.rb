require "rails_helper"

RSpec.describe R2StorageService do
  let(:service) { described_class.new }

  before do
    stub_const("ENV", ENV.to_h.merge(
      "R2_ACCOUNT_ID"      => "test-account",
      "R2_ACCESS_KEY_ID"   => "test-key",
      "R2_SECRET_ACCESS_KEY" => "test-secret",
      "R2_BUCKET"          => "test-bucket",
      "R2_PUBLIC_URL"      => "https://pub.example.com",
    ))
  end

  describe "#upload" do
    let(:s3_client) { instance_double(Aws::S3::Client) }

    before do
      allow(Aws::S3::Client).to receive(:new).and_return(s3_client)
      allow(s3_client).to receive(:put_object)
    end

    it "uploads to the correct R2 key" do
      service.upload(device_id: 42, png_data: "fake-png")

      expect(s3_client).to have_received(:put_object).with(
        bucket:       "test-bucket",
        key:          "images/42.png",
        body:         "fake-png",
        content_type: "image/png",
      )
    end

    it "returns the public URL" do
      url = service.upload(device_id: 42, png_data: "fake-png")
      expect(url).to eq("https://pub.example.com/images/42.png")
    end
  end
end
