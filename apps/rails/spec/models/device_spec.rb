require "rails_helper"

RSpec.describe Device, type: :model do
  describe "api_key generation" do
    it "generates an api_key with dev_ prefix on create" do
      device = create(:device)
      expect(device.api_key).to match(/\Adev_[a-f0-9]{32}\z/)
    end

    it "does not change api_key on update" do
      device = create(:device)
      original_key = device.api_key
      device.update!(name: "new name")
      expect(device.api_key).to eq(original_key)
    end
  end

  describe "#claimed?" do
    it "returns false when no user" do
      expect(build(:device, user: nil)).not_to be_claimed
    end

    it "returns true when user assigned" do
      expect(build(:device, user: build(:user))).to be_claimed
    end
  end

  describe "#claim!" do
    it "assigns user and sets claimed_at" do
      device = create(:device)
      user = create(:user)
      device.claim!(user)
      expect(device.user).to eq(user)
      expect(device.claimed_at).to be_present
    end
  end

  describe ".due_for_render" do
    it "returns devices where next_render_at is in the past" do
      due = create(:device, next_render_at: 1.minute.ago)
      not_due = create(:device, next_render_at: 1.minute.from_now)
      expect(Device.due_for_render).to include(due)
      expect(Device.due_for_render).not_to include(not_due)
    end
  end
end
