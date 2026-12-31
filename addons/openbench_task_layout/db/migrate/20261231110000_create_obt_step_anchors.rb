# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The stable id Notes links use for a protocol step (lib/openbench_task_layout/step_links.rb). A copy of a step carries the same uid
# (so a copied task's Notes links point at its own steps): unique per step, not per uid. Gone with its step.
class CreateObtStepAnchors < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_step_anchors do |t|
      t.bigint :step_id, null: false, index: { unique: true }
      t.string :uid, null: false, index: true
    end
    add_foreign_key :obt_step_anchors, :steps, on_delete: :cascade
  end
end
