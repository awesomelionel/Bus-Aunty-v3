class CreateRenderedImages < ActiveRecord::Migration[8.1]
  def change
    create_table :rendered_images do |t|
      t.references :device, null: false, foreign_key: true
      t.string :image_key
      t.string :image_url
      t.boolean :current
      t.datetime :rendered_at
      t.string :data_hash

      t.timestamps
    end
  end
end
