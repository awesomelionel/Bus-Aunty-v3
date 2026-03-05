class WidgetsController < ApplicationController
  before_action :authenticate_user!
  before_action :set_device
  before_action :set_widget, only: [:edit, :update, :destroy]

  def new
    @widget = @device.widgets.build
  end

  def create
    @widget = @device.widgets.build(widget_params)
    @widget.position = @device.widgets.count

    if @widget.save
      RenderDeviceJob.perform_later(@device.id)
      redirect_to device_path(@device), notice: "Widget added"
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
  end

  def update
    if @widget.update(widget_params)
      RenderDeviceJob.perform_later(@device.id)
      redirect_to device_path(@device), notice: "Widget updated"
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @widget.destroy
    RenderDeviceJob.perform_later(@device.id)
    redirect_to device_path(@device), notice: "Widget removed"
  end

  private

  def set_device
    @device = current_user.devices.find(params[:device_id])
  end

  def set_widget
    @widget = @device.widgets.find(params[:id])
  end

  def widget_params
    params.require(:widget).permit(:name, :widget_type, :duration_seconds, config: {})
  end
end
