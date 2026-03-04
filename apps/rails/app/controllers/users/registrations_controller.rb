class Users::RegistrationsController < Devise::RegistrationsController
  def create
    build_resource(sign_up_params)
    resource.save
    if resource.persisted?
      redirect_to new_user_session_path, notice: "Account created! Please sign in."
    else
      clean_up_passwords resource
      set_minimum_password_length
      respond_with resource
    end
  end
end
