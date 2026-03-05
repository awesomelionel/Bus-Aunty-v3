class MagicLinkMailer < ApplicationMailer
  def sign_in(user, token_url)
    @token_url = token_url
    mail(to: user.email, subject: "Sign in to Bus Aunty")
  end
end
