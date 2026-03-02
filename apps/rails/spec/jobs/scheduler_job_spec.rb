require "rails_helper"

RSpec.describe SchedulerJob, type: :job do
  describe "#perform" do
    let(:user) { create(:user) }

    it "enqueues RenderDeviceJob for each claimed device that is due" do
      due_device     = create(:device, :claimed, user: user, next_render_at: 1.minute.ago)
      future_device  = create(:device, :claimed, user: user, next_render_at: 5.minutes.from_now)
      unclaimed      = create(:device, next_render_at: 1.minute.ago)

      expect {
        described_class.perform_now
      }.to have_enqueued_job(RenderDeviceJob).with(due_device.id).once

      expect(RenderDeviceJob).not_to have_been_enqueued.with(future_device.id)
      expect(RenderDeviceJob).not_to have_been_enqueued.with(unclaimed.id)
    end
  end
end
