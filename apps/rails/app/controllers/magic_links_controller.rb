class MagicLinksController < ApplicationController
  skip_before_action :authenticate_user!, raise: false

  def new
  end

  def create
    email = params[:email].to_s.strip.downcase
    user = User.find_by(email: email) || User.create!(email: email, skip_password_validation: true)
    user.generate_magic_link_token!
    token_url = magic_link_url(token: user.magic_link_token)
    MagicLinkMailer.sign_in(user, token_url).deliver_now
    redirect_to new_magic_link_path, notice: "Check your inbox — a sign-in link is on its way."
  end

  def show
    user = User.find_by(magic_link_token: params[:token])

    if user.nil? || user.magic_link_expired?
      redirect_to new_magic_link_path, alert: "That link is invalid or has expired."
      return
    end

    user.consume_magic_link_token!
    sign_in(user)
    redirect_to devices_path, notice: "Signed in successfully."
  end
end
