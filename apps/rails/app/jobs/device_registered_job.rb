class DeviceRegisteredJob < ApplicationJob
  queue_as :default

  def perform(mac_address, firmware_version = nil)
    device = Device.find_or_create_by!(mac_address: mac_address)

    if firmware_version.present? && device.firmware_version != firmware_version
      device.update!(firmware_version: firmware_version)
    end

    RenderDeviceJob.perform_later(device.id) if device.claimed?
  end
end
