class CreateWidgets < ActiveRecord::Migration[8.1]
  def change
    create_table :widgets do |t|
      t.references :device, null: false, foreign_key: true
      t.string :widget_type
      t.jsonb :config
      t.integer :position
      t.integer :duration_seconds
      t.string :name

      t.timestamps
    end
  end
end
