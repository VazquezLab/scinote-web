# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Turns on SciNote features that the open-source build ships disabled (ApplicationSettings flags; the code is in core, nothing paid
# or external). Runs on every install path that migrates: first-run.sh (schema:load, migrate, seed), upgrade.sh, local db:migrate.
# Existing keys win, so a flag an operator set to false (or to anything else) is never overridden; to turn a feature off later,
# set its key to false in the settings row. Rationale and inventory: README "Enabled SciNote features".
# Never let core's db/structure.sql record this version (build-release.sh refuses): a fresh install would then skip the data.
class ObtEnableFeatures < ActiveRecord::Migration[8.1]
  FLAGS = {
    'user_groups_enabled' => true,                 # Groups
    'label_templates_enabled' => true,             # Label templates (preview guarded: lib/openbench_task_layout/label_preview.rb)
    'forms_enabled' => true,                       # Forms
    'equipment_booking_enabled' => true,           # Equipment booking
    'stock_management_enabled' => true,            # Inventory stock + reminders
    'repository_row_connections_enabled' => true,  # Inventory item relationships
    'storage_locations_enabled' => true,           # Storage locations
    'versioned_attachments_enabled' => true,       # All file versions listed + restore
    'protocol_content_locking_enabled' => true     # Lock step contents in protocol templates
  }.freeze

  def up
    # One statement: insert the row, or merge into an existing JSON-object row (right side of || wins = existing keys kept).
    # A row whose values is not a JSON object is left untouched and RETURNING yields nothing.
    id = select_value(<<~SQL.squish)
      INSERT INTO settings (type, "values") VALUES ('ApplicationSettings', #{quote(FLAGS.to_json)}::jsonb)
      ON CONFLICT (type) DO UPDATE SET "values" = EXCLUDED."values" || settings."values"
        WHERE jsonb_typeof(settings."values") = 'object'
      RETURNING id
    SQL
    raise 'obt_enable_features: ApplicationSettings values is not a JSON object; fix the settings row, then migrate again' if id.nil?
  end

  def down
    raise ActiveRecord::IrreversibleMigration # the previous values cannot be reconstructed
  end
end
