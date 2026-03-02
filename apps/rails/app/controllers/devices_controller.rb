class DevicesController < ApplicationController
  before_action :authenticate_user!
  before_action :set_device

  def index
    @devices = current_user.devices
  end

  def show
  end

  def claim
    if @device.claimed?
      render json: { error: "already claimed" }, status: :unprocessable_entity
      return
    end
    @device.claim!(current_user)
    redirect_to device_path(@device), notice: "Device claimed successfully"
  end

  private

  def set_device
    @device = Device.find(params[:id])
  end
end
