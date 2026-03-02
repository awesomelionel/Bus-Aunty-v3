class SchedulerJob < ApplicationJob
  queue_as :critical

  def perform
    Device.claimed.due_for_render.find_each do |device|
      RenderDeviceJob.perform_later(device.id)
    end
  end
end
