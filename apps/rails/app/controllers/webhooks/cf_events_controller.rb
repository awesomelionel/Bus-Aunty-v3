module Webhooks
  class CfEventsController < ApplicationController
    skip_before_action :verify_authenticity_token

    def receive
      return unless authenticate_consumer!

      acked = 0
      messages = params[:messages] || []

      messages.each do |message|
        body = message.is_a?(ActionController::Parameters) ? message.to_unsafe_h : message
        body = body["body"] || body[:body] || {}
        event_type = body["event_type"] || body[:event_type]

        if event_type == "device.registered"
          mac      = body["mac"] || body[:mac]
          firmware = body["firmware"] || body[:firmware]
          DeviceRegisteredJob.perform_later(mac, firmware)
        end
        # Ack all messages (including unknown event types) to prevent redelivery
        acked += 1
      end

      render json: { acked: acked }
    end

    private

    def authenticate_consumer!
      secret = ENV.fetch("CF_QUEUE_CONSUMER_SECRET", "")
      token  = request.headers["Authorization"]&.delete_prefix("Bearer ")
      return true if ActiveSupport::SecurityUtils.secure_compare(token.to_s, secret)

      render json: { error: "Unauthorized" }, status: :unauthorized
      false
    end
  end
end
