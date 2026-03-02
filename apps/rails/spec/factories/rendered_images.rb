FactoryBot.define do
  factory :rendered_image do
    association :device
    image_key { "images/#{SecureRandom.uuid}.png" }
    image_url { "https://example.com/#{image_key}" }
    current { true }
    rendered_at { Time.current }
    data_hash { SecureRandom.hex(32) }
  end
end
