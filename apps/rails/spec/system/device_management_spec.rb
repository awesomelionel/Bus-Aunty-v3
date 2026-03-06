require "rails_helper"

RSpec.describe "Device management", type: :system do
  let(:user) { create(:user) }

  before do
    allow(RenderDeviceJob).to receive(:perform_later)
    login_as(user, scope: :user)
  end

  after do
    Warden.test_reset!
  end

  describe "viewing devices" do
    context "with no devices" do
      it "shows empty state" do
        visit root_path
        expect(page).to have_text("No devices yet")
      end
    end

    context "with a claimed device" do
      let!(:device) { create(:device, :claimed, user: user, name: "Hallway Display") }

      it "shows device name" do
        visit root_path
        expect(page).to have_text("Hallway Display")
      end

      it "links to device config page" do
        visit root_path
        click_link "Configure"
        expect(page).to have_current_path(device_path(device))
      end
    end
  end

  describe "adding a widget" do
    let!(:device) { create(:device, :claimed, user: user) }

    it "allows adding a bus timing widget" do
      visit device_path(device)
      click_link "+ Add Widget"

      fill_in "widget[config][bus_stop_id]", with: "83139"
      fill_in "widget[name]", with: "Front stop"
      click_button "Add Widget"

      expect(page).to have_current_path(device_path(device))
      expect(device.reload.widgets.count).to eq(1)
      expect(RenderDeviceJob).to have_received(:perform_later).with(device.id)
    end
  end

  describe "triggering a re-render" do
    let!(:device) { create(:device, :claimed, user: user) }

    it "queues a render job and shows notice" do
      visit device_path(device)
      click_button "Re-render Now"

      expect(RenderDeviceJob).to have_received(:perform_later).with(device.id)
      expect(page).to have_text("Render queued")
    end
  end

  describe "claiming a device" do
    let!(:device) { create(:device, user: nil) }

    it "allows claiming via the claim URL" do
      visit claim_page_path(mac: device.mac_address)
      click_button "Claim this device"

      expect(device.reload.user).to eq(user)
      expect(page).to have_text("Device claimed")
      expect(RenderDeviceJob).to have_received(:perform_later)
    end
  end

  describe "editing device settings" do
    let!(:device) { create(:device, :claimed, user: user, name: "Old Name") }

    it "updates device name" do
      visit edit_device_path(device)
      fill_in "device[name]", with: "New Name"
      click_button "Save Settings"

      expect(page).to have_current_path(device_path(device))
      expect(page).to have_text("Device settings saved")
      expect(device.reload.name).to eq("New Name")
    end
  end
end
