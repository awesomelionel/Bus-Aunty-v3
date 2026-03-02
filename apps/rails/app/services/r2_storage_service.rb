class R2StorageService
  def initialize
    @client = Aws::S3::Client.new(
      endpoint:         "https://#{ENV.fetch("R2_ACCOUNT_ID")}.r2.cloudflarestorage.com",
      region:           "auto",
      access_key_id:     ENV.fetch("R2_ACCESS_KEY_ID"),
      secret_access_key: ENV.fetch("R2_SECRET_ACCESS_KEY"),
    )
  end

  # Uploads binary PNG data to R2 and returns the public URL.
  # Path is always images/{device_id}.png — overwrites on every render.
  def upload(device_id:, png_data:)
    key = "images/#{device_id}.png"
    @client.put_object(
      bucket:       ENV.fetch("R2_BUCKET"),
      key:          key,
      body:         png_data,
      content_type: "image/png",
    )
    "#{ENV.fetch("R2_PUBLIC_URL")}/#{key}"
  end
end
