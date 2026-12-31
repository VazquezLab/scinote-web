# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Notes <-> protocol step links. Everything is rolled back:
#   .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/step_links_check.rb
$failures = 0
def check(name, ok, detail = nil)
  return puts("ok   #{name}") if ok

  $failures += 1
  puts "FAIL #{name} #{detail.inspect[0, 600]}"
end

A = OpenbenchTaskLayout::StepAnchor
u = User.find_by!(email: 'admin@example.org')

ActiveRecord::Base.transaction do
  task = MyModule.joins(:protocols).find(3)
  source = task.protocol
  step = source.steps.create!(name: 'Link me', position: source.steps.count, user: u, completed: false)
  other = Protocol.create!(name: 'obt link target', team: task.team, protocol_type: :in_repository_draft, added_by: u)
  stamps = [step.reload.updated_at, source.reload.updated_at]

  uid = A.uid_for(step)
  check 'minting is stable', A.uid_for(step) == uid && uid.match?(/\A[0-9a-zA-Z]{12}\z/), uid
  check 'minting never touches step or protocol', [step.reload.updated_at, source.reload.updated_at] == stamps

  copy = step.duplicate(other, u)
  check 'a copy elsewhere keeps the uid', A.where(step_id: copy.id).pick(:uid) == uid
  again = step.duplicate(other, u)
  check 'a second copy beside it gets none yet', A.where(step_id: again.id).empty? && A.uid_for(again) != uid
  copy.destroy!
  check 'the anchor goes with its step', A.where(step_id: copy.id).empty?
  third = step.duplicate(other, u)
  check 'after the first copy is gone the uid can follow again', A.where(step_id: third.id).pick(:uid) == uid

  fresh = source.steps.create!(name: 'No anchor yet', position: source.steps.count, user: u, completed: false)
  twin = fresh.duplicate(other, u)
  check 'duplicate mints on the source and copies', A.where(step_id: [fresh.id, twin.id]).pluck(:uid).uniq.size == 1 && A.where(step_id: [fresh.id, twin.id]).count == 2

  html = "<p><a href=\"#obt-step-aaa\">top</a></p><h2>Setup</h2><p><a href=\"#obt-step-bbb\">x</a></p><ul><li><p><a href=\"#obt-step-aaa\">y</a></p></li></ul>" \
         '<h3>Run &amp; read</h3><p><a href="#obt-step-aaa">z</a> <a href="https://example.org/#obt-step-ccc">no</a></p>'
  links = OpenbenchTaskLayout::StepLinks.backlinks(html)
  check 'backlinks by heading', links['aaa'] == ['', 'Setup', 'Run & read'] && links['bbb'] == ['Setup'] && !links.key?('ccc'), links
  raise ActiveRecord::Rollback
end
app = ActionDispatch::Integration::Session.new(Rails.application)
app.host! 'localhost'
app.get '/obt/tasks/3/step_links'
check 'signed out is refused', [302, 401, 403].include?(app.response.status), app.response.status
puts "#{$failures} failures"
# exit! like the other integration-session checks: a plain exit after the session trips the runner's executor (ExecutionContext nil)
$stdout.flush
exit!($failures.zero? ? 0 : 1)
