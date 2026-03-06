class DevicesController < ApplicationController
  before_action :authenticate_user!
  before_action :set_device, except: [:index]

  def index
    @devices = current_user.devices.order(created_at: :desc)
  end

  def show
    @widgets = @device.widgets.order(:position)
  end

  def edit; end

  def update
    if @device.update(device_params)
      RenderDeviceJob.perform_later(@device.id) if @device.saved_change_to_refresh_interval_seconds?
      redirect_to device_path(@device), notice: "Device settings saved"
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def render_now
    RenderDeviceJob.perform_later(@device.id)
    redirect_to device_path(@device), notice: "Render queued"
  end

  def preview
    @image = @device.current_image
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
    unless @device.user.nil? || @device.user == current_user
      redirect_to devices_path, alert: "Not your device"
    end
  rescue ActiveRecord::RecordNotFound
    redirect_to devices_path, alert: "Device not found"
  end

  def device_params
    params.require(:device).permit(:name, :refresh_interval_seconds, :timezone)
  end
end
