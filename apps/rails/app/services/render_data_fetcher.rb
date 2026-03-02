class RenderDataFetcher
  # Fetches live data for each widget on a device.
  # Returns a hash keyed by widget id, or raises on HTTP error.
  def fetch(device)
    data = {}
    device.widgets.each do |widget|
      data[widget.id] = fetch_widget_data(widget)
    end
    data
  end

  private

  def fetch_widget_data(widget)
    case widget.widget_type
    when "bus_timing"
      fetch_bus_timing(widget.config)
    when "clock"
      { type: "clock", timestamp: Time.current.iso8601 }
    when "weather"
      { type: "weather" }  # placeholder — extend in future phase
    when "custom_text"
      { type: "custom_text", text: widget.config["text"] }
    else
      {}
    end
  end

  def fetch_bus_timing(config)
    bus_stop_id = config["bus_stop_id"]
    service_no  = config["service_no"]

    url = "#{ENV.fetch("BUS_TIMER_API_URL")}/api/arrivals?stop=#{bus_stop_id}&service=#{service_no}"
    response = HTTPX.get(url)

    raise "Bus timing API error: #{response.error}" if response.is_a?(HTTPX::ErrorResponse)
    raise "Bus timing API error (#{response.status})" unless response.status == 200

    JSON.parse(response.body.to_s)
  end
end
