class DeviceRegisteredJob < ApplicationJob
  queue_as :default

  def perform(device_id)
    # Phase 3 will flesh this out — trigger first render
    Rails.logger.info "Device #{device_id} registered"
  end
end
