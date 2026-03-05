Rails.application.routes.draw do
  devise_for :users, controllers: { registrations: "users/registrations" }
  resource :magic_link, only: [:new, :create, :show]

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

  if Rails.env.development?
    mount LetterOpenerWeb::Engine, at: "/letter_opener"
  end

  get "up" => "rails/health#show", as: :rails_health_check

  root to: redirect("/users/sign_in")
end
