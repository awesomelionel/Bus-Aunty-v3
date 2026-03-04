require "rails_helper"

RSpec.describe "Authentication", type: :request do
  before { ActionMailer::Base.deliveries.clear }

  # ---------------------------------------------------------------------------
  # Root redirect
  # ---------------------------------------------------------------------------
  describe "GET /" do
    it "redirects to sign-in" do
      get "/"
      expect(response).to redirect_to(new_user_session_path)
    end
  end

  # ---------------------------------------------------------------------------
  # Sign up
  # ---------------------------------------------------------------------------
  describe "POST /users (sign up)" do
    context "with valid params" do
      it "creates a user and redirects to sign-in with notice" do
        expect {
          post "/users", params: { user: { email: "new@example.com", password: "password123", password_confirmation: "password123" } }
        }.to change(User, :count).by(1)

        expect(response).to redirect_to(new_user_session_path)
        follow_redirect!
        expect(response.body).to include("Account created")
      end

      it "does not sign the user in" do
        post "/users", params: { user: { email: "new@example.com", password: "password123", password_confirmation: "password123" } }
        follow_redirect!
        # If signed in, /devices would be accessible; sign-in page should be rendered instead
        expect(response.body).to include("Log in")
      end
    end

    context "with mismatched passwords" do
      it "re-renders the form with errors" do
        post "/users", params: { user: { email: "new@example.com", password: "password123", password_confirmation: "wrong" } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("confirmation")
      end
    end

    context "with a duplicate email" do
      let!(:existing_user) { create(:user, email: "taken@example.com") }

      it "re-renders the form with an error" do
        post "/users", params: { user: { email: "taken@example.com", password: "password123", password_confirmation: "password123" } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("already been taken")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Sign in
  # ---------------------------------------------------------------------------
  describe "POST /users/sign_in" do
    let!(:user) { create(:user, email: "user@example.com", password: "password123") }

    context "with correct credentials" do
      it "signs in and redirects to devices" do
        post "/users/sign_in", params: { user: { email: "user@example.com", password: "password123" } }
        expect(response).to redirect_to(devices_path)
      end
    end

    context "with wrong password" do
      it "re-renders the sign-in form" do
        post "/users/sign_in", params: { user: { email: "user@example.com", password: "wrongpassword" } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Invalid email or password")
      end
    end

    context "with unknown email" do
      it "re-renders the sign-in form" do
        post "/users/sign_in", params: { user: { email: "nobody@example.com", password: "password123" } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Invalid email or password")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Magic link
  # ---------------------------------------------------------------------------
  describe "POST /magic_link (request link)" do
    context "with an existing user's email" do
      let!(:user) { create(:user, email: "existing@example.com") }

      it "sends an email and redirects with notice" do
        post "/magic_link", params: { email: "existing@example.com" }
        expect(response).to redirect_to(new_magic_link_path)
        follow_redirect!
        expect(response.body).to include("Check your inbox")
        expect(ActionMailer::Base.deliveries.count).to eq(1)
      end

      it "does not create a duplicate user" do
        expect {
          post "/magic_link", params: { email: "existing@example.com" }
        }.not_to change(User, :count)
      end
    end

    context "with an unknown email" do
      it "creates a passwordless user and sends an email" do
        expect {
          post "/magic_link", params: { email: "brandnew@example.com" }
        }.to change(User, :count).by(1)

        new_user = User.find_by(email: "brandnew@example.com")
        expect(new_user.encrypted_password).to be_blank
        expect(ActionMailer::Base.deliveries.count).to eq(1)
      end
    end
  end

  describe "GET /magic_link (consume token)" do
    let!(:user) { create(:user, email: "user@example.com") }

    before { user.generate_magic_link_token! }

    context "with a valid token" do
      it "signs in and redirects to devices" do
        get "/magic_link", params: { token: user.magic_link_token }
        expect(response).to redirect_to(devices_path)
        follow_redirect!
        expect(response.body).to include("Signed in successfully")
      end

      it "consumes the token so it cannot be reused" do
        get "/magic_link", params: { token: user.magic_link_token }
        expect(user.reload.magic_link_token).to be_nil
      end
    end

    context "with an expired token" do
      it "redirects to magic link page with alert" do
        travel_to(16.minutes.from_now) do
          get "/magic_link", params: { token: user.magic_link_token }
        end
        expect(response).to redirect_to(new_magic_link_path)
        follow_redirect!
        expect(response.body).to include("invalid or has expired")
      end
    end

    context "with an invalid token" do
      it "redirects to magic link page with alert" do
        get "/magic_link", params: { token: "not-a-real-token" }
        expect(response).to redirect_to(new_magic_link_path)
        follow_redirect!
        expect(response.body).to include("invalid or has expired")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Password reset
  # ---------------------------------------------------------------------------
  describe "POST /users/password (request reset)" do
    let!(:user) { create(:user, email: "user@example.com") }

    it "sends a reset email for a known address" do
      post "/users/password", params: { user: { email: "user@example.com" } }
      expect(ActionMailer::Base.deliveries.count).to eq(1)
      expect(response).to redirect_to(new_user_session_path)
    end

    it "shows an error for an unknown email" do
      post "/users/password", params: { user: { email: "nobody@example.com" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("not found")
    end
  end

  describe "PUT /users/password (set new password)" do
    let!(:user) { create(:user, email: "user@example.com") }
    let(:raw_token) { user.send_reset_password_instructions }

    context "with a valid token" do
      it "updates the password and redirects to devices" do
        put "/users/password", params: {
          user: {
            reset_password_token: raw_token,
            password: "newpassword123",
            password_confirmation: "newpassword123"
          }
        }
        expect(response).to redirect_to(devices_path)
      end

      it "allows the user to sign in with the new password" do
        put "/users/password", params: {
          user: {
            reset_password_token: raw_token,
            password: "newpassword123",
            password_confirmation: "newpassword123"
          }
        }
        post "/users/sign_out", headers: { "X-HTTP-Method-Override" => "DELETE" }
        post "/users/sign_in", params: { user: { email: "user@example.com", password: "newpassword123" } }
        expect(response).to redirect_to(devices_path)
      end
    end

    context "with a passwordless (magic-link) user" do
      let!(:passwordless_user) do
        User.create!(email: "nopass@example.com", skip_password_validation: true)
      end
      let(:reset_token) { passwordless_user.send_reset_password_instructions }

      it "allows setting a first password" do
        put "/users/password", params: {
          user: {
            reset_password_token: reset_token,
            password: "firstpassword123",
            password_confirmation: "firstpassword123"
          }
        }
        expect(response).to redirect_to(devices_path)
        expect(passwordless_user.reload.encrypted_password).to be_present
      end
    end

    context "with an invalid token" do
      it "re-renders the form with an error" do
        put "/users/password", params: {
          user: {
            reset_password_token: "badtoken",
            password: "newpassword123",
            password_confirmation: "newpassword123"
          }
        }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Reset password token")
      end
    end
  end
end
