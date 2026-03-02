class RenderedImage < ApplicationRecord
  belongs_to :device

  scope :current, -> { where(current: true) }

  before_create :deactivate_previous

  private

  def deactivate_previous
    device.rendered_images.update_all(current: false)
  end
end
