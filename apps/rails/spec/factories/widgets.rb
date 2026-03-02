FactoryBot.define do
  factory :widget do
    association :device
    widget_type { "bus_timing" }
    position { 0 }
    name { "Bus Widget" }
    config { {} }
    duration_seconds { 30 }
  end
end
