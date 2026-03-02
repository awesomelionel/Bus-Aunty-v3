module Api
  module V1
    class BaseController < ActionController::API
      before_action :authenticate_device!

      private

      def authenticate_device!
        api_key = request.headers["X-API-Key"]
        @current_device = Device.find_by(api_key: api_key)
        render json: { error: "unauthorized" }, status: :unauthorized unless @current_device
      end
    end
  end
end
