class DevicesController < ApplicationController
  before_action :authenticate_user!
  before_action :set_device, only: [:show, :claim]

  def index
    @devices = current_user.devices
  end

  def show
  end

  def claim
    if @device.claimed?
      redirect_to devices_path, alert: "Device already claimed"
      return
    end
    @device.claim!(current_user)
    RenderDeviceJob.perform_later(@device.id)
    redirect_to device_path(@device), notice: "Device claimed successfully"
  end

  private

  def set_device
    @device = Device.find(params[:id])
  end
end
