FactoryBot.define do
  factory :device do
    mac_address { "#{SecureRandom.hex(1).upcase}:#{SecureRandom.hex(1).upcase}:AA:BB:CC:DD" }
    firmware_version { "1.0.0" }
    refresh_interval_seconds { 900 }
    timezone { "UTC" }

    trait :claimed do
      association :user
      claimed_at { Time.current }
    end

    trait :with_widget do
      after(:create) do |device|
        create(:widget, device: device)
      end
    end
  end
end
