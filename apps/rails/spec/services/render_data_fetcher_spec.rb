require "rails_helper"

RSpec.describe RenderDataFetcher do
  let(:fetcher) { described_class.new }

  before do
    stub_const("ENV", ENV.to_h.merge(
      "BUS_TIMER_API_URL" => "https://bus.example.com",
    ))
  end

  describe "#fetch" do
    let(:device) { create(:device, :claimed) }

    context "with a bus_timing widget" do
      let!(:widget) do
        create(:widget, device: device, widget_type: "bus_timing",
               config: { "bus_stop_id" => "83139", "service_no" => "107" })
      end

      let(:arrival_payload) do
        { "arrivals" => [{ "minutes_away" => 3 }, { "minutes_away" => 15 }] }.to_json
      end

      before do
        stub_request(:get, "https://bus.example.com/api/arrivals?stop=83139&service=107")
          .to_return(status: 200, body: arrival_payload, headers: { "Content-Type" => "application/json" })
      end

      it "returns arrival data keyed by widget id" do
        result = fetcher.fetch(device)
        expect(result[widget.id]["arrivals"].first["minutes_away"]).to eq(3)
      end
    end

    context "when bus API returns non-200" do
      let!(:widget) do
        create(:widget, device: device, widget_type: "bus_timing",
               config: { "bus_stop_id" => "00000", "service_no" => "999" })
      end

      before do
        stub_request(:get, "https://bus.example.com/api/arrivals?stop=00000&service=999")
          .to_return(status: 500)
      end

      it "raises an error" do
        expect { fetcher.fetch(device) }.to raise_error(/Bus timing API error/)
      end
    end

    context "with a custom_text widget" do
      let!(:widget) do
        create(:widget, device: device, widget_type: "custom_text",
               config: { "text" => "Hello world" })
      end

      it "returns the text without HTTP call" do
        result = fetcher.fetch(device)
        expect(result[widget.id][:text]).to eq("Hello world")
      end
    end
  end
end
