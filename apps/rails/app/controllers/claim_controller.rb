class ClaimController < ApplicationController
  before_action :authenticate_user!

  def show
    @device = Device.find_by!(mac_address: params[:mac])
    if @device.claimed?
      redirect_to devices_path, alert: "Device already claimed"
    end
  end
end
