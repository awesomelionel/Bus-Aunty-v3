require "rails_helper"

RSpec.describe "Widgets", type: :request do
  let(:user)   { create(:user) }
  let(:device) { create(:device, :claimed, user: user) }

  def sign_in_as(u)
    post "/users/sign_in",
      params: { user: { email: u.email, password: "password123" } }
  end

  describe "GET /devices/:device_id/widgets/new" do
    it "renders the new widget form" do
      sign_in_as(user)
      get "/devices/#{device.id}/widgets/new"
      expect(response).to have_http_status(:ok)
    end
  end

  describe "POST /devices/:device_id/widgets" do
    let(:valid_params) do
      {
        widget: {
          name: "My Bus Stop",
          widget_type: "bus_timing",
          duration_seconds: 30,
          config: { bus_stop_id: "83139", service_no: "107" }
        }
      }
    end

    it "creates the widget and redirects to device" do
      sign_in_as(user)
      expect {
        post "/devices/#{device.id}/widgets", params: valid_params
      }.to change(Widget, :count).by(1)
      expect(response).to redirect_to(device_path(device))
    end

    it "enqueues RenderDeviceJob after creating a widget" do
      sign_in_as(user)
      expect {
        post "/devices/#{device.id}/widgets", params: valid_params
      }.to have_enqueued_job(RenderDeviceJob).with(device.id)
    end

    it "returns 422 for invalid widget" do
      sign_in_as(user)
      post "/devices/#{device.id}/widgets",
        params: { widget: { widget_type: "invalid_type", duration_seconds: 30 } }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "returns 404 for another user's device" do
      other_device = create(:device, :claimed, user: create(:user))
      sign_in_as(user)
      post "/devices/#{other_device.id}/widgets", params: valid_params
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "PATCH /devices/:device_id/widgets/:id" do
    let!(:widget) { create(:widget, device: device, widget_type: "bus_timing") }

    it "updates the widget and redirects" do
      sign_in_as(user)
      patch "/devices/#{device.id}/widgets/#{widget.id}",
        params: { widget: { name: "Updated Name", widget_type: "bus_timing", duration_seconds: 60, config: {} } }
      expect(response).to redirect_to(device_path(device))
      expect(widget.reload.name).to eq("Updated Name")
    end

    it "enqueues RenderDeviceJob after updating" do
      sign_in_as(user)
      expect {
        patch "/devices/#{device.id}/widgets/#{widget.id}",
          params: { widget: { name: "Updated", widget_type: "bus_timing", duration_seconds: 60, config: {} } }
      }.to have_enqueued_job(RenderDeviceJob).with(device.id)
    end
  end

  describe "DELETE /devices/:device_id/widgets/:id" do
    let!(:widget) { create(:widget, device: device) }

    it "destroys the widget and redirects" do
      sign_in_as(user)
      expect {
        delete "/devices/#{device.id}/widgets/#{widget.id}"
      }.to change(Widget, :count).by(-1)
      expect(response).to redirect_to(device_path(device))
    end

    it "enqueues RenderDeviceJob after destroying" do
      sign_in_as(user)
      expect {
        delete "/devices/#{device.id}/widgets/#{widget.id}"
      }.to have_enqueued_job(RenderDeviceJob).with(device.id)
    end
  end
end
