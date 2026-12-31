# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The mail-in (holding) box timer (holding_box.rb; plan .trial/plans/holding-box/plan-v3.md): reminders on days 1, 3, 5, 6, 7 to the
# placer and the Owner (in the app and by e-mail), one daily summary to the lab manager from day 8, each sent once (claims), clocks
# from real placements (assign, move, unassign, bulk unassign, replace in place, box import, archive, box deleted), lab calendar, no
# writes to inventory data. Placements go through SciNote's own requests to the running app; time travel by run(today:). Deliveries
# are captured with ActiveJob's test adapter in this process (the running app's jobs are not involved).
# Run only through .trial/bin/guards.sh.
load File.expand_path('inventory_helpers.rb', __dir__)
require 'caxlsx'

HB = OpenbenchTaskLayout::HoldingBox
NOTE = OpenbenchTaskLayout::HoldingNotice
SLRR = StorageLocationRepositoryRow
ActiveJob::Base.queue_adapter = :test
ENV['WEB_SERVER_URL'] = 'https://scinote.example.org'

def jobs = ActiveJob::Base.queue_adapter.enqueued_jobs
def clear_jobs! = jobs.clear
def summaries = jobs.select { |j| j[:job].to_s == 'ActionMailer::MailDeliveryJob' && j[:args][0..1] == ['OpenbenchTaskLayout::HoldingBoxMailer', 'overdue_summary'] }
def email_jobs(user) = jobs.count { |j| j[:job].to_s.include?('Noticed') && j[:args].to_s.include?("User/#{user.id}") }
# Noticed checks "e-mail on?" when the job runs: run this user's e-mail jobs and count the mails actually delivered
def delivered_to(user)
  ActionMailer::Base.delivery_method = :test
  ActionMailer::Base.deliveries.clear
  jobs.select { |j| j[:job].to_s.include?('Noticed') && j[:args].to_s.include?("User/#{user.id}") }
      .each { |j| j[:job].perform_now(*ActiveJob::Arguments.deserialize(j[:args])) }
  ActionMailer::Base.deliveries.count { |m| Array(m.to) == [user.email] }
end
def reminders(user, row) = Notification.where(recipient: user, type: 'OpenbenchTaskLayout::HoldingBoxNotification').to_a.select { |n| n.params[:title].to_s.include?(row.name) }
def holding_box(name = uniq('Mail-in box')) = StorageLocation.create!(name: name, team: TEAM, created_by: U, container: true, metadata: { display_type: 'no_grid' })
def base(box) = "/storage_locations/#{box.id}/storage_location_repository_rows"
def place(box, row, client: WEB) = json(client.call(:post, base(box), { storage_location_id: box.id, repository_row_id: row.id, positions: [] })).then { SLRR.kept.where(storage_location_id: box.id, repository_row_id: row.id).order(:id).last }
def day0(placement) = HB.start_date(placement)
def use!(box) = ENV['OBT_HOLDING_BOX'] = box.code
def run_on(placement, n) = HB.run(today: day0(placement) + n)

INV = inventory
OWNER_COL = list_column(INV, 'Owner')

section '1. Configuration' do
  ENV.delete('OBT_HOLDING_BOX')
  check 'no OBT_HOLDING_BOX: not configured, nothing sent', HB.run[:status] == :not_configured && HB.status == :not_configured
  ENV['OBT_HOLDING_BOX'] = 'SL999999999'
  check 'a code that matches no box: not found', HB.run[:status] == :not_found
  audit = OpenbenchTaskLayout::Reports::Audit.new(TEAM).sections.find { |s| s[:title].start_with?('Mail-in box') }
  check 'the weekly check says the code is wrong (information, no notice points)', audit && audit[:rows].flatten.join.include?('matches no box') &&
        OpenbenchTaskLayout::Reports::Audit.new(TEAM).points == OpenbenchTaskLayout::Reports::Audit.new(TEAM).send(:cold)[:rows].size + OpenbenchTaskLayout::Reports::Audit.new(TEAM).send(:boxes)[:rows].size
  check 'new users get the group in the app and by e-mail', Extends::DEFAULT_USER_NOTIFICATION_SETTINGS[:repository_holding_box] == { email: true, in_app: true }
  check 'the admin (existing user) was switched on by the migration', U.reload.notifications_settings['repository_holding_box'] == { 'email' => true, 'in_app' => true }, U.notifications_settings['repository_holding_box']
end

BOX = holding_box
use!(BOX)

section '2. Reminders on days 1, 3, 5, 6, 7 to the placer, in the app and by e-mail; each once' do
  row = item(INV, 1); clear_jobs!
  pl = place(BOX, row)
  check 'placed through the box request, by the admin', pl&.created_by_id == U.id, pl&.attributes
  sent = (0..7).map do |n|
    clear_jobs!
    before = reminders(U, row).size
    run_on(pl, n)
    [n, reminders(U, row).size - before, email_jobs(U)]
  end
  check 'day 0 nothing; days 1, 3, 5, 6, 7 one reminder and one e-mail; days 2 and 4 nothing',
        sent.map { |n, r, e| [n, r, e] } == [[0, 0, 0], [1, 1, 1], [2, 0, 0], [3, 1, 1], [4, 0, 0], [5, 1, 1], [6, 1, 1], [7, 1, 1]], sent
  n = reminders(U, row).size; clear_jobs!
  run_on(pl, 7); run_on(pl, 7)
  check 'a second and third run the same day send nothing more', reminders(U, row).size == n && email_jobs(U).zero?
  text = reminders(U, row).last.params[:message].to_s
  check 'the day-7 text says discard today, with a link to the item', text.include?('discard it today') && text.include?("row_id=#{row.id}"), text
  check 'reminders are shown in the app for the admin', reminders(U, row).none? { |r| r.params[:hide_in_app] }
end

section '3. Missed days: only the latest due reminder, never an older one' do
  row = item(INV, 1); pl = place(BOX, row); clear_jobs!
  run_on(pl, 4)
  r = reminders(U, row)
  check 'first run on day 4: the day-3 reminder once, showing the real age 4', r.size == 1 && r.first.params[:title].to_s.include?('day 4') &&
        NOTE.where(placement_id: pl.id, milestone: 3).count == 1, r.map { |x| x.params[:title] }
  run_on(pl, 4)
  run_on(pl, 3) # an earlier date after a later reminder: never walks back
  check 'no repeat, no walking back', reminders(U, row).size == 1
  run_on(pl, 6)
  check 'day 6 after day 4 (day 5 missed): only the day-6 reminder', reminders(U, row).size == 2 && NOTE.where(placement_id: pl.id, milestone: 5).none?
end

section '4. Recipients: placer and Owner, de-duplicated; departed placer; nobody -> lab manager' do
  mate = member('Holding Mate')
  row = item(INV, 1)
  OpenbenchTaskLayout::ItemOwner.person!(row, OWNER_COL, mate, replace: true)
  pl = place(BOX, row); clear_jobs!
  run_on(pl, 1)
  check 'placer and Owner both get the reminder', reminders(U, row).size == 1 && reminders(mate, row).size == 1 && email_jobs(mate) == 1
  row2 = item(INV, 1)
  OpenbenchTaskLayout::ItemOwner.person!(row2, OWNER_COL, U, replace: true)
  pl2 = place(BOX, row2); run_on(pl2, 1)
  check 'one person who is placer and Owner gets one reminder', reminders(U, row2).size == 1
  leaver = member('Holding Leaver'); leaver_web = Client.new.sign_in(leaver.email, PASSWORD)
  row3 = item(INV, 1)
  OpenbenchTaskLayout::ItemOwner.person!(row3, OWNER_COL, mate, replace: true)
  pl3 = place(BOX, row3, client: leaver_web)
  UserAssignment.where(assignable: TEAM, user: leaver).destroy_all
  run_on(pl3, 1)
  check 'a placer who left the team gets nothing; the Owner still does', reminders(leaver, row3).empty? && reminders(mate, row3).size == 1
  boss = member('Holding Manager')
  ENV['OBT_LAB_MANAGER_EMAIL'] = boss.email
  row4 = item(INV, 1); pl4 = place(BOX, row4)
  pl4.update_columns(created_by_id: nil)
  run_on(pl4, 1)
  check 'no placer and no Owner: the lab manager account gets it', reminders(boss, row4).size == 1
end

section '5. From day 8: one summary a day to the lab manager, built when it is sent' do
  ENV['OBT_LAB_MANAGER_EMAIL'] = 'Lab.Manager@example.org'
  row = item(INV, 1, name: uniq('Plasmid <b>bold</b>')); pl = place(BOX, row); clear_jobs!
  before = reminders(U, row).size
  run_on(pl, 8)
  check 'day 8: one summary, no reminder', summaries.size == 1 && reminders(U, row).size == before, [summaries.size, reminders(U, row).size]
  run_on(pl, 8)
  check 'a rerun on day 8: no second summary', summaries.size == 1
  run_on(pl, 9)
  check 'day 9: one more', summaries.size == 2
  args = summaries.last[:args][3]['args']
  check 'addressed to the manager (normalised), with the day and the box', args[0] == 'lab.manager@example.org' && args[1] == (day0(pl) + 9).iso8601 && args[2] == BOX.id, args
  mail = OpenbenchTaskLayout::HoldingBoxMailer.overdue_summary(*args).message
  body = mail.body.to_s
  check 'exact subject', mail.subject == 'Holding box: confirm that this is banked and discard immediately after', mail.subject
  check 'lists the item with an absolute link, the name escaped', body.include?("https://scinote.example.org/repositories/#{row.repository_id}") &&
        body.include?('&lt;b&gt;bold&lt;/b&gt;') && !body.include?('<b>bold</b>'), body[0, 400]
  ENV.delete('OBT_LAB_MANAGER_EMAIL'); clear_jobs!
  run_on(pl, 10)
  audit = OpenbenchTaskLayout::Reports::Audit.new(TEAM)
  sec = audit.sections.find { |s| s[:title].start_with?('Mail-in box') }
  check 'no manager address: no summary, and the weekly check lists the item and says so', summaries.empty? &&
        sec[:rows].flatten.join.include?('OBT_LAB_MANAGER_EMAIL is not set') == (HB.overdue(BOX, HB.zone.today).any?) && NOTE.where(kind: 'digest', sent_on: day0(pl) + 10).none?
  ENV['OBT_LAB_MANAGER_EMAIL'] = 'lab.manager@example.org'
  pl.discard
  gone = OpenbenchTaskLayout::HoldingBoxMailer.overdue_summary('lab.manager@example.org', (day0(pl) + 9).iso8601, BOX.id).message
  check 'taken out before the mail job runs: that item is not in the mail', !gone.body.to_s.include?(row.name.gsub('<', '&lt;').gsub('>', '&gt;'))
end

section '6. Placement lifecycle' do
  clear_jobs!
  r1 = item(INV, 1); p1 = place(BOX, r1)
  WEB.call(:delete, "#{base(BOX)}/#{p1.id}", { repository_row_id: r1.id })
  run_on(p1, 1)
  check 'unassigned (single): no reminder', SLRR.with_discarded.find(p1.id).discarded? && reminders(U, r1).empty?
  r2 = item(INV, 1); p2 = place(BOX, r2)
  WEB.call(:post, "/storage_locations/#{BOX.id}/unassign_rows", { ids: [p2.id] })
  run_on(p2, 1)
  check 'unassigned (bulk): no reminder', SLRR.with_discarded.find(p2.id).discarded? && reminders(U, r2).empty?
  other = holding_box(uniq('Other shelf'))
  r3 = item(INV, 1); p3 = place(BOX, r3)
  WEB.call(:post, "#{base(other)}/#{p3.id}/move", { repository_row_id: r3.id, positions: [] })
  moved = SLRR.kept.find_by(repository_row_id: r3.id, storage_location_id: other.id)
  run_on(p3, 1)
  check 'moved out: no reminder', moved && reminders(U, r3).empty?
  WEB.call(:post, "#{base(BOX)}/#{moved.id}/move", { repository_row_id: r3.id, positions: [] })
  back = SLRR.kept.find_by(repository_row_id: r3.id, storage_location_id: BOX.id)
  back.update_columns(created_at: back.created_at + 3.days)
  run_on(p3, 3)
  check 'moved back in: a new clock (3 days later it is day 0, nothing)', back && reminders(U, r3).empty?
  run_on(back, 1)
  check '... and day 1 of the new clock reminds', reminders(U, r3).size == 1
  r4 = item(INV, 1); r5 = item(INV, 1); p4 = place(BOX, r4)
  res = WEB.call(:patch, "#{base(BOX)}/#{p4.id}", { repository_row_id: r5.id })
  clock = OpenbenchTaskLayout::HoldingClock.find_by(placement_id: p4.id)
  check 'item replaced in place: its own clock from that day', res.code == '200' && clock&.repository_row_id == r5.id && clock.started_on == HB.zone.today, [res.code, res.body[0, 200], clock&.attributes]
  r6 = item(INV, 1); p6 = place(BOX, r6)
  r6.update_columns(archived: true)
  run_on(p6, 1)
  check 'archived item: silent', reminders(U, r6).empty?
  r6.update_columns(archived: false)
  run_on(p6, 3)
  check 'restored: resumes at its original age (day 3)', reminders(U, r6).size == 1 && reminders(U, r6).first.params[:title].to_s.include?('day 3')
  r7 = item(INV, 1)
  file = Tempfile.new(['box', '.xlsx']); file.close
  Axlsx::Package.new.tap { |pk| pk.workbook.add_worksheet { |s| s.add_row(['Box position', 'Item ID']); s.add_row([nil, r7.code]) } }.serialize(file.path)
  imported = StorageLocations::ImportService.new(BOX, File.open(file.path), U).import_items
  p7 = SLRR.kept.find_by(storage_location_id: BOX.id, repository_row_id: r7.id)
  run_on(p7, 1)
  check 'placed by box import: counted like any placement', imported[:status] == :ok && reminders(U, r7).size == 1, imported
  r8 = item(INV, 1); p8 = place(BOX, r8); place(other, r8)
  run_on(p8, 1)
  check 'an item also on another shelf: one reminder (only its placement in the box counts)', reminders(U, r8).size == 1
  foreign_team = Team.create!(name: uniq('Other lab'), created_by: U)
  foreign = inventory(team: foreign_team)
  r9 = item(foreign, 1); p9 = SLRR.create!(repository_row: r9, storage_location: BOX, created_by: U)
  run_on(p9, 1)
  check "another team's item in the box: not this lab's, no reminder", reminders(U, r9).empty?
  file&.unlink
end

section '7. Lab calendar (America/New_York)' do
  r1 = item(INV, 1); p1 = place(BOX, r1)
  p1.update_columns(created_at: Time.utc(2027, 1, 10, 4, 59)) # 23:59 on Jan 9 in New York
  check 'placed one minute before local midnight: day 0 is the local date', HB.start_date(p1) == Date.new(2027, 1, 9)
  p1.update_columns(created_at: Time.utc(2027, 3, 14, 7, 30)) # 03:30 EDT, the morning clocks spring forward
  check 'DST spring forward: the local date', HB.start_date(p1) == Date.new(2027, 3, 14)
  p1.update_columns(created_at: Time.utc(2027, 11, 7, 5, 30)) # 01:30 EDT/EST ambiguity morning
  check 'DST fall back: the local date', HB.start_date(p1) == Date.new(2027, 11, 7)
  check 'runs use the same zone as the -80 C check', HB.zone == OpenbenchTaskLayout::Minus80.zone
end

section '8. Two workers at once: one summary, one reminder each' do
  ENV['OBT_LAB_MANAGER_EMAIL'] = 'lab.manager@example.org'
  box = holding_box; use!(box)
  late = (1..3).map { item(INV, 1).then { |r| place(box, r) } }
  fresh = item(INV, 1); pf = place(box, fresh)
  day = day0(late.first) + 12
  late.each { |p| p.update_columns(created_at: p.created_at - 12.days + 0.days) }
  pf.update_columns(created_at: (day - 1).in_time_zone(HB.zone).noon)
  clear_jobs!
  pair(-> { HB.run(today: day) }, -> { HB.run(today: day) })
  check 'exactly one complete summary for the day', summaries.size == 1 && NOTE.where(kind: 'digest', sent_on: day).count == 1, summaries.size
  check 'the day-1 item: one reminder, not two', reminders(U, fresh).size == 1
  use!(BOX)
end

section '9. A failed enqueue writes no claim; the next run sends' do
  ENV['OBT_LAB_MANAGER_EMAIL'] = 'lab.manager@example.org'
  row = item(INV, 1); pl = place(BOX, row); clear_jobs!
  day = day0(pl) + 20
  mailer = OpenbenchTaskLayout::HoldingBoxMailer
  mailer.define_singleton_method(:overdue_summary) { |*| raise 'queue down' } # mailer actions are instance methods: this shadows the class-level call
  begin
    HB.run(today: day)
  rescue StandardError
    nil
  end
  mailer.singleton_class.send(:remove_method, :overdue_summary)
  check 'the claim was rolled back with the failed enqueue', NOTE.where(kind: 'digest', sent_on: day).none?
  HB.run(today: day)
  check 'the next run sends it', summaries.size == 1 && NOTE.where(kind: 'digest', sent_on: day).count == 1
end

section '10. Preferences' do
  quiet = member('Holding Quiet')
  setting = quiet.user_settings.find_by!(key: 'notifications_settings')
  setting.update!(value: setting.value.merge('repository_holding_box' => { 'email' => false, 'in_app' => true }))
  row = item(INV, 1)
  OpenbenchTaskLayout::ItemOwner.person!(row, OWNER_COL, quiet, replace: true)
  pl = place(BOX, row); clear_jobs!
  run_on(pl, 1)
  check 'e-mail switched off: in the app only (no mail delivered)', reminders(quiet, row).size == 1 && delivered_to(quiet).zero?
  loud = member('Holding Loud')
  row2 = item(INV, 1)
  OpenbenchTaskLayout::ItemOwner.person!(row2, OWNER_COL, loud, replace: true)
  pl2 = place(BOX, row2); clear_jobs!
  run_on(pl2, 1)
  check 'control: e-mail on (default for a new user): one mail delivered', delivered_to(loud) == 1
  fresh = member('Holding Fresh')
  check 'a new user has the group on in the app and by e-mail', fresh.reload.notifications_settings['repository_holding_box'].to_h.values_at('email', 'in_app') == [true, true],
        fresh.notifications_settings['repository_holding_box']
end

section '11. Reads only: no stock, status or placement change; scheduled in the worker' do
  row = item(INV, 3); pl = place(BOX, row)
  before = [amount(row), SLRR.kept.where(repository_row_id: row.id).count, row.reload.updated_at]
  (1..10).each { |n| run_on(pl, n) }
  check 'stock, placements and the item untouched', [amount(row), SLRR.kept.where(repository_row_id: row.id).count, row.reload.updated_at] == before
  engine = File.read(File.expand_path('../lib/openbench_task_layout/engine.rb', __dir__))
  check 'registered with the scheduler-enabled worker (06:00 lab time)', engine.match?(/\[(?:[^\[\]]*,)?\s*OpenbenchTaskLayout::HoldingBox(?=,|\])[^\[\]]*\]\.each \{ \|job\| job\.schedule\(Rufus::Scheduler\.singleton\) \}/) &&
        HB.method(:schedule).source_location
end

section '12. Negative control: without the claim, two runs would both send' do
  ENV['OBT_LAB_MANAGER_EMAIL'] = 'lab.manager@example.org'
  row = item(INV, 1); pl = place(BOX, row); clear_jobs!
  day = day0(pl) + 30
  HB.singleton_class.send(:alias_method, :obt_real_claim, :claim)
  HB.define_singleton_method(:claim) { |_key, **_attrs, &blk| blk.call; true }
  HB.run(today: day); HB.run(today: day)
  doubled = summaries.size
  HB.singleton_class.send(:alias_method, :claim, :obt_real_claim)
  check 'with claims disabled the same day gets two summaries (so section 5 and 8 really test the claim)', doubled == 2, doubled
end

finish!
