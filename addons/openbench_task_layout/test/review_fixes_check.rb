# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Fixes from the 2026-12 whole-area reviews (bug-test plan v2, Tier 3) that no other check covers. Run only through .trial/bin/guards.sh.
load File.expand_path('inventory_helpers.rb', __dir__)

N = OpenbenchTaskLayout::NoteNotification
JOB = OpenbenchTaskLayout::DeliverNoteNotificationsJob

section '1. Over-long Notes tokens never reach a query' do
  t = task
  res = WEB.call(:post, "/obt/mentions/resolve?task_id=#{t.id}", { tags: [{ kind: 'user', id: 'zzzzzzzzzzzz' }, { kind: 'item', id: 'zzzzzzzzzzzz' }] })
  check 'mentions resolve with a token beyond bigint: answered, not a server error', res.code == '200', [res.code, res.body[0, 150]]
  res = WEB.call(:post, "/obt/images/resolve?task_id=#{t.id}", { tokens: ['zzzzzzzzzzzzzzzz'] })
  check 'images resolve with a token beyond bigint: answered, not a server error', res.code == '200', [res.code, res.body[0, 150]]
  check 'db_id refuses out-of-range and non-positive tokens', OpenbenchTaskLayout.db_id('zzzzzzzzzzzz').nil? && OpenbenchTaskLayout.db_id('0').nil? &&
                                                            OpenbenchTaskLayout.db_id(12_345.base62_encode) == 12_345
end

section '2. Mention notifications: escaped title, one failure does not block the others' do
  t = task
  t.update_columns(name: 'pH < 7 <b>bold</b>')
  a = member('QA Mentioned A'); b = member('QA Mentioned B')
  [a, b].each { |u| UserAssignment.find_or_create_by!(assignable: t, user: u) { |x| x.user_role = UserRole.find_predefined_normal_user_role; x.assigned_by = U } }
  ia = N.create!(my_module: t, generation: 1, recipient_id: a.id, status: 'pending', created_at: Time.current)
  ib = N.create!(my_module: t, generation: 1, recipient_id: b.id, status: 'pending', created_at: Time.current)
  failing = a.id
  GeneralNotification.singleton_class.prepend(Module.new do
    define_method(:send_notifications) do |params, **kw|
      raise Net::SMTPFatalError, '550 mailbox unavailable (injected)' if params[:user_id] == failing && !$obt_no_fail

      super(params, **kw)
    end
  end)
  raised = begin
    JOB.perform_now(t.id)
    nil
  rescue StandardError => e
    e
  end
  check 'the job reports the failure (so it is retried)', raised.is_a?(Net::SMTPFatalError), raised&.class
  check 'the other recipient is delivered', ib.reload.status == 'delivered', ib.status
  check 'the failed one stays pending', ia.reload.status == 'pending', ia.status
  $obt_no_fail = true
  JOB.perform_now(t.id)
  check 'the retry delivers it', ia.reload.status == 'delivered', ia.status
  title = Notification.where(recipient: b).order(:id).last&.params&.dig(:title).to_s
  check 'the task name is escaped in the title (shown as HTML)', title.include?('&lt;b&gt;bold&lt;/b&gt;') && !title.include?('<b>'), title
end

section '3. Scheduler: the start delay is never longer than one interval' do
  fake = Class.new do
    attr_reader :delays

    def initialize = @delays = []
    def in(delay) = @delays << Rufus::Scheduler.parse_duration(delay)
  end
  require 'rufus-scheduler'
  s = fake.new
  20.times { schedule_task(s, '1m') {} }
  check 'a 1-minute job starts within a minute (was up to 59 minutes)', s.delays.max < 60, s.delays.max
  s = fake.new
  20.times { schedule_task(s, '1h') {} }
  check 'an hourly job within an hour', s.delays.max < 3600, s.delays.max
end

section '4. A box without a grid holds an item once, also when two requests race (review finding S7)' do
  shelf_box = StorageLocation.create!(name: uniq('Shelf box'), team: TEAM, created_by: U, container: true, metadata: { display_type: 'no_grid' })
  inv = inventory; row = item(inv, 3)
  gate = Concurrent::CyclicBarrier.new(2)
  # both requests pass core's app-level "already in this box" check before either saves (the race the index must stop)
  StorageLocationRepositoryRow.prepend(Module.new do
    define_method(:unique_repository_row) do
      super()
      gate.wait(10) if repository_row_id == row.id && Thread.current[:obt_race]
    end
  end)
  results = pair(*Array.new(2) do
    lambda do
      Thread.current[:obt_race] = true
      r = StorageLocationRepositoryRow.new(repository_row: row, storage_location: shelf_box, metadata: {}, created_by: U)
      r.save ? :saved : r.errors.full_messages.join
    end
  end)
  kept = StorageLocationRepositoryRow.kept.where(storage_location_id: shelf_box.id, repository_row_id: row.id).count
  check 'one placement kept, the other refused with core\'s message', kept == 1 && results.count(:saved) == 1 &&
        results.any? { |x| x.is_a?(String) && x.include?(I18n.t('activerecord.errors.models.storage_location.not_uniq_repository_row')) }, [kept, results]
end

section '5. New placements: only active items the user may read; a read-only shared box stays read-only (S1, S3)' do
  grid = StorageLocation.create!(name: uniq('Grid box'), team: TEAM, created_by: U, container: true, metadata: { display_type: 'grid', dimensions: [5, 5] })
  inv = inventory
  gone = item(inv, 1); gone.archive!(U)
  url = "/storage_locations/#{grid.id}/storage_location_repository_rows"
  res = WEB.call(:post, url, { storage_location_id: grid.id, repository_row_id: gone.id, positions: [[1, 1]] })
  check 'an archived item is not placed (404), the box stays empty', res.code == '404' && StorageLocationRepositoryRow.kept.where(storage_location_id: grid.id).none?, [res.code, res.body[0, 120]]
  ok = item(inv, 1)
  res = WEB.call(:post, url, { storage_location_id: grid.id, repository_row_id: ok.id, positions: [[1, 2]] })
  check 'an active item is placed as before', res.code == '200' && StorageLocationRepositoryRow.kept.where(storage_location_id: grid.id, repository_row_id: ok.id).count == 1, [res.code, res.body[0, 120]]

  # a box shared read-only with another team: that team's member may not change its items
  other = Team.create!(name: uniq('Read-only team'), created_by: U)
  TeamSharedObject.create!(team: other, shared_object: grid, permission_level: :shared_read)
  reader = member('QA Box reader', role: UserRole.find_predefined_owner_role, team: other)
  reader_web = Client.new.sign_in(reader.email, PASSWORD)
  own = inventory(team: other); theirs = item(own, 1)
  res = reader_web.call(:post, url, { storage_location_id: grid.id, repository_row_id: theirs.id, positions: [[2, 2]] })
  check 'a read-only shared box: the other team cannot place items in it', res.code.to_i.between?(400, 404) && StorageLocationRepositoryRow.kept.where(storage_location_id: grid.id, repository_row_id: theirs.id).none?, [res.code, res.body[0, 120]]
  TeamSharedObject.where(team: other, shared_object: grid).update_all(permission_level: TeamSharedObject.permission_levels[:shared_write])
  res = reader_web.call(:post, url, { storage_location_id: grid.id, repository_row_id: theirs.id, positions: [[2, 3]] })
  check 'shared with write access: it can', res.code == '200', [res.code, res.body[0, 160]]
end

section '6. Inventory notices are shown in the app by default (low stock, in-use reminders)' do
  fresh = member('QA Notice default')
  settings = fresh.reload.notifications_settings
  check 'a new user: low stock / -80 shown in the app and mailed (owner 2026-12-28), reminders in the app only',
        settings.dig('repository_stock', 'in_app') == true && settings.dig('repository_stock', 'email') == true &&
        settings['repository_reminders'] == { 'email' => false, 'in_app' => true }, settings.slice('repository_stock', 'repository_reminders')
  OpenbenchTaskLayout::InventoryNotification.with(title: 'QA notice', message: 'QA in-use reminder').deliver(fresh)
  shown = Notification.where(recipient: fresh).order(:id).last
  check 'an in-use / inventory notice reaches the panel (not hidden)', shown && !shown.params[:hide_in_app] && fresh.notifications.in_app.exists?(shown.id),
        shown&.params&.slice(:hide_in_app)
  chose = member('QA Notice off')
  setting = UserSetting.find_by(user: chose, key: 'notifications_settings')
  setting.update!(value: setting.value.merge('repository_stock' => { 'email' => false, 'in_app' => false }))
  OpenbenchTaskLayout::InventoryNotification.with(title: 'QA notice', message: 'QA in-use reminder').deliver(chose)
  check 'a user who turned them off keeps that choice', Notification.where(recipient: chose).order(:id).last&.params&.dig(:hide_in_app) == true
end

section '7. Row links open the card; the item picker ranks best matches first (core)' do
  inv = inventory
  target = item(inv, 1, name: 'DMEM high glucose')
  item(inv, 1, name: 'DMEM/F-12'); item(inv, 1, name: 'High-Capacity cDNA RT Kit'); item(inv, 1, name: 'DMEM high glucose lot EX-1')
  res = WEB.call(:get, "/repositories/#{inv.repo.id}/repository_rows/#{target.id}", form: true)
  check 'a row URL redirects to the inventory with this item\'s card open', res.is_a?(Net::HTTPRedirection) &&
        res['location'].to_s.include?('landing_page=true') && res['location'].to_s.include?("row_id=#{target.id}"), [res.code, res['location']]
  names = ->(q) { json(WEB.call(:post, "/teams/#{TEAM.id}/repositories/rows_list", { query: q, repository_id: inv.repo.id }))['data'].to_a.map { |r| r[1] } }
  first = names.('DMEM high glucose')
  check 'the exact name first, then the names with all the words', first.first(2) == ['DMEM high glucose', 'DMEM high glucose lot EX-1'], first
  check 'the item ID finds exactly that item', names.(target.code) == ['DMEM high glucose'], names.(target.code)
end

section '8. Box import from a CSV fills a place without a grid (a blank position cell is no position; core)' do
  shelf = StorageLocation.create!(name: uniq('CSV shelf'), team: TEAM, created_by: U, container: true, metadata: { display_type: 'no_grid' })
  grid = StorageLocation.create!(name: uniq('CSV grid'), team: TEAM, created_by: U, container: true, metadata: { display_type: 'grid', dimensions: [2, 2] })
  inv = inventory; a = item(inv, 1); b = item(inv, 1)
  run = lambda do |box, body|
    file = Tempfile.new(['box', '.csv']); file.write(body); file.close
    StorageLocations::ImportService.new(box, File.open(file.path), U).import_items
  ensure
    file&.unlink
  end
  res = run.(shelf, "Box position,Item ID\n,#{a.code}\n\"\",#{b.code}\n")
  kept = StorageLocationRepositoryRow.kept.where(storage_location_id: shelf.id).pluck(:repository_row_id).sort
  check 'CSV with empty and "" positions places both items in the shelf', res[:status] == :ok && kept == [a.id, b.id].sort, [res, kept]
  bad = run.(grid, "Box position,Item ID\n,#{a.code}\n")
  check 'a grid box still refuses a row without a position', bad[:status] == :error && StorageLocationRepositoryRow.kept.where(storage_location_id: grid.id).none?, bad
  ok = run.(grid, "Box position,Item ID\nA1,#{a.code}\nB2,#{b.code}\n")
  check 'a grid box still takes positions from a CSV', ok[:status] == :ok && StorageLocationRepositoryRow.kept.where(storage_location_id: grid.id).count == 2, ok
end

finish!
