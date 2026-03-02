class RenderDeviceJob < ApplicationJob
  queue_as :default

  HASH_EXPIRY = 24.hours

  def perform(device_id)
    device = Device.includes(:widgets).find(device_id)
    return unless device.claimed?

    # Fetch live data for all widgets
    widget_data = RenderDataFetcher.new.fetch(device)

    # Delta detection — skip render if data hasn't changed
    data_hash = compute_hash(widget_data)
    cache_key = "render_hash:#{device.id}"

    if $redis.get(cache_key) == data_hash
      # Data unchanged — just push out next render time
      device.update_columns(next_render_at: next_render_at(widget_data))
      return
    end

    # Render → upload → push to KV
    png_data  = ImageRenderer.new.render(device, widget_data)
    image_url = R2StorageService.new.upload(device_id: device.id, png_data: png_data)
    interval  = smart_interval(widget_data)

    CloudflareKvService.new.write_device_cache(
      api_key:          device.api_key,
      image_url:        image_url,
      refresh_interval: interval,
    )

    # Persist state
    device.update_columns(
      last_rendered_at: Time.current,
      next_render_at:   Time.current + interval.seconds,
    )

    $redis.set(cache_key, data_hash, ex: HASH_EXPIRY.to_i)
  end

  private

  def compute_hash(data)
    Digest::SHA256.hexdigest(data.to_json)
  end

  # Derives next refresh interval (seconds) from bus arrival data.
  # Falls back to device.refresh_interval_seconds for non-bus widgets.
  def smart_interval(widget_data)
    arrival_minutes = extract_arrival_minutes(widget_data)
    return 900 if arrival_minutes.nil?

    case arrival_minutes
    when (..2)   then 20
    when (2..5)  then 30
    when (5..10) then 60
    else              120
    end
  end

  def next_render_at(widget_data)
    Time.current + smart_interval(widget_data).seconds
  end

  # Returns the soonest bus arrival in minutes across all bus_timing widgets,
  # or nil if there are no bus_timing widgets.
  def extract_arrival_minutes(widget_data)
    minutes_list = widget_data.values.filter_map do |data|
      next unless data.is_a?(Hash) && data["arrivals"]

      data["arrivals"].map { |a| a["minutes_away"].to_f }.min
    end

    minutes_list.min
  end
end
