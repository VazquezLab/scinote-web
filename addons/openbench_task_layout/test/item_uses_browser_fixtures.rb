# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic records for item_uses_browser_check.js. Run through .trial/bin/guards.sh with KEEP=1 (disposable copies only).
# Writes sign-in and ids to tmp/obt-uses-browser.json (mode 0600).
load File.expand_path('inventory_helpers.rb', __dir__)
INV = inventory
mate = User.create!(full_name: 'QA Colleague', initials: 'QC', email: "qa-mate-#{SecureRandom.hex(3)}@example.org", password: PASSWORD, confirmed_at: Time.current, current_team_id: TEAM.id)
UserAssignment.create!(assignable: TEAM, user: mate, user_role: UserRole.find_predefined_normal_user_role, assigned: :manually, assigned_by: U)
t = task; wait_for { UserAssignment.exists?(assignable: t, user: U) }
[PROJECT, EXPERIMENT, t].each do |x|
  UserAssignment.find_or_create_by!(assignable: x, user: mate, team: TEAM) { |a| a.user_role = UserRole.find_predefined_owner_role; a.assigned = :manually; a.assigned_by = U }
end
box = StorageLocation.create!(name: 'QA LN2 box', team: TEAM, created_by: U, container: true, metadata: { display_type: 'grid', dimensions: [10, 10] })
put = ->(row, *at) { StorageLocationRepositoryRow.create!(repository_row: row, storage_location: box, metadata: { position: at }, created_by: U) }
one = item(INV, 5, name: 'QA Lot one slot'); put.(one, 1, 3)
two = item(INV, 5, name: 'QA Lot two slots'); put.(two, 2, 1); put.(two, 2, 2)
tube = item(INV, 100, name: 'QA Buffer tube', unit: INV.ml); put.(tube, 3, 3)
back = item(INV, 8, name: 'QA Returned lot'); assign(t, back); consume!(t, back, 4); put.(back, 9, 1)
OpenbenchTaskLayout.with_note_writer { t.update!(description: '<p>First line</p><p>Second line</p>') }
File.write(Rails.root.join('tmp/obt-uses-browser.json'), { email: U.email, email2: mate.email, password: PASSWORD, task: t.id, box: box.id,
  one: one.id, two: two.id, tube: tube.id, back: back.id, repo: INV.repo.id }.to_json, perm: 0o600)
puts 'fixtures ready'
