# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Notes sub-templates: named Markdown snippets shared by a team (inserts_controller.rb).
class CreateObtNoteTemplates < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_note_templates do |t|
      t.bigint :team_id, null: false, index: true
      t.string :name, null: false
      t.text :markdown, null: false
      t.bigint :created_by_id, null: false
      t.datetime :created_at, null: false
    end
    add_foreign_key :obt_note_templates, :teams, on_delete: :cascade
  end
end
