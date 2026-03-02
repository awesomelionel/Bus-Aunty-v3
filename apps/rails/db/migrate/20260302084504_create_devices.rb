class CreateDevices < ActiveRecord::Migration[8.1]
  def change
    create_table :devices do |t|
      t.string :mac_address, null: false
      t.string :api_key, null: false
      t.string :name
      t.references :user, null: true, foreign_key: true
      t.integer :refresh_interval_seconds, null: false, default: 900
      t.string :timezone, default: "UTC"
      t.datetime :last_seen_at
      t.datetime :last_rendered_at
      t.datetime :next_render_at
      t.integer :battery_level
      t.string :firmware_version
      t.datetime :claimed_at

      t.timestamps
    end

    add_index :devices, :mac_address, unique: true
    add_index :devices, :api_key, unique: true
  end
end
