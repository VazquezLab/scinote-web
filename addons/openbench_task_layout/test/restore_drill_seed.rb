# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Restore drill (bug-test plan v2, Tier 2), on a rehearsal root only: synthetic records whose bytes a restore must bring back identically -
# a task with a Notes document and a version (random Yjs bytes), a pasted Notes image (TinyMceAsset, saved), a Result file, an inventory
# item with stock in a box slot, in-use clock state - then prints a fingerprint of them. Run it again with OBT_DRILL=verify on the
# restored root: the same fingerprint must come out.
#   SCINOTE_ROOT=<root> <root>/current/deploy/bin/scinote-run.sh exec bin/rails runner "$(cat this file)"
ActiveRecord::Base.logger = nil
$stdout.sync = true
PREFIX = 'OBT QA Restore drill'
md5 = ->(bytes) { Digest::MD5.hexdigest(bytes.to_s) }

if ENV['OBT_DRILL'] != 'verify' && !Project.exists?(name: PREFIX)
  admin = User.joins(:user_assignments).where(user_assignments: { assignable_type: 'Team', user_role_id: UserRole.find_predefined_owner_role.id }).order(:id).first
  team = admin.teams.first
  project = Project.create!(name: PREFIX, team: team, created_by: admin, visibility: :hidden)
  exp = Experiment.create!(name: PREFIX, project: project, created_by: admin, last_modified_by: admin)
  task = MyModule.create!(name: PREFIX, experiment: exp, created_by: admin, last_modified_by: admin, x: 0, y: 0, description: '<p>restore drill note</p>')
  OpenbenchTaskLayout::NoteDoc.create!(my_module_id: task.id, ydoc: SecureRandom.random_bytes(2048), generation: 3, room_id: SecureRandom.hex(8),
                                       seed_digest: SecureRandom.hex(32), load_token: SecureRandom.hex(16))
  OpenbenchTaskLayout::NoteVersion.create!(my_module_id: task.id, kind: 'checkpoint', content: '<p>version one</p>', generation: 2, ydoc: SecureRandom.random_bytes(1024))
  png = Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
  img = TinyMceAsset.create!(estimated_size: png.bytesize, team: team, object: task, saved: true)
  img.image.attach(io: StringIO.new(png), filename: 'drill.png', content_type: 'image/png')
  result = task.results.create!(name: PREFIX, user: admin, last_modified_by: admin)
  asset = result.assets.create!(created_by: admin, last_modified_by: admin, team: team)
  asset.file.attach(io: StringIO.new("drill,file\n1,2\n" * 50), filename: 'drill.csv', content_type: 'text/csv')
  repo = Repository.create!(name: PREFIX, team: team, created_by: admin)
  col = RepositoryColumn.create!(repository: repo, name: 'Stock', data_type: 'RepositoryStockValue', created_by: admin, metadata: { decimals: '0' })
  unit = RepositoryStockUnitItem.create!(repository_column: col, data: 'vial', created_by: admin, last_modified_by: admin)
  row = RepositoryRow.create!(repository: repo, name: "#{PREFIX} lot", created_by: admin, last_modified_by: admin)
  RepositoryStockValue.create!(amount: 7, repository_stock_unit_item: unit, created_by: admin, last_modified_by: admin, repository_cell_attributes: { repository_row: row, repository_column: col })
  box = StorageLocation.create!(name: "#{PREFIX} box", team: team, created_by: admin, container: true, metadata: { display_type: 'grid', dimensions: [10, 10] })
  StorageLocationRepositoryRow.create!(repository_row: row, storage_location: box, created_by: admin, metadata: { position: [1, 1] })
  OpenbenchTaskLayout::ItemMonitoring.upsert({ item_id: row.id, monitored: true, in_use_since_seen: Date.new(2026, 12, 20), in_use_confirmed_on: Date.new(2026, 12, 20),
                                               in_use_unanswered: 1, in_use_history: [{ 'on' => '2026-12-20', 'what' => 'marked in use', 'by' => 'drill' }] }, unique_by: :item_id)
  puts 'seeded'
end

task = MyModule.joins(experiment: :project).find_by!(projects: { name: PREFIX })
row = RepositoryRow.find_by!(name: "#{PREFIX} lot")
doc = OpenbenchTaskLayout::NoteDoc.find_by!(my_module_id: task.id)
ver = OpenbenchTaskLayout::NoteVersion.find_by!(my_module_id: task.id)
img = TinyMceAsset.find_by!(object_type: 'MyModule', object_id: task.id)
file = task.results.first.assets.first.file
mon = OpenbenchTaskLayout::ItemMonitoring.find_by!(item_id: row.id)
print_parts = {
  note_doc: [md5.(doc.ydoc), doc.generation, doc.room_id].join(':'),
  note_version: [md5.(ver.ydoc), ver.content, ver.generation].join(':'),
  notes_image: [img.saved, md5.(img.image.download), img.image.blob.checksum].join(':'),
  result_file: [md5.(file.download), file.blob.checksum, file.blob.byte_size].join(':'),
  stock: [row.repository_stock_value.amount.to_s, row.repository_stock_value.repository_stock_unit_item.data].join(' '),
  box_slot: StorageLocationRepositoryRow.where(repository_row_id: row.id).pluck(:metadata).inspect,
  in_use: [mon.in_use_since_seen, mon.in_use_unanswered, mon.in_use_history.to_json].join(':'),
}
print_parts.each { |k, v| puts "#{k}: #{v}" }
puts "FINGERPRINT #{md5.(print_parts.to_a.inspect)}"
exit!(0)
