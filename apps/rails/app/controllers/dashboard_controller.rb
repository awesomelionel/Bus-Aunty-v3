class DashboardController < ApplicationController
  before_action :authenticate_user!

  def index
    @devices = current_user.devices.order(created_at: :desc)
  end
end
