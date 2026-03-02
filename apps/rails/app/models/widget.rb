class Widget < ApplicationRecord
  belongs_to :device

  TYPES = %w[bus_timing clock weather custom_text].freeze

  validates :widget_type, inclusion: { in: TYPES }
  validates :position, presence: true, numericality: { greater_than_or_equal_to: 0 }

  default_scope { order(:position) }
end
