require "rails_helper"

RSpec.describe RenderedImage, type: :model do
  describe "deactivating previous images" do
    it "marks previous images as not current when new one is created" do
      device = create(:device)
      old_image = create(:rendered_image, device: device, current: true)
      new_image = create(:rendered_image, device: device, current: true)
      expect(old_image.reload.current).to be false
      expect(new_image.reload.current).to be true
    end
  end
end
