# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic records for item_mentions_browser_check.js. Run through .trial/bin/guards.sh with KEEP=1 (disposable copies only).
# Writes sign-in and ids to tmp/obt-mentions-browser.json (mode 0600).
load File.expand_path('inventory_helpers.rb', __dir__)
INV = inventory
tok = ->(row) { "[#item~rep_item~#{row.id.base62_encode}]" }
para = ->(row) { "<p>Thawed #{tok.(row)} today</p>" }
filler = '<p>filler line</p>' * 40
a, b, many = Array.new(3) { |i| item(INV, 5, name: "QA Browser vial #{%w(A B Many)[i]}") }
t = task; wait_for { UserAssignment.exists?(assignable: t, user: U) }
OpenbenchTaskLayout.with_note_writer { t.update!(description: "#{filler}#{para.(a)}") }
text = lambda do |owner, kind, html, name|
  x = owner.public_send("#{kind}_texts").create!(text: html, name: name)
  owner.public_send("#{kind}_orderable_elements").create!(position: owner.public_send("#{kind}_orderable_elements").count, orderable: x)
  x
end
steps = Array.new(3) { |i| t.protocol.steps.create!(name: "QA Step #{i}", position: i, completed: false, user: U, last_modified_by: U) }
first = text.(steps[2], 'step', filler + para.(a), 'first'); second = text.(steps[2], 'step', filler + para.(a), 'second')
old = text.(steps[1], 'step', para.(a), 'archived'); old.archive!(U)
dead = text.(steps[1], 'step', para.(a), 'deleted'); dead.destroy!
results = Array.new(25) { |i| t.results.create!(name: format('QA Result %02d', i), user: U, last_modified_by: U) }
far = [results.first, results.last].map { |r| text.(r, 'result', filler + para.(a), 'far') }
# In a task of their own: core asks the server about every text of an open page, which would slow every other step of the check.
crowd = task.protocol.steps.create!(name: 'QA Crowded step', position: 0, completed: false, user: U, last_modified_by: U)
205.times { |i| crowd.step_texts.create!(text: para.(many), name: "n#{i}") } # shown on the card only, not laid out in the step
other = task; wait_for { UserAssignment.exists?(assignable: other, user: U) }; assign(other, a); consume!(other, a, 1)
OpenbenchTaskLayout.with_note_writer { other.update!(description: para.(b)) }
second_person = User.create!(full_name: 'QA Second Typist', initials: 'QA', email: "qa-second-#{SecureRandom.hex(3)}@example.org", password: PASSWORD,
                             confirmed_at: Time.current, current_team_id: TEAM.id)
UserAssignment.create!(assignable: TEAM, user: second_person, user_role: UserRole.find_predefined_normal_user_role, assigned: :manually, assigned_by: U)
[PROJECT, EXPERIMENT, other].each do |x|
  UserAssignment.find_or_create_by!(assignable: x, user: second_person, team: TEAM) { |y| y.user_role = UserRole.find_predefined_owner_role; y.assigned = :manually; y.assigned_by = U }
end
other_team = Team.create!(name: 'QA other team', created_by: U)
UserAssignment.find_or_create_by!(assignable: other_team, user: U) { |y| y.user_role = UserRole.find_predefined_owner_role; y.assigned = :manually; y.assigned_by = U }
File.write(Rails.root.join('tmp/obt-mentions-browser.json'), { email: U.email, name: U.full_name, email2: second_person.email, name2: second_person.full_name, password: PASSWORD, task: t.id, other: other.id, repo: INV.repo.id, team: TEAM.id, otherTeam: other_team.id,
  a: a.id, b: b.id, many: many.id, a62: a.id.base62_encode, first: first.id, second: second.id, old: old.id, far: far.map(&:id) }.to_json, perm: 0o600)
puts 'fixtures ready'
