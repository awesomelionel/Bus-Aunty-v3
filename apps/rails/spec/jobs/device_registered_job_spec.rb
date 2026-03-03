require "rails_helper"

RSpec.describe DeviceRegisteredJob, type: :job do
  let(:mac)      { "AA:BB:CC:DD:EE:FF" }
  let(:firmware) { "1.0.0" }

  describe "#perform" do
    context "when device does not exist" do
      it "creates the device" do
        expect { described_class.perform_now(mac, firmware) }
          .to change(Device, :count).by(1)
      end

      it "sets firmware_version from payload" do
        described_class.perform_now(mac, firmware)
        device = Device.find_by!(mac_address: mac)
        expect(device.firmware_version).to eq(firmware)
      end

      it "does not enqueue RenderDeviceJob for unclaimed device" do
        expect { described_class.perform_now(mac, firmware) }
          .not_to have_enqueued_job(RenderDeviceJob)
      end
    end

    context "when device already exists (idempotent re-registration)" do
      let!(:existing) { create(:device, mac_address: mac, firmware_version: "0.9.0") }

      it "does not create a duplicate device" do
        expect { described_class.perform_now(mac, firmware) }
          .not_to change(Device, :count)
      end

      it "updates firmware_version" do
        described_class.perform_now(mac, firmware)
        expect(existing.reload.firmware_version).to eq(firmware)
      end
    end

    context "when device is already claimed" do
      let!(:device) { create(:device, :claimed, mac_address: mac, firmware_version: firmware) }

      it "enqueues RenderDeviceJob" do
        expect { described_class.perform_now(mac, firmware) }
          .to have_enqueued_job(RenderDeviceJob).with(device.id)
      end
    end

    context "when firmware_version is nil" do
      let!(:existing) { create(:device, mac_address: mac, firmware_version: "1.0.0") }

      it "does not overwrite existing firmware_version" do
        described_class.perform_now(mac, nil)
        expect(existing.reload.firmware_version).to eq("1.0.0")
      end
    end
  end
end
