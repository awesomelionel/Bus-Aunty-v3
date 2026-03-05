class ClaimController < ApplicationController
  before_action :authenticate_user!

  def show
    @device = Device.unclaimed.find_by(mac_address: params[:mac]) if params[:mac].present?
  end
end
