class CloudflareKvService
  BASE_URL = "https://api.cloudflare.com/client/v4"

  def initialize
    @account_id    = ENV.fetch("CF_ACCOUNT_ID")
    @namespace_id  = ENV.fetch("CF_KV_NAMESPACE_ID")
    @api_token     = ENV.fetch("CF_API_TOKEN")
  end

  # Writes device display data to KV.
  # Key: device:{api_key}  Value: { image_url:, refresh_interval: }
  def write_device_cache(api_key:, image_url:, refresh_interval:)
    url = "#{BASE_URL}/accounts/#{@account_id}/storage/kv/namespaces/#{@namespace_id}/values/device:#{api_key}"
    payload = { image_url: image_url, refresh_interval: refresh_interval }.to_json

    response = HTTPX.with(
      headers: {
        "Authorization" => "Bearer #{@api_token}",
        "Content-Type"  => "application/json",
      }
    ).put(url, body: payload)

    raise "CF KV write failed (#{response.status}): #{response.body}" unless response.status == 200
  end
end
