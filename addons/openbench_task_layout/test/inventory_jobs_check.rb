# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# "Monitor stock", the low-stock alert, the -80 C check, recall report and weekly check. .trial/bin/guards.sh <this file>
require_relative 'inventory_helpers'
require 'csv'
Use = OpenbenchTaskLayout::ItemUse
Mon = OpenbenchTaskLayout::ItemMonitoring
M80 = OpenbenchTaskLayout::Minus80
def b62(row) = row.id.base62_encode
def record(tsk, row, **extra) = WEB.call(:post, "/obt/tasks/#{tsk.id}/uses", { uuid: SecureRandom.uuid, item: b62(row), amount: '1', outside: 1 }.merge(extra))
def switch(row, on, client: WEB) = client.call(:patch, "/obt/items/#{row.id}/monitoring", { monitored: on })
# a threshold that should alert: monitoring is off by default (owner 2026-12-28), so the item is switched on as a person would
def threshold!(row, number) = value(row).update_columns(low_stock_threshold: number) && OpenbenchTaskLayout::Monitoring.set!(row, true, U)
def open_task(exp = EXPERIMENT)
  t = task(exp)
  UserAssignment.find_or_create_by!(assignable: t, user: U, team: TEAM) { |a| a.user_role = UserRole.find_predefined_owner_role; a.assigned = :manually; a.assigned_by = U }
  t
end
# alerts sent from the running app are jobs of the worker; count what reached the owner
def alerts(row) = Notification.where(recipient: U, type: 'LowStockNotification').count { |n| (n.params[:repository_row_id] || n.params['repository_row_id']) == row.id }
def settled(row, wanted)
  wait_for(15) { alerts(row) >= wanted }
  sleep 1.5
  alerts(row)
end
def notices(row) = Notification.where(recipient: U, type: 'OpenbenchTaskLayout::InventoryNotification').to_a.count { |n| n.params[:title].to_s.match?(/(?<![\w-])#{Regexp.escape(row.name)}(?![\w-])/) }   # whole name: "QA Item x-5" must not match "...x-51"
def drain = wait_for(20) { Delayed::Job.where(failed_at: nil).none? }
def result(tsk) = tsk.results.create!(name: uniq('Result'), user: U, last_modified_by: U)
def result_text(res, text)
  t = res.result_texts.create!(text: text)
  res.result_orderable_elements.create!(position: 0, orderable: t)
  t
end
INV = inventory

section 'Alert: once per crossing' do
  t = open_task; row = item(INV, 10); threshold!(row, 5); assign(t, row)
  web_consume(consume_url(t, INV, row), 4); check 'above: none', settled(row, 0).zero?
  web_consume(consume_url(t, INV, row), 5); check 'Consume to the threshold: one', settled(row, 1) == 1, alerts(row)
  web_consume(consume_url(t, INV, row), 6); check 'still low: no more', settled(row, 1) == 1, alerts(row)
  web_stock(stock_url(INV, row), INV, 9, low_stock_threshold: 5); record(t, row, amount: '5', outside: 5)
  check 'up and down again through a recorded use: a second', settled(row, 2) == 2, alerts(row)
  zero = item(INV, 6); threshold!(zero, 2); record(t, zero, amount: '6', outside: 6); check 'straight to 0: one', settled(zero, 1) == 1, alerts(zero)
  rest = item(INV, 6); threshold!(rest, 2); assign(t, rest); rest_consume(t, rest, 5, rev(rest)); check 'REST: one', settled(rest, 1) == 1, alerts(rest)
  man = item(INV, 6); threshold!(man, 2); web_stock(stock_url(INV, man), INV, 1, low_stock_threshold: 2); check 'manual edit: one', settled(man, 1) == 1, alerts(man)
  none = item(INV, 6); record(t, none, amount: '6', outside: 6); check 'no threshold: none', settled(none, 0).zero?
  low = item(INV, 1); check 'new item that starts low: none', value(low).tap { |v| v.update_columns(low_stock_threshold: 5) } && settled(low, 0).zero?
  back = item(INV, 6); threshold!(back, 5)
  ActiveRecord::Base.transaction { value(back).update!(amount: 1); raise ActiveRecord::Rollback }
  check 'rolled back: none', settled(back, 0).zero?
  ActiveRecord::Base.transaction { v = value(back); v.update!(amount: 1); v.update!(amount: 9); v.update!(amount: 1) }
  check 'twice in one transaction: one', settled(back, 1) == 1, alerts(back)
  one = item(INV, 6); two = item(INV, 6); [one, two].each { |x| threshold!(x, 5) }
  ActiveRecord::Base.transaction { a = value(one); b = value(two); a.update!(amount: 1); b.update!(amount: 1); a.update!(amount: 9); a.update!(amount: 1) }
  check 'A, B, A in one transaction: one each', [settled(one, 1), settled(two, 1)] == [1, 1], [alerts(one), alerts(two)]
  sp = item(INV, 6); threshold!(sp, 5)
  ActiveRecord::Base.transaction { v = value(sp); v.update!(amount: 5.5); ActiveRecord::Base.transaction(requires_new: true) { v.update!(amount: 1); raise ActiveRecord::Rollback } }
  check 'savepoint taken back: none', settled(sp, 0).zero?
  value(sp).update!(amount: 1); check 'and the next real one counts', settled(sp, 1) == 1, alerts(sp)
  two = item(INV, 9); threshold!(two, 5)
  ActiveRecord::Base.transaction { v = value(two); v.update!(amount: 6); ActiveRecord::Base.transaction(requires_new: true) { v.update!(amount: 4); v.update!(amount: 7); raise ActiveRecord::Rollback } }
  check 'savepoint with low and not low taken back: none', settled(two, 0).zero?, alerts(two)
  late = item(INV, 6); threshold!(late, 5); real = OpenbenchTaskLayout::Monitoring.method(:alert)
  OpenbenchTaskLayout::Monitoring.define_singleton_method(:alert) { |id| Thread.new { ActiveRecord::Base.connection_pool.with_connection { RepositoryStockValue.where(id: id).update_all(amount: 50) } }.join; real.call(id) }
  value(late).update!(amount: 1); OpenbenchTaskLayout::Monitoring.define_singleton_method(:alert, real)
  check 'refilled right after the commit: still one alert', settled(late, 1) == 1, alerts(late)
  bad = item(INV, 6); threshold!(bad, 5); original = LowStockNotification.method(:send_notifications)
  LowStockNotification.define_singleton_method(:send_notifications) { |*| raise 'mail server down' }
  saved = begin; value(bad).update!(amount: 1); true; rescue StandardError; false; end
  LowStockNotification.define_singleton_method(:send_notifications, original)
  check 'a failing alert never breaks the save', saved && amount(bad) == 1.0
end

section 'Monitor switch' do
  t = open_task; row = item(INV, 10); threshold!(row, 9)
  card = -> { json(WEB.call(:get, "/obt/items/#{row.id}/where_used"))['monitoring'] }
  plain_row = item(INV, 10); plain_card = json(WEB.call(:get, "/obt/items/#{plain_row.id}/where_used"))['monitoring']
  check 'off by default (owner 2026-12-28)', plain_card == { 'on' => false, 'at' => nil, 'by' => nil }, plain_card
  check 'off by default: the amount is optional', record(t, plain_row, amount: '', outside: 0).code == '200'
  check 'switched on (threshold set): an amount is required', card.call['on'] == true && refused?(record(t, row, amount: '', outside: 0), 422)
  res = switch(row, false)
  check 'off, with who and when', res.code == '200' && card.call.values_at('on', 'by') == [false, U.full_name] && card.call['at'], res.body[0, 200]
  form = json(WEB.call(:get, "/obt/tasks/#{t.id}/uses/form?item=#{b62(row)}"))
  check 'off: form says optional', form['amount_required'] == false && form['stock'] == true, form
  check 'off, blank amount: use listed, same stock', record(t, row, amount: '', outside: 0).code == '200' && amount(row) == 10.0 && Use.where(item_id: row.id).count == 1
  bare = item(INV, 0); switch(bare, true); check 'nothing left, on: refused', refused?(record(t, bare, amount: '', outside: 0), 422)
  switch(bare, false); check 'nothing left, off: a use without amount is listed, one with an amount refused', record(t, bare, amount: '', outside: 0).code == '200' && refused?(record(t, bare, amount: '1', outside: 1), 422) && amount(bare) == 0.0
  check 'off, with amount: stock drops, no alert', record(t, row, amount: '5', outside: 5).code == '200' && amount(row) == 5.0 && settled(row, 0).zero?, alerts(row)
  switch(row, true); check 'on again', card.call['on'] == true
  plain = item(INV, nil); check 'no stock: nothing to switch', refused?(switch(plain, false), 422) && json(WEB.call(:get, "/obt/items/#{plain.id}/where_used"))['monitoring'].nil?
  far = inventory(team: Team.create!(name: uniq('Far'), created_by: U)); foreign = item(far, 5); UserAssignment.where(assignable: far.repo.team, user: U).delete_all
  check 'another team', switch(foreign, false).code == '404' && Mon.where(item_id: foreign.id).none?
  check 'not a yes or no', WEB.call(:patch, "/obt/items/#{row.id}/monitoring", { monitored: 'x' }).code == '422'
end

def lots(type = 'RepositoryListValue', hold: true)
  inv = inventory
  date = RepositoryColumn.create!(repository: inv.repo, name: 'Move_By', data_type: 'RepositoryDateValue', created_by: U)
  status = RepositoryColumn.create!(repository: inv.repo, name: 'Status', data_type: type, created_by: U)
  words = %w(Available Closed) + (hold ? %w(Hold) : [])
  options = words.index_with { |w| type == 'RepositoryListValue' ? RepositoryListItem.create!(repository_column: status, data: w, created_by: U, last_modified_by: U) : RepositoryStatusItem.create!(repository_column: status, status: w, icon: '🧊', created_by: U, last_modified_by: U) }
  [inv, date, status, options]
end
def move_by!(row, column, day) 
  RepositoryCell.where(repository_row_id: row.id, repository_column_id: column.id).destroy_all
  RepositoryDateValue.create!(data: day, created_by: U, last_modified_by: U, repository_cell_attributes: { repository_row: row, repository_column: column }) if day
end
def status!(row, column, option) = RepositoryCell.create_with_value!(row, column, option.id, U)
def says(row) = OpenbenchTaskLayout::ItemUses.status(RepositoryRow.find(row.id))
def shelf(name, parent = nil, container: true) = StorageLocation.create!(name: name, team: TEAM, created_by: U, container: container, parent: parent, metadata: container ? { display_type: 'grid', dimensions: [10, 10] } : {})
# slot n of a 10x10 box, row by row (positions must lie inside the grid)
def put(row, bx, n) = StorageLocationRepositoryRow.create!(repository_row: row, storage_location: bx, metadata: { position: [((n - 1) / 10) + 1, ((n - 1) % 10) + 1] }, created_by: U)

section 'Cells at -80 C' do
  freezer = shelf("Freezer \u221280 A", container: false); cold = shelf('Box in the freezer', freezer); cold2 = shelf('Rack -80 B box'); warm = shelf('LN2 box')
  today = M80.today; n = 0
  inv, date, status, opt = lots
  lot = lambda { |day, place = cold, word = 'Available', qty = 3| r = item(inv, qty); move_by!(r, date, day); status!(r, status, opt[word]) if word; put(r, place, n += 1) if place; r }
  past = lot.(today - 1); on_day = lot.(today); later = lot.(today + 1); missing = lot.(nil); held = lot.(today - 3, cold2, 'Hold'); closed = lot.(today - 1, cold, 'Closed'); n = 0
  # the empty lot is boxed, then emptied by hand (stock is descriptive: placing it raised the stock, a hand edit sets it back)
  outside = lot.(today - 1, warm); empty = lot.(today - 1, cold2, 'Available', 0); put(empty, cold2, 9); value(empty).update_columns(amount: 0); gone = lot.(today - 1, nil); put(gone, cold2, 8); gone.archive!(U); blank = lot.(today - 1, nil, nil); put(blank, cold2, 7)
  inform = OpenbenchTaskLayout::InventoryNotification; told = inform.method(:to_owners)
  inform.define_singleton_method(:to_owners) { |*a, **k| told.call(*a, **k); raise 'worker stopped' }
  M80.run; inform.define_singleton_method(:to_owners, told); drain
  check 'stopped in the middle: nothing saved, nobody told', says(past) == 'Available' && notices(past).zero? && Mon.where(item_id: past.id).none?
  M80.run; drain
  check 'past, missing and blank status: Hold', [past, missing, blank].all? { |r| says(r) == 'Hold' }, [past, missing, blank].map { |r| says(r) }
  check 'the day itself, later, Closed, LN2, empty, archived: untouched', [on_day, later, outside, empty, gone].all? { |r| says(r) == 'Available' } && says(closed) == 'Closed'
  sent = [past, missing, blank, held, on_day, later, closed, outside, empty, gone].map { |r| notices(r) }
  check 'one notice each, also for a lot already on Hold', sent == [1, 1, 1, 1, 0, 0, 0, 0, 0, 0], sent
  M80.run; Array.new(2) { Thread.new { ActiveRecord::Base.connection_pool.with_connection { M80.run } } }.each(&:join); drain
  check 'again, and two at once: no second notice', [past, missing, held].map { |r| notices(r) } == [1, 1, 1]
  StorageLocationRepositoryRow.where(repository_row_id: past.id).first.discard; put(past, cold2, 6); M80.run; drain
  check 'moved to another -80 freezer: still the same notice', notices(past) == 1
  move_by!(past, date, today + 2); M80.run; move_by!(past, date, today - 2); M80.run; drain; check 'new date, overdue again: a new notice', notices(past) == 2, notices(past)
  move_by!(missing, date, today + 2); M80.run; move_by!(missing, date, nil); M80.run; drain; check 'missing, set, missing again: a new notice', notices(missing) == 2, notices(missing)
  StorageLocationRepositoryRow.where(repository_row_id: held.id).first.discard; M80.run; check 'moved out: notice cleared', Mon.find_by(item_id: held.id).move_notice.nil?
  move = lot.(today - 1, nil); at = put(move, cold2, 10); ready = Queue.new; go = Queue.new
  mover = Thread.new { ActiveRecord::Base.connection_pool.with_connection { ActiveRecord::Base.transaction { at.discard; ready << 1; go.pop } } }
  ready.pop; job = Thread.new { ActiveRecord::Base.connection_pool.with_connection { M80.hold!(move.id) } }; sleep 1; waited = job.alive?; go << 1; [mover, job].each(&:join); drain
  check 'taken out while the job looks at it: the job waits and leaves it alone', waited && says(move) == 'Available' && notices(move).zero?
  # every request that fills, changes or empties Status or Move_By waits for the gate the job holds, and has the last word
  cell_of = ->(r, col) { RepositoryCell.find_by(repository_row_id: r.id, repository_column_id: col.id) }
  web = ->(r, col, v) { WEB.call(:post, "/repositories/#{inv.repo.id}/repository_rows/#{r.id}/repository_cells/#{col.id}", { value: v }) }
  rest = ->(verb, r, col, v) { API.call(verb, "#{item_path(inv, r)}/cells#{"/#{cell_of.(r, col).id}" unless verb == :post}", verb == :delete ? {} : { data: { type: 'inventory_cells', attributes: { column_id: col.id, value: v } }.merge(verb == :patch ? { id: cell_of.(r, col).id.to_s } : {}) }) }
  day = (today + 5).iso8601; filled = Array.new(2) { lot.(nil, nil) }; shut = Array.new(2) { lot.(today - 1, nil) }; emptied = Array.new(2) { lot.(today - 1, nil) }
  edits = [-> { web.(filled[0], date, day) }, -> { rest.(:post, filled[1], date, day) }, -> { web.(shut[0], status, opt['Closed'].id) }, -> { rest.(:patch, shut[1], status, opt['Closed'].id) },
           -> { web.(emptied[0], status, '') }, -> { rest.(:delete, emptied[1], status, nil) }]
  early = nil; running = nil
  OpenbenchTaskLayout::StockGate.transaction { running = edits.map { |edit| Thread.new { edit.call } }; early = running.map { |t| t.join(0.7) && t.value.code } }
  codes = running.map { |t| t.value.code }
  check 'edits of Status and Move_By wait for the job', early.none?, early
  check 'and are then saved', codes.all? { |c| c.start_with?('2') } && shut.all? { |r| says(r) == 'Closed' } && emptied.all? { |r| says(r).blank? } && filled.all? { |r| cell_of.(r, date)&.value&.data.to_s.start_with?(day) }, codes
  (filled + shut).each_with_index { |r, k| put(r, warm, 90 + k) && StorageLocationRepositoryRow.where(repository_row_id: r.id).update_all(storage_location_id: cold2.id) }
  crate = shelf('Moving box', freezer); inside = lot.(today - 1, nil); put(inside, crate, 1); trip = nil
  OpenbenchTaskLayout::StockGate.transaction { trip = Thread.new { WEB.call(:post, "/storage_locations/#{crate.id}/move", { destination_storage_location_id: 'root_storage_location' }) }; early = trip.join(1.5) }
  check 'moving a whole box waits for the job too', early.nil? && trip.value.code == '200' && crate.reload.parent.nil?, trip.value.code; M80.run; check 'and its lot stays as it is', says(inside) == 'Available'
  trip = nil
  OpenbenchTaskLayout::StockGate.transaction { trip = Thread.new { WEB.call(:post, "/storage_locations/#{crate.id}/move", { destination_storage_location_id: 'root_storage_location' }) }; sleep 1.5; crate.update!(parent: freezer) }
  check 'moved elsewhere during the wait: the move still counts', trip.value.code == '200' && crate.reload.parent.nil?, crate.parent&.name
  M80.run; drain; check 'filled in time or closed: no Hold, no notice', (filled + shut).all? { |r| says(r) != 'Hold' && notices(r).zero? }
  switch(past, false); M80.run; check 'the switch is not touched', Mon.find_by(item_id: past.id).monitored == false
  inv, date, status, opt = lots('RepositoryStatusValue'); icon = lot.(today - 1, nil); put(icon, cold, 20 - 10); inv, date, status, opt = lots('RepositoryListValue', hold: false); nohold = lot.(today - 1, nil); put(nohold, cold2, 5)
  M80.run; drain
  check 'status column', says(icon) == 'Hold' && notices(icon) == 1; check 'no Hold option: notice only', says(nohold) == 'Available' && notices(nohold) == 1
  check 'a Hold lot cannot be used', refused?(record(open_task, icon), 422)
  $late = icon
end

section 'Recall report' do
  donor = item(INV, nil, name: uniq('Donor')); lotx = item(INV, 10, name: uniq('Lot')); dna = item(INV, 10, name: uniq('DNA')); lost = item(INV, nil, name: uniq('Lost child')); far = item(INV, 5, name: uniq('Behind a removed link'))
  link = ->(a, b) { RepositoryRowConnection.create!(parent: a, child: b, created_by: U, last_modified_by: U) }
  link.(donor, lotx); link.(lotx, dna); cut = link.(dna, far); cut.destroy!; dead = link.(donor, lost); dead.destroy!; lost.destroy!; link.(far, donor)
  ts = Array.new(6) { open_task }
  record(ts[0], lotx, comment: '=1+1'); consume!(ts[0], lotx, 3); assign(ts[1], dna); consume!(ts[1], dna, 2); consume!(ts[1], dna, 0)
  gone = assign(ts[2], dna); gone.destroy!; record(ts[3], far, recipient: '', destination: 'Bergen'); u = json(record(ts[3], far, recipient: 'Partner'))['id']; WEB.call(:post, "/obt/uses/#{u}/undo", { reason: 'mistake', outside: 1 })
  OpenbenchTaskLayout.with_note_writer { ts[4].update!(description: "<p>[#x~rep_item~#{b62(dna)}]</p>"); ts[5].update!(description: "<p>[#x~rep_item~#{b62(dna)}]</p>"); ts[5].update!(description: '<p>none</p>') }
  out = OpenbenchTaskLayout::Reports::Recall.new(donor, U).sections.to_h { |s| [s[:title], s[:rows].map { |r| r.map { |c| c.is_a?(Hash) ? c[:text] : c } }] }
  part = ->(word) { out.find { |k, _| k.include?(word) }.last }; has = ->(word, *texts) { part.(word).any? { |r| texts.all? { |x| r.any? { |c| c.to_s.include?(x) } } } }
  check 'all descendants, also behind a removed link and a deleted child; a cycle ends', part.('Items').size == 5 && has.('Items', far.name, 'link removed later') && has.('Items', lost.name, '(deleted)') && part.('Items').map(&:first).sort == [0, 1, 1, 2, 3], part.('Items')
  check 'used', has.('Used', lotx.name, ts[0].name) && has.('Used', far.name, 'Bergen') == false && part.('Used').size == 2, part.('Used')
  check 'native consumption in a task that also has a recorded use', part.('Consume').size == 1 && has.('Consume', lotx.name, ts[0].name, '2 vials'), part.('Consume')
  check 'sent: destination only, and undone', part.('Sent').size == 2 && has.('Sent', 'Bergen') && has.('Sent', 'Partner', 'undone'), part.('Sent')
  check 'undone or 0', has.('Undone', far.name) && has.('Undone', dna.name, 'corrected to 0'), part.('Undone')
  check 'assigned now and before', has.('Assigned', dna.name, ts[1].name) && has.('Assigned', dna.name, ts[2].name, 'removed by'), part.('Assigned')
  check 'only mentioned, also a removed mention', part.('mentioned').size == 2 && has.('mentioned', ts[5].name, 'mention removed'), part.('mentioned')
  page = WEB.call(:get, "/obt/items/#{donor.id}/recall", form: true); csv = WEB.call(:get, "/obt/items/#{donor.id}/recall?csv=1", form: true)
  check 'page and CSV', page.code == '200' && page.body.include?('presumed exposed') && csv.code == '200' && csv.body.force_encoding('UTF-8').include?("'=1+1") && CSV.parse(csv.body.delete_prefix("\uFEFF")).size > 10, [page.code, csv.code, csv.body[0, 100]]
  queries = lambda { |it| c = 0; s = ActiveSupport::Notifications.subscribe('sql.active_record') { c += 1 }; OpenbenchTaskLayout::Reports::Recall.new(it, U).sections; ActiveSupport::Notifications.unsubscribe(s); c }
  before = queries.(donor); 10.times { assign(open_task, dna) }; check 'queries do not grow with tasks', (queries.(donor) - before).abs <= 2, [before, queries.(donor)]
  trash = inventory; binned = item(trash, 5); link.(donor, binned); trash.repo.update_columns(discarded_at: Time.current)
  check 'a child in a deleted inventory', OpenbenchTaskLayout::Reports::Recall.new(donor, U).sections.first[:rows].any? { |r| r[1].is_a?(Hash) && r[1][:text].include?(binned.name) }
  OpenbenchTaskLayout::LinkHistory.insert({ kind: 'assignment', removed_id: 10**9 + dna.id, task_id: 10**9, task_name: 'Foreign task', team_id: Team.create!(name: uniq('Foreign'), created_by: U).tap { |x| UserAssignment.where(assignable: x, user: U).delete_all }.id, item_id: dna.id, source: 'test', created_at: Time.current })
  check "another team's deleted task is not shown", OpenbenchTaskLayout::Reports::Recall.new(donor, U).sections.none? { |s| s[:rows].to_s.include?('Foreign task') }
  foreign = item(inventory(team: Team.create!(name: uniq('Lineage'), created_by: U).tap { |x| UserAssignment.where(assignable: x, user: U).delete_all }), nil, name: uniq('Foreign child'))
  beyond = item(INV, nil, name: uniq('Beyond the foreign one')); link.(donor, foreign); link.(foreign, beyond)
  names = -> { OpenbenchTaskLayout::Reports::Recall.new(donor, U).sections.first[:rows].to_s }
  check "never through another team's item", !names.().include?(foreign.name) && !names.().include?(beyond.name)
  RepositoryRowConnection.where(child_id: foreign.id).destroy_all; RepositoryRowConnection.where(parent_id: foreign.id).destroy_all; foreign.destroy!
  check 'nor its name once deleted', !names.().include?(foreign.name)
  rt = result_text(result(ts[3]), "<p>[#x~rep_item~#{b62(lost2 = item(INV, nil))}]</p>"); link.(donor, lost2); rt.result.discard
  check 'mention in a deleted result', OpenbenchTaskLayout::Reports::Recall.new(donor, U).sections.last[:rows].any? { |r| r[0].is_a?(Hash) && r[0][:text].include?(lost2.name) && r.last == 'text deleted' }
  old = open_task
  OpenbenchTaskLayout::LinkHistory.insert({ kind: 'assignment', removed_id: 2 * 10**9, task_id: old.id, task_name: old.name, item_id: dna.id, source: 'test', created_at: Time.current })
  OpenbenchTaskLayout::LinkHistory.insert({ kind: 'assignment', removed_id: 3 * 10**9, task_id: 3 * 10**9, task_name: 'Unknown team', item_id: dna.id, source: 'test', created_at: Time.current })
  all = OpenbenchTaskLayout::Reports::Recall.new(donor, U).sections.to_s
  check 'history from before the team was recorded: through its task only', all.include?(old.name) && !all.include?('Unknown team')
  stranger = Team.create!(name: uniq('Strangers'), created_by: U); other = item(inventory(team: stranger), nil); UserAssignment.where(assignable: stranger, user: U).delete_all
  check "another team's item", WEB.call(:get, "/obt/items/#{other.id}/recall", form: true).code == '404'
end

section 'Weekly check' do
  Repository.where('LOWER(TRIM(name)) = ?', 'cell_lots').find_each { |r| r.update_columns(name: uniq('old')) }   # names are unique in any case (another check may have made "cell_lots")
  inv, _date, status, opt = lots; inv.repo.update!(name: 'Cell_Lots'); exp = RepositoryColumn.create!(repository: inv.repo, name: 'Expires', data_type: 'RepositoryDateValue', created_by: U); bx = shelf(uniq('Audit box'))
  # stock follows the slots (owner 2026-12-28): fewer slots than stock is fine (on the bench); a vial taken with "slot not known"
  # whose slot still looks filled is what a person must fix
  off = item(inv, 2, name: 'QA lot off'); put(off, bx, 1); put(off, bx, 3)
  OpenbenchTaskLayout::ItemUses.record!(user: U, task: task, item: off, uuid: SecureRandom.uuid, params: { amount: '1', outside: 0, unknown: 1 })
  same = item(inv, 1, name: 'QA lot fine'); put(same, bx, 2); bench = item(inv, 3, name: 'QA lot on the bench'); put(bench, bx, 4); item(inv, 0, name: 'qa LOT fine')
  since = RepositoryColumn.create!(repository: inv.repo, name: 'In use since', data_type: 'RepositoryDateValue', created_by: U); list_column(inv, 'In use by')
  opened = item(inv, 1, name: 'QA lot open'); OpenbenchTaskLayout::InUse.mark!(opened, U)
  old = item(inv, 0, name: 'QA lot expired'); move_by!(old, exp, M80.today - 1); status!(old, status, opt['Available'])
  hidden = Project.create!(name: uniq('Hidden'), team: TEAM, created_by: U, visibility: :hidden)
  viewer = open_task; UserAssignment.where(assignable: viewer, user: U).update_all(user_role_id: UserRole.find_predefined_viewer_role.id)
  audit = OpenbenchTaskLayout::Reports::Audit.new(TEAM); out = audit.sections.to_h { |s| [s[:title], s[:rows].map { |r| r.map { |c| c.is_a?(Hash) ? c[:text] : c } }] }
  has = ->(title, text) { out.find { |k, _| k.start_with?(title) }.last.any? { |r| r.any? { |c| c.to_s.include?(text) } } }
  check 'boxes and stock: the "slot not known" vial, not a lot with more on the bench', has.('Boxes', off.name) && !has.('Boxes', 'QA lot fine') && !has.('Boxes', bench.name),
        out['Boxes and stock disagree']
  check 'open bottles listed with since and by', has.('Open bottles', opened.name) && has.('Open bottles', U.full_name)
  check 'new list options are no longer listed (noise)', out.keys.none? { |k| k.start_with?('New list') }
  check 'the Monday notice counts only -80 C and boxes', audit.points == out['Cells too long at -80 °C'].size + out['Boxes and stock disagree'].size, [audit.points, out.transform_values(&:size)]
  # order: the two notices, then information (Open bottles, Mail-in box), then housekeeping
  check 'housekeeping after the real notices and the information sections', audit.sections.index { |p| p[:heading] == 'Housekeeping' } == 4 &&
        audit.sections[2][:title] == 'Open bottles' && audit.sections[3][:title].start_with?('Mail-in box'), audit.sections.map { |p| p[:title] }
  check 'too long at -80', has.('Cells', $late.name); check 'same name, spaces and case ignored', has.('Same name', 'qa LOT fine') && has.('Same name', 'QA lot fine')
  check 'no parent', has.('No parent', off.name); check 'expired but Available', has.('Expired', old.name)
  check 'not open to everyone', has.('Not open', hidden.name) && has.('Not open', viewer.name), out.values.last.first(5)
  weekly = Notification.where(recipient: U, type: 'OpenbenchTaskLayout::InventoryReminderNotification')
  before = weekly.count
  OpenbenchTaskLayout::Reports::Audit.weekly; drain
  note = weekly.order(:id).last
  check 'one weekly notice with the link (a reminder: in the app only)', weekly.count >= before + 1 && note.params[:message].include?('/obt/audit?team='), note&.params
  page = WEB.call(:get, "/obt/audit?team=#{TEAM.id}", form: true); check 'page', page.code == '200' && page.body.include?('QA lot off'), page.code
  check 'the notice list shows both kinds', WEB.call(:get, '/user_notifications').code == '200', WEB.call(:get, '/user_notifications').code
end
finish!
