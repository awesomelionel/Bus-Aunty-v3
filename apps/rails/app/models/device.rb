class Device < ApplicationRecord
  belongs_to :user, optional: true
  has_many :widgets, -> { order(:position) }, dependent: :destroy
  has_many :rendered_images, dependent: :destroy
  has_one :current_image, -> { where(current: true) }, class_name: "RenderedImage"

  before_create :generate_api_key

  scope :claimed, -> { where.not(user_id: nil) }
  scope :unclaimed, -> { where(user_id: nil) }
  scope :due_for_render, -> { where("next_render_at <= ?", Time.current) }

  def claimed?
    user.present?
  end

  def claim!(user)
    update!(user: user, claimed_at: Time.current)
  end

  private

  def generate_api_key
    self.api_key = "dev_#{SecureRandom.hex(16)}"
  end
end
