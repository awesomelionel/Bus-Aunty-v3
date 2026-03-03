Rails.application.routes.draw do
  devise_for :users

  namespace :api do
    namespace :v1 do
      post "devices/register",  to: "devices#register"
      get  "devices/display",   to: "devices#display"
      post "devices/heartbeat", to: "devices#heartbeat"
    end
  end

  namespace :webhooks do
    post "cf_events", to: "cf_events#receive"
  end

  authenticated :user do
    resources :devices, only: [:index, :show] do
      post :claim, on: :member
      resources :widgets, only: [:new, :create, :edit, :update, :destroy]
    end
    get "claim", to: "claim#show"
  end

  namespace :internal do
    post "render/:device_id", to: "renders#create", as: :render_device
  end

  get "up" => "rails/health#show", as: :rails_health_check

  root to: "rails/health#show"
end
