module Internal
  class RendersController < ApplicationController
    skip_before_action :verify_authenticity_token
    before_action :authenticate_internal!

    # POST /internal/render/:device_id
    # Enqueues an immediate render for the given device.
    # Called by CF Worker after a device registers or is claimed.
    def create
      device = Device.find(params[:device_id])
      RenderDeviceJob.perform_later(device.id)
      render json: { queued: true }, status: :accepted
    rescue ActiveRecord::RecordNotFound
      render json: { error: "Device not found" }, status: :not_found
    end

    private

    def authenticate_internal!
      secret = ENV.fetch("INTERNAL_RENDER_SECRET", "")
      token  = request.headers["Authorization"]&.delete_prefix("Bearer ")
      return if ActiveSupport::SecurityUtils.secure_compare(token.to_s, secret)

      render json: { error: "Unauthorized" }, status: :unauthorized
    end
  end
end
