# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_03_04_133327) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "devices", force: :cascade do |t|
    t.string "api_key", null: false
    t.integer "battery_level"
    t.datetime "claimed_at"
    t.datetime "created_at", null: false
    t.string "firmware_version"
    t.datetime "last_rendered_at"
    t.datetime "last_seen_at"
    t.string "mac_address", null: false
    t.string "name"
    t.datetime "next_render_at"
    t.integer "refresh_interval_seconds", default: 900, null: false
    t.string "timezone", default: "UTC"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["api_key"], name: "index_devices_on_api_key", unique: true
    t.index ["mac_address"], name: "index_devices_on_mac_address", unique: true
    t.index ["user_id"], name: "index_devices_on_user_id"
  end

  create_table "rendered_images", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "current"
    t.string "data_hash"
    t.bigint "device_id", null: false
    t.string "image_key"
    t.string "image_url"
    t.datetime "rendered_at"
    t.datetime "updated_at", null: false
    t.index ["device_id"], name: "index_rendered_images_on_device_id"
  end

  create_table "users", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.datetime "magic_link_sent_at"
    t.string "magic_link_token"
    t.datetime "remember_created_at"
    t.datetime "reset_password_sent_at"
    t.string "reset_password_token"
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["magic_link_token"], name: "index_users_on_magic_link_token", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
  end

  create_table "widgets", force: :cascade do |t|
    t.jsonb "config"
    t.datetime "created_at", null: false
    t.bigint "device_id", null: false
    t.integer "duration_seconds"
    t.string "name"
    t.integer "position"
    t.datetime "updated_at", null: false
    t.string "widget_type"
    t.index ["device_id"], name: "index_widgets_on_device_id"
  end

  add_foreign_key "devices", "users"
  add_foreign_key "rendered_images", "devices"
  add_foreign_key "widgets", "devices"
end
