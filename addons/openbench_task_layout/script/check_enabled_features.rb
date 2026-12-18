# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Production check of the enabled SciNote features (shipped; test/enabled_features_check.rb is the fuller dev check).
# Run: deploy/bin/scinote-run.sh exec bin/rails runner addons/openbench_task_layout/script/check_enabled_features.rb
# Prints each flag as "true", "explicit false" (an operator's opt-out), "missing" or "invalid", with the gate core actually
# consults. Last line FEATURES_OK only if: every flag is stored as JSON true or false, every gate agrees with its stored value,
# the migration is recorded, the label-preview guard is installed and the sequence editor is enabled (env and core's gate).
# Otherwise FEATURES_FAILED, exit 1.
ActiveRecord::Base.logger = nil
require Dir[OpenbenchTaskLayout::Engine.root.join('db/migrate/*_obt_enable_features.rb')].first

gates = {
  'user_groups_enabled' => -> { UserGroup.enabled? },
  'label_templates_enabled' => -> { LabelTemplate.enabled? },
  'forms_enabled' => -> { Form.forms_enabled? },
  'equipment_booking_enabled' => -> { Repository.equipment_booking_enabled? },
  'stock_management_enabled' => -> { RepositoryBase.stock_management_enabled? },
  'repository_row_connections_enabled' => -> { RepositoryBase.repository_row_connections_enabled? },
  'storage_locations_enabled' => -> { StorageLocation.storage_locations_enabled? },
  'versioned_attachments_enabled' => -> { VersionedAttachments.enabled? },
  'protocol_content_locking_enabled' => -> { Protocol.content_locking_enabled? }
}
ok = gates.keys.sort == ObtEnableFeatures::FLAGS.keys.sort
conn = ActiveRecord::Base.connection
raw = conn.select_value("SELECT \"values\"::text FROM settings WHERE type = 'ApplicationSettings'")
stored = raw ? JSON.parse(raw) : {}
stored = {} unless stored.is_a?(Hash)
gates.each do |key, gate|
  value = stored[key]
  state = if !stored.key?(key) then 'missing' elsif value == true then 'true' elsif value == false then 'explicit false' else 'invalid' end
  effective = gate.call ? true : false
  good = [true, false].include?(value) && effective == value
  ok &&= good
  puts "#{good ? 'ok  ' : 'FAIL'} #{key}: stored #{state}, effective #{effective}"
end
version = File.basename(Dir[OpenbenchTaskLayout::Engine.root.join('db/migrate/*_obt_enable_features.rb')].first).split('_').first
checks = {
  "migration #{version} recorded" => conn.select_value("SELECT 1 FROM schema_migrations WHERE version = #{conn.quote(version)}").present?,
  'label preview guard installed' => (LabelTemplatesPreviewService < OpenbenchTaskLayout::LabelPreview::Hook) ? true : false,
  'SCINOTE_OVE_ENABLED=true' => ENV['SCINOTE_OVE_ENABLED'] == 'true',
  'OpenVectorEditorService.enabled?' => (OpenVectorEditorService.enabled? rescue false) ? true : false
}
checks.each { |label, good| ok &&= good; puts "#{good ? 'ok  ' : 'FAIL'} #{label}" }
puts(ok ? 'FEATURES_OK' : 'FEATURES_FAILED')
exit(ok ? 0 : 1)
