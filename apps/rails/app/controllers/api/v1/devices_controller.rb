module Api
  module V1
    class DevicesController < ActionController::API
      before_action :authenticate_device!, only: [:display, :heartbeat]

      # POST /api/v1/devices/register
      # Called by device on first boot — no auth required
      def register
        device = Device.find_or_initialize_by(mac_address: params[:mac])
        device.firmware_version = params[:firmware]
        device.save!

        DeviceRegisteredJob.perform_later(device.mac_address, device.firmware_version) if device.previously_new_record?

        render json: { api_key: device.api_key, registered: true }
      end

      # GET /api/v1/devices/display
      # Hot path — returns image URL and sleep interval
      def display
        @current_device.touch(:last_seen_at)

        image = @current_device.current_image
        render json: {
          image_url:        image&.image_url || placeholder_image_url,
          refresh_interval: @current_device.refresh_interval_seconds,
          firmware_update:  nil
        }
      end

      # POST /api/v1/devices/heartbeat
      def heartbeat
        @current_device.update!(
          battery_level:    params[:battery],
          firmware_version: params[:firmware],
          last_seen_at:     Time.current
        )
        head :ok
      end

      private

      def authenticate_device!
        api_key = request.headers["X-API-Key"]
        @current_device = Device.find_by(api_key: api_key)
        render json: { error: "unauthorized" }, status: :unauthorized unless @current_device
      end

      def placeholder_image_url
        "#{ENV.fetch('R2_PUBLIC_URL', '')}/placeholder.png"
      end
    end
  end
end
