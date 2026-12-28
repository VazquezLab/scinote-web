# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# "In use" with the weekly "still using?" (in_use.rb). Run only through .trial/bin/guards.sh (disposable database). Marks go through the
# running copy (OBT_BASE, real today); the daily check runs in this process with a fixed "today". Any failed assertion => exit 1.
load File.expand_path('inventory_helpers.rb', __dir__)

IU = OpenbenchTaskLayout::InUse
SENT = []
OpenbenchTaskLayout::InventoryNotification.singleton_class.prepend(Module.new do
  def to_users(users, title:, message:)
    SENT << { to: users.compact.map(&:full_name), title: title, message: message }
    super
  end
end)

def person_col(inv, name) = list_column(inv, name)

def in_use_inventory
  inv = inventory
  [inv, RepositoryColumn.create!(repository: inv.repo, name: 'In use since', data_type: 'RepositoryDateValue', created_by: U),
   person_col(inv, 'In use by'), person_col(inv, 'Owner')]
end


def act(client, row, body) = client.call(:post, "/obt/items/#{row.id}/in_use", body.to_json.then { |j| JSON.parse(j) })
def card(row) = json(WEB.call(:get, "/obt/items/#{row.id}/in_use"))
# Finished as the card sends it: the mark date and stock revision it showed (loaded now, unless an older card is given)
def finish(client, row, shown = nil) = (c = shown || json(client.call(:get, "/obt/items/#{row.id}/in_use"))) && act(client, row, { act: 'finished', since: c['since'], stock_revision: c['stock_revision'] })
def owner(row, col) = IU.person(RepositoryRow.find(row.id), col)
def run_on(day) = (IU.fixed_today = day) && IU.run
def sent_to(title_part, about = nil) = SENT.select { |s| s[:title].include?(title_part) && (about.nil? || s[:title].include?(about)) }.flat_map { |s| s[:to] }
def about(name) = SENT.select { |s| s[:title].include?(name) }

mate = member('QA Mate')
MATE = Client.new.sign_in(mate.email, PASSWORD)
MATE_NAME = OpenbenchTaskLayout::ItemOwner.label(mate)
MATE_EMAIL = mate.email
boss = member('QA Lab Manager')
ENV['OBT_LAB_MANAGER_EMAIL'] = boss.email
D = OpenbenchTaskLayout::Minus80.today

section '1. Card, mark, Owner switch' do
  plain = inventory; prow = item(plain, 3)
  check 'no "In use since" column: no In use on the card', card(prow).nil? || card(prow) == {}, card(prow)
  inv, since, by, own = in_use_inventory
  row = item(inv, 5, name: 'QA FBS bottle')
  OpenbenchTaskLayout::ItemOwner.assign!(row, U)
  c = card(row)
  check 'card: not in use, Owner shown, it is you', c['on'] == false && c['owner'] == U.full_name && c['owner_is_you'] == true && c['stock'] == '5 vial', c
  res = act(MATE, row, { act: 'mark', take_owner: false })
  check 'mark: in use since today, by the person', res.code == '200' && IU.since(RepositoryRow.find(row.id)) == Date.parse(json(res).dig('card', 'since')) &&
                                                   owner(row, by) == mate.full_name, res.body[0, 300]
  check 'mark without the tick keeps the Owner', owner(row, own) == U.full_name
  check 'mark logged in the item activity', Activity.where(type_of: Activity.type_ofs[:edit_item_field_inventory], subject: RepositoryRow.find(row.id)).count >= 2
  res = act(MATE, row, { act: 'mark' })
  check 'marking again is refused, says since when', refused?(res, 422) && json(res)['obt_message'].include?('already in use'), [res.code, res.body[0, 200]]
  row2 = item(inv, 2, name: 'QA second bottle'); OpenbenchTaskLayout::ItemOwner.assign!(row2, U)
  act(MATE, row2, { act: 'mark', take_owner: true })
  check 'mark with "Make me the Owner": Owner switched', owner(row2, own) == mate.full_name
  check 'answer carries the table row', json(act(MATE, row2, { act: 'still_using' }))['row'].is_a?(Hash)
end

section '2. Finished' do
  inv, since, by, own = in_use_inventory
  row = item(inv, 5, name: 'QA finish bottle')
  act(WEB, row, { act: 'mark' })
  res = finish(WEB, row)
  check 'finished: stock 5 -> 4, said in the answer', res.code == '200' && amount(row) == 4 && json(res)['message'].include?('4 vial'), res.body[0, 300]
  check 'finished: both columns cleared', IU.since(RepositoryRow.find(row.id)).nil? && owner(row, by).nil?
  check 'ledger comment says it was finished', RepositoryLedgerRecord.where(repository_stock_value_id: value(row).id).order(:id).last&.comment.to_s.start_with?('Finished; was in use since')
  res = finish(WEB, row)
  check 'finished twice (second tab): refused as outdated, stock unchanged', refused?(res, 409) && amount(row) == 4, [res.code, res.body[0, 200]]
  half = item(inv, 0.5, name: 'QA half bottle'); act(WEB, half, { act: 'mark' }); finish(WEB, half)
  check 'less than 1 left: stock goes to 0, never below', amount(half).zero?
  none = item(inv, nil, name: 'QA untracked'); act(WEB, none, { act: 'mark' }); res = finish(WEB, none)
  check 'no stock: only the mark is cleared, and said so', res.code == '200' && json(res)['message'].include?('not tracked') && IU.since(RepositoryRow.find(none.id)).nil?
  empty = item(inv, 0, name: 'QA empty'); act(WEB, empty, { act: 'mark' }); res = finish(WEB, empty)
  check 'stock 0: unchanged, mark cleared', res.code == '200' && amount(empty).zero? && json(res)['message'].include?('already 0')
  late = item(inv, nil, name: 'QA stock added later'); act(WEB, late, { act: 'mark' }); stale_card = card(late)
  RepositoryStockValue.create!(amount: 10, repository_stock_unit_item: inv.vial, created_by: U, last_modified_by: U,
                               repository_cell_attributes: { repository_row: RepositoryRow.find(late.id), repository_column: inv.col })
  res = finish(WEB, late, stale_card)
  check 'Finished from a card loaded before the item had stock: refused, stock untouched', refused?(res, 409) && amount(late) == 10, [res.code, amount(late)]
  res = act(WEB, late, { act: 'finished', since: stale_card['since'] })
  check 'Finished without a stock revision once there is stock: refused', refused?(res, 409) && amount(late) == 10, [res.code, amount(late)]
  res = act(WEB, item(inventory, 1), { act: 'mark' })
  check 'inventory without the column: refused', refused?(res, 422) && json(res)['obt_message'].include?('no "In use since"'), [res.code, res.body[0, 200]]
end

section '3. Weekly reminder, escalation, Still using' do
  inv, since, by, own = in_use_inventory
  row = item(inv, 3, name: 'QA weekly bottle')
  OpenbenchTaskLayout::ItemOwner.assign!(row, mate)
  act(WEB, row, { act: 'mark' }) # marked by admin; Owner is the mate
  SENT.clear
  run_on(D + 6)
  check 'day 6: nothing', about('QA weekly bottle').empty?, SENT
  run_on(D + 7)
  check 'day 7: the Owner (only) is asked', sent_to('Are you still using', 'QA weekly bottle') == [mate.full_name] && about('QA weekly bottle').size == 1 && about('QA weekly bottle').first[:message].include?("row_id=#{row.id}"), about('QA weekly bottle')
  SENT.clear; run_on(D + 8)
  check 'day 8: nothing', about('QA weekly bottle').empty?
  run_on(D + 14)
  check 'day 14: asked again, no lab manager yet', sent_to('Are you still using', 'QA weekly bottle') == [mate.full_name] && sent_to('no answer', 'QA weekly bottle').empty?, about('QA weekly bottle')
  SENT.clear; run_on(D + 21)
  check 'day 21 (two weeks unanswered): Owner asked and lab manager copied', sent_to('Are you still using', 'QA weekly bottle') == [mate.full_name] && sent_to('no answer for 2 weeks', 'QA weekly bottle') == [boss.full_name], about('QA weekly bottle')
  SENT.clear; run_on(D + 28)
  check 'day 28: still copied, 3 weeks', sent_to('no answer for 3 weeks', 'QA weekly bottle') == [boss.full_name], about('QA weekly bottle')
  IU.fixed_today = D + 29
  IU.confirm!(RepositoryRow.find(row.id), mate)
  SENT.clear; run_on(D + 35)
  check 'Still using restarts the week and the count', about('QA weekly bottle').empty?, about('QA weekly bottle')
  run_on(D + 36)
  check 'a week after Still using: asked, not escalated', sent_to('Are you still using', 'QA weekly bottle') == [mate.full_name] && sent_to('no answer', 'QA weekly bottle').empty?, about('QA weekly bottle')
  IU.confirm!(RepositoryRow.find(row.id), mate); IU.fixed_today = D + 43; IU.confirm!(RepositoryRow.find(row.id), mate)
  SENT.clear; run_on(D + 49)
  check 'answering every week is fine: no reminder', about('QA weekly bottle').empty?, about('QA weekly bottle')
end

section '4. Recipients, manual edits, archived' do
  inv, since, by, own = in_use_inventory
  a = item(inv, 1, name: 'QA no owner'); act(MATE, a, { act: 'mark' })
  b = item(inv, 1, name: 'QA nobody'); RepositoryCell.create_with_value!(b, since, D.iso8601, U)
  c = item(inv, 1, name: 'QA boss owned'); OpenbenchTaskLayout::ItemOwner.assign!(c, boss); act(WEB, c, { act: 'mark' })
  SENT.clear; run_on(D + 7)
  check 'no Owner: the person who marked it is asked', sent_to('QA no owner').include?(mate.full_name), SENT
  check 'neither Owner nor In use by: the lab manager is asked', sent_to('QA nobody').include?(boss.full_name), SENT
  [run_on(D + 14), run_on(D + 21)]
  check 'Owner is the lab manager: no duplicate copy', SENT.count { |s| s[:title].include?('QA boss owned') && s[:title].include?('no answer') }.zero?
  m = item(inv, 1, name: 'QA moved date'); act(WEB, m, { act: 'mark' })
  run_on(D + 7)
  RepositoryCell.find_by(repository_row_id: m.id, repository_column_id: since.id).value.update_data!((D + 10).iso8601, U)
  SENT.clear; run_on(D + 14)
  check 'date changed by hand: the week counts from the new date', sent_to('QA moved date').empty?
  run_on(D + 17)
  check '... and asks a week after it', !sent_to('QA moved date').empty?
  RepositoryCell.find_by(repository_row_id: m.id, repository_column_id: since.id).destroy!
  run_on(D + 18)
  check 'mark cleared by hand: its clock goes too', OpenbenchTaskLayout::ItemMonitoring.find_by(item_id: m.id)&.in_use_since_seen.nil?
  arch = in_use_inventory; z = item(arch[0], 1, name: 'QA archived inv'); RepositoryCell.create_with_value!(z, arch[1], D.iso8601, U)
  Repository.find(arch[0].repo.id).update_columns(archived: true)
  SENT.clear; run_on(D + 30)
  check 'archived inventory: never asked', sent_to('QA archived inv').empty?
  check 'manual edits of these columns wait for the check', [since, by, own].all? { |col| OpenbenchTaskLayout::StockGuards.gated_cell?(col) }
  monitored = item(inv, 4, name: 'QA monitored off'); OpenbenchTaskLayout::Monitoring.set!(monitored, false, U)
  act(WEB, monitored, { act: 'mark' }); run_on(D + 7)
  check 'the clock never resets the Monitor stock switch', OpenbenchTaskLayout::ItemMonitoring.find_by(item_id: monitored.id).monitored == false
end

section '5. Permissions, archived, nobody to tell, same names, crash' do
  inv, since, by, own = in_use_inventory
  viewer = User.create!(full_name: uniq('QA Viewer'), initials: 'QV', email: "qa-v-#{SecureRandom.hex(4)}@example.org", password: PASSWORD,
                        confirmed_at: Time.current, current_team_id: TEAM.id)
  UserAssignment.create!(assignable: TEAM, user: viewer, user_role: UserRole.find_predefined_viewer_role, assigned_by: U)
  repo = Repository.create!(name: uniq('Private inv'), team: TEAM, created_by: U)
  vcol = RepositoryColumn.create!(repository: repo, name: 'In use since', data_type: 'RepositoryDateValue', created_by: U)
  UserAssignment.create!(assignable: repo, user: viewer, user_role: UserRole.find_predefined_viewer_role, assigned_by: U)
  vrow = RepositoryRow.create!(repository: repo, name: 'QA viewer item', created_by: U, last_modified_by: U)
  vweb = Client.new.sign_in(viewer.email, PASSWORD)
  res = act(vweb, vrow, { act: 'mark' })
  check 'a read-only member may not mark', res.code == '403' && IU.since(vrow, vcol).nil?, [res.code, res.body[0, 100]]
  check 'their card has no buttons', json(vweb.call(:get, "/obt/items/#{vrow.id}/in_use"))['editable'] == false

  arch = item(inv, 2, name: 'QA archived item'); RepositoryRow.find(arch.id).update_columns(archived: true)
  res = act(WEB, arch, { act: 'mark' })
  check 'archived item: refused with a message', refused?(res, 422) && json(res)['obt_message'].include?('archived'), [res.code, res.body[0, 200]]

  saved_email = ENV.delete('OBT_LAB_MANAGER_EMAIL')
  lonely = item(inv, 1, name: 'QA lonely'); RepositoryCell.create_with_value!(lonely, since, D.iso8601, U)
  SENT.clear; run_on(D + 7)
  clock = OpenbenchTaskLayout::ItemMonitoring.find_by(item_id: lonely.id)
  check 'nobody to tell: nothing counted, tried again tomorrow', about('QA lonely').empty? && clock.in_use_unanswered.zero? && clock.in_use_notice_on.nil?, clock&.attributes
  ENV['OBT_LAB_MANAGER_EMAIL'] = saved_email

  twin_a = member('QA Twin'); twin_b = User.create!(full_name: twin_a.full_name, initials: 'QT', email: "qa-t-#{SecureRandom.hex(4)}@example.org", password: PASSWORD,
                                                    confirmed_at: Time.current, current_team_id: TEAM.id)
  UserAssignment.create!(assignable: TEAM, user: twin_b, user_role: UserRole.find_predefined_normal_user_role, assigned_by: U)
  twin = item(inv, 1, name: 'QA twin owned'); OpenbenchTaskLayout::ItemOwner.assign!(twin, twin_a); act(MATE, twin, { act: 'mark' })
  SENT.clear; run_on(D + 7)
  check 'two members with the Owner name: falls back to who marked it', sent_to('QA twin owned') == [mate.full_name], about('QA twin owned')

  boom = item(inv, 1, name: 'QA crash'); OpenbenchTaskLayout::ItemOwner.assign!(boom, mate); act(WEB, boom, { act: 'mark' })
  $obt_boom = true
  OpenbenchTaskLayout::InventoryNotification.singleton_class.prepend(Module.new do
    def to_users(users, title:, message:)
      raise 'mail down' if $obt_boom && title.include?('QA crash')

      super
    end
  end)
  run_on(D + 7)
  clock = OpenbenchTaskLayout::ItemMonitoring.find_by(item_id: boom.id)
  check 'a crash while notifying rolls back: nothing counted', clock.in_use_unanswered.zero? && clock.in_use_notice_on.nil?, clock&.attributes
  $obt_boom = false
  run_on(D + 7)
  check '... and the next run sends it', OpenbenchTaskLayout::ItemMonitoring.find_by(item_id: boom.id).in_use_unanswered == 1
end

section '6. Old cards, duplicates, history' do
  inv, since, by, own = in_use_inventory
  row = item(inv, 5, name: 'QA old card bottle')
  act(WEB, row, { act: 'mark' })
  old = card(row)
  RepositoryCell.find_by(repository_row_id: row.id, repository_column_id: since.id).value.update_data!((D - 3).iso8601, U) # re-marked elsewhere
  res = act(WEB, row, { act: 'finished', since: old['since'], stock_revision: old['stock_revision'] })
  check 'Finished from a card that showed an older mark: refused, stock unchanged', refused?(res, 409) && amount(row) == 5, [res.code, res.body[0, 200]]
  fresh = card(row)
  web_stock(stock_url(inv, row), inv, 7) # someone edits the stock after the card was loaded
  res = act(WEB, row, { act: 'finished', since: fresh['since'], stock_revision: fresh['stock_revision'] })
  check 'Finished after the stock changed elsewhere: refused as outdated, stock stays 7', refused?(res, 409) && amount(row) == 7, [res.code, amount(row), res.body[0, 200]]
  res = act(WEB, row, { act: 'still_using', since: '2000-01-01' })
  check 'Still using from an old card: refused', refused?(res, 409), [res.code]
  hist = OpenbenchTaskLayout::ItemMonitoring.find_by(item_id: row.id).in_use_history
  check 'history keeps the mark', hist.any? { |h| h['what'] == 'marked in use' && h['by'] == U.full_name }, hist

  src = item(inv, 2, name: 'QA open source'); act(MATE, src, { act: 'mark' })
  MATE.call(:post, "/repositories/#{inv.repo.id}/copy_records", { selected_rows: [src.id] })
  copy = RepositoryRow.where(repository_id: inv.repo.id, name: 'QA open source (1)').last
  check 'a duplicate of an open bottle is not open', copy && IU.since(copy).nil? && IU.person(copy, by).nil?, copy && [IU.since(copy), IU.person(copy, by)]
  check '... and the original still is', IU.since(RepositoryRow.find(src.id)) == D
  b2 = item(inv, 3, name: 'QA history bottle'); act(WEB, b2, { act: 'mark' }); c = card(b2)
  act(WEB, b2, { act: 'still_using', since: c['since'] }); c = card(b2)
  act(WEB, b2, { act: 'finished', since: c['since'], stock_revision: c['stock_revision'] })
  whats = card(b2)['history'].map { |h| h['what'] }
  check 'card history: marked, still using, finished', whats.first(2) == ['marked in use', 'still using'] && whats.last.start_with?('finished (Stock is now 2'), whats
end

IU.fixed_today = nil

section '7. Take over (owner 2026-12-28)' do
  inv, since, by, own = in_use_inventory
  row = item(inv, 4, name: 'QA DPBS bottle')
  OpenbenchTaskLayout::ItemOwner.assign!(row, U)
  act(MATE, row, { act: 'mark', take_owner: false })   # the mate opened it; U (admin) takes it over
  c = card(row)
  check 'the card offers take over to someone else (not the holder)', c['by'] == MATE_NAME && c['by_is_you'] == false, c.slice('by', 'by_is_you')
  before_since = c['since']
  SENT.clear
  res = act(WEB, row, { act: 'take_over', since: c['since'], by: 'someone else', take_owner: false })
  check 'an outdated card (holder changed) is refused', refused?(res, 409) && owner(row, by) == MATE_NAME, [res.code, res.body[0, 160]]
  res = act(WEB, row, { act: 'take_over', since: c['since'], by: c['by'], take_owner: true })
  after = json(res)['card'] || {}
  check 'take over: In use by is now me, In use since unchanged', res.code == '200' && owner(row, by) == U.full_name && after['since'] == before_since, [res.code, res.body[0, 200]]
  check 'Make me the Owner applied', owner(row, own) == U.full_name
  check 'the clock restarts with my confirmation', after['confirmed_by'] == U.full_name
  check 'history says taken over from the mate', (after['history'] || []).any? { |h| h['what'] == "taken over from #{MATE_NAME}" }
  # sent by the web process: wait for the delivered notifications (job worker)
  took = -> { ActiveRecord::Base.uncached { Notification.where("params->>'title' LIKE ?", '%took over QA DPBS bottle%').map { |n| n.recipient&.email } } }
  wait_for(60) { took.call.any? }
  sleep 2
  check 'the previous holder is told (once), not me', took.call == [MATE_EMAIL], took.call
  reminders = NotificationExtends::NOTIFICATIONS_GROUPS[:repository][:repository_reminders] || []
  check 'it is a reminder: its own group, in the app only by default', reminders.include?(OpenbenchTaskLayout::InventoryReminderNotification.subtype) &&
        Extends::DEFAULT_USER_NOTIFICATION_SETTINGS[:repository_reminders] == { email: false, in_app: true }
  res = act(WEB, row, { act: 'take_over', since: after['since'], by: U.full_name })
  check 'taking over my own bottle is refused', refused?(res, 422), res.code
end

section '8. "Open bottles" saved filter (owner 2026-12-28)' do
  inv, since, by, own = in_use_inventory
  IU.ensure_open_filter!(inv.repo); IU.ensure_open_filter!(inv.repo)
  filters = RepositoryTableFilter.where(repository: inv.repo, name: 'Open bottles')
  el = filters.first&.repository_table_filter_elements&.first
  check 'one shared filter per inventory (idempotent)', filters.count == 1, filters.count
  check 'In use since on or after 2000-01-01 (= marked in use)', el && el.repository_column_id == since.id && el.operator == 'greater_than_or_equal_to' && el.parameters['date'] == '2000-01-01', el&.attributes
  check 'default_columns is a list (the filter UI reads it as one)', filters.first.default_columns == []
  plain = inventory; IU.ensure_open_filter!(plain.repo)
  check 'no "In use since" column: no filter', RepositoryTableFilter.where(repository: plain.repo).none?
end

finish!
