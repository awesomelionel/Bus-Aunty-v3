class User < ApplicationRecord
  # Include default devise modules. Others available are:
  # :confirmable, :lockable, :timeoutable, :trackable and :omniauthable
  devise :database_authenticatable, :registerable, :recoverable, :rememberable, :validatable

  attr_accessor :skip_password_validation

  def password_required?
    return false if skip_password_validation
    !persisted? || !password.nil? || !password_confirmation.nil?
  end

  has_many :devices, dependent: :destroy

  def generate_magic_link_token!
    update!(
      magic_link_token: SecureRandom.urlsafe_base64(32),
      magic_link_sent_at: Time.current
    )
  end

  def magic_link_expired?
    magic_link_sent_at.nil? || magic_link_sent_at < 15.minutes.ago
  end

  def consume_magic_link_token!
    update!(magic_link_token: nil, magic_link_sent_at: nil)
  end
end
