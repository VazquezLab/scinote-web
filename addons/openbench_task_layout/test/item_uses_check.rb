# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Recorded uses (lib/openbench_task_layout/item_uses.rb): "Used...", Undo, limits on core's Consume. .trial/bin/guards.sh <this file>
require_relative 'inventory_helpers'

Use = OpenbenchTaskLayout::ItemUse
S = OpenbenchTaskLayout::ItemUses
def b62(row) = row.id.base62_encode
def body(row, **extra) = { uuid: SecureRandom.uuid, item: b62(row), amount: '1', outside: 1 }.merge(extra)
# slots: placement ids; sent with the place they have now, as the form does
def key(id) = id.is_a?(Integer) ? S.slot_key(StorageLocationRepositoryRow.unscoped.find(id)) : id
def record(tsk, row, client: WEB, **extra) = client.call(:post, "/obt/tasks/#{tsk.id}/uses", body(row, **(extra[:slots] ? extra.merge(slots: extra[:slots].map { |id| key(id) }) : extra)))
def undo(use_id, client: WEB, **extra) = client.call(:post, "/obt/uses/#{use_id}/undo", { reason: 'mistake' }.merge(extra))
def id_of(res) = json(res)['id']
def box(name = uniq('Box'), team: TEAM, grid: [10, 10])
  meta = grid ? { display_type: 'grid', dimensions: grid } : { display_type: 'no_grid' }
  StorageLocation.create!(name: name, team: team, created_by: U, container: true, metadata: meta)
end
def put(row, bx, position) = StorageLocationRepositoryRow.create!(repository_row: row, storage_location: bx, metadata: position ? { position: position } : {}, created_by: U)
def slots(row) = StorageLocationRepositoryRow.where(repository_row_id: row.id).order(:id).pluck(:storage_location_id, :metadata).map { |b, m| [b, m['position']] }
def everything(row) = state(row) + [slots(row), Use.order(:id).pluck(:id, :undone_at), MyModuleRepositoryRow.count]
def refuses(label, row, code = 422)
  before = everything(row)
  res = yield
  after = everything(row)
  check label, refused?(res, code) && after == before, [res.code, json(res)['obt_message'] || res.body[0, 150], after == before]
end
def person(name, role = UserRole.find_predefined_normal_user_role, team = TEAM) = member(name, role: role, team: team)   # pair: inventory_helpers.rb
def used_panel(row) = json(WEB.call(:get, "/obt/items/#{row.id}/where_used"))
def status_column(inv, type)
  col = RepositoryColumn.create!(repository: inv.repo, name: 'Status', data_type: type, created_by: U)
  col
end

INV = inventory
MATE = person('Mate')
UserAssignment.find_or_create_by!(assignable: PROJECT, user: MATE, team: TEAM) { |a| a.user_role = UserRole.find_predefined_owner_role; a.assigned = :manually; a.assigned_by = U }
UserAssignment.find_or_create_by!(assignable: EXPERIMENT, user: MATE, team: TEAM) { |a| a.user_role = UserRole.find_predefined_owner_role; a.assigned = :manually; a.assigned_by = U }
MATE_WEB = Client.new.sign_in(MATE.email, PASSWORD)
def open_task(exp = EXPERIMENT)
  t = task(exp)
  [U, MATE].each { |u| UserAssignment.find_or_create_by!(assignable: t, user: u, team: TEAM) { |a| a.user_role = UserRole.find_predefined_owner_role; a.assigned = :manually; a.assigned_by = U } }
  t
end

section 'Recording' do
  t = open_task; row = item(INV, 5); bx = box('QA Freezer box'); p1 = put(row, bx, [1, 3]); put(row, bx, [1, 4])
  form = json(WEB.call(:get, "/obt/tasks/#{t.id}/uses/form?item=#{b62(row)}"))
  check 'form: counted, balance, slots', form.values_at('counted', 'balance', 'refusal') == [true, '5 vial', nil] && form['slots'].pluck('label') == ['QA Freezer box A3', 'QA Freezer box A4'], form
  activities = Activity.count
  res = record(t, row, slots: [p1.id], outside: 0, comment: 'thawed')
  use = Use.find(id_of(res))
  check 'stock, assignment, slot and use in one go', res.code == '200' && [amount(row), used(t, row), slots(row)] == [4.0, 1.0, [[bx.id, [1, 4]]]], [res.code, res.body[0, 200]]
  check 'text for the note', json(res)['text'] == 'used 1 vial, QA Freezer box A3', json(res)
  ledger = RepositoryLedgerRecord.find(use.ledger_id)
  check 'ledger row, person and comment', [ledger.amount.to_f, ledger.balance.to_f, ledger.user_id, ledger.comment, use.user_id] == [1.0, 4.0, U.id, 'thawed', U.id], ledger.attributes
  check 'three activities as core writes them', Activity.count == activities + 3 && Activity.order(:id).last(3).map(&:type_of) == %w(assign_repository_record task_inventory_item_stock_consumed storage_location_repository_row_deleted), Activity.order(:id).last(3).map(&:type_of)
  res = record(t, row, amount: '2', slots: [StorageLocationRepositoryRow.find_by(repository_row_id: row.id).id], outside: 1)
  check 'two containers from two places', res.code == '200' && json(res)['text'] == 'used 2 vials, QA Freezer box A4, 1 not from a box' && [amount(row), used(t, row)] == [2.0, 3.0], json(res)
  res = record(t, row, outside: 0, unknown: 1)
  check 'slot not known always saves', res.code == '200' && json(res)['text'] == 'used 1 vial, slot not known' && amount(row) == 1.0, json(res)
  res = record(t, row, client: MATE_WEB)
  check 'down to 0, by another person', res.code == '200' && amount(row) == 0.0 && Use.find(id_of(res)).user_name == MATE.full_name, res.body[0, 200]
  refuses('stock 0', row) { record(t, row) }
  plain = item(INV, nil)
  res = record(t, plain, amount: '', outside: 0)
  check 'item without stock: only the use', res.code == '200' && json(res)['text'] == 'used, no amount' && used(t, plain).nil? && link(t, plain), json(res)
  refuses('no stock but an amount', plain) { record(t, plain) }
  long = item(INV, 5)
  res = record(t, long, recipient: 'Partner lab', destination: 'Oslo')
  check 'sent to someone', Use.find(id_of(res)).recipient == 'Partner lab' && json(res)['sent_to'] == 'Partner lab, Oslo', json(res)
end

section 'Measured stock' do
  t = open_task; bx = box; row = item(INV, 100, unit: INV.ml); place = put(row, bx, [2, 2])
  res = record(t, row, amount: '5.50', outside: 0)
  check 'the tube stays in its slot', res.code == '200' && slots(row).size == 1 && amount(row) == 94.5 && json(res)['text'] == 'used 5.5 mL', json(res)
  refuses('a slot without "empty"', row) { record(t, row, amount: '5', outside: 0, slots: [place.id]) }
  refuses('places for measured stock', row) { record(t, row, amount: '1', outside: 1) }
  refuses('more than 8 decimals (the stock precision of every inventory)', row) { record(t, row, amount: '1.123456789', outside: 0) }
  a = id_of(record(t, row, amount: '4.5', outside: 0))
  res = undo(a)
  check 'undo leaves the tube alone', res.code == '200' && slots(row).size == 1 && amount(row) == 94.5, res.body[0, 200]
  res = record(t, row, amount: '94.5', outside: 0, slots: [place.id], emptied: true); b = id_of(res)
  check 'empty: slot freed', res.code == '200' && slots(row).empty? && amount(row) == 0.0 && json(res)['text'] == "used 94.5 mL, container empty, #{S.label(bx, place.metadata['position'])}", json(res)
  refuses('undo without saying where the tube is', row) { undo(b) }
  res = undo(b, slots: [{ location_id: bx.id, position: [2, 2] }])
  check 'undo puts it back', res.code == '200' && slots(row) == [[bx.id, [2, 2]]] && amount(row) == 94.5, res.body[0, 200]
  loose = item(INV, 10, unit: INV.ml)
  check 'empty without any slot on the map', record(t, loose, amount: '10', outside: 0, emptied: true).code == '200' && amount(loose) == 0.0
end

section 'Refused, nothing saved' do
  t = open_task; bx = box; row = item(INV, 5); mine = put(row, bx, [1, 1]); other = put(item(INV, 5), bx, [1, 2])
  OpenbenchTaskLayout::Monitoring.set!(row, true, U)   # a blank amount is refused only when monitored (off by default)
  shelf = box(grid: nil); flat = put(row, shelf, nil)
  { '0' => 0, '-1' => 0, 'NaN' => 0, 'Infinity' => 0, 'abc' => 0, '1.5' => 1, '6' => 6, '' => 0, '1e30' => 1 }.each { |v, n| refuses("amount #{v.inspect}", row) { record(t, row, amount: v, outside: n) } }
  refuses('places do not add up', row) { record(t, row, amount: '2', outside: 1) }
  refuses('negative place count', row) { record(t, row, amount: '1', outside: '-1', unknown: 2) }
  refuses('same slot twice', row) { record(t, row, amount: '2', outside: 0, slots: [mine.id, mine.id]) }
  refuses('slot of another item', row, 409) { record(t, row, outside: 0, slots: [other.id]) }
  refuses('place without a grid', row) { record(t, row, outside: 0, slots: [flat.id]) }
  refuses('counted container marked empty', row) { record(t, row, emptied: true) }
  refuses('bad form id', row) { WEB.call(:post, "/obt/tasks/#{t.id}/uses", body(row, uuid: 'x')) }
  mine.discard
  refuses('slot freed by someone else', row, 409) { record(t, row, outside: 0, slots: [mine.id]) }
  %w(RepositoryListValue RepositoryStatusValue).each do |type|
    inv = inventory; col = status_column(inv, type)
    %w(Hold closed Available).each do |word|
      r = item(inv, 5)
      if type == 'RepositoryListValue'
        opt = RepositoryListItem.create!(repository_column: col, data: word, created_by: U, last_modified_by: U)
        RepositoryListValue.create!(repository_list_item: opt, created_by: U, last_modified_by: U, repository_cell_attributes: { repository_row: r, repository_column: col })
      else
        opt = RepositoryStatusItem.create!(repository_column: col, status: word, icon: '🛑', created_by: U, last_modified_by: U)
        RepositoryStatusValue.create!(repository_status_item: opt, created_by: U, last_modified_by: U, repository_cell_attributes: { repository_row: r, repository_column: col })
      end
      word == 'Available' ? check("#{type} #{word}: allowed", record(t, r).code == '200') : refuses("#{type} #{word}", r) { record(t, r) }
      next if word == 'Available'

      assign(t, r)
      refuses("#{type} #{word}: Consume too", r) { web_consume(consume_url(t, inv, r), 1) }
    end
  end
  gone = item(INV, 5); gone.archive!(U)
  refuses('archived item', gone) { record(t, gone) }
  [[:task, ->(x) { x }], [:experiment, ->(x) { x.experiment }], [:project, ->(x) { x.experiment.project }]].each do |name, get|
    tt = open_task(experiment(project)); [tt.experiment, tt.experiment.project].each { |x| UserAssignment.find_or_create_by!(assignable: x, user: U, team: TEAM) { |a| a.user_role = UserRole.find_predefined_owner_role; a.assigned = :manually; a.assigned_by = U } }
    r = item(INV, nil); assign(tt, r); get.call(tt).update_columns(archived: true)
    refuses("archived #{name}", r) { record(tt, r, amount: '', outside: 0) }
  end
  snap = RepositoryRow.find(row.id); far = inventory(team: Team.create!(name: uniq('Far team'), created_by: U))
  r = item(far, 5)
  check 'item of a team that does not share it', record(t, r).code == '404' && amount(r) == 5.0
  repo = RepositorySnapshot.create!(name: uniq('Snapshot'), team: TEAM, created_by: U, my_module: t, parent_id: INV.repo.id, status: :ready)
  s_row = RepositoryRow.create!(repository: repo, name: 'QA copy', created_by: U, last_modified_by: U, parent_id: nil)
  check 'snapshot row', record(t, s_row, amount: '', outside: 0).code == '404' && Use.where(item_id: s_row.id).none?, snap.id
  viewer = person('Viewer'); UserAssignment.where(assignable: t, user: viewer).delete_all
  UserAssignment.create!(assignable: t, user: viewer, team: TEAM, user_role: UserRole.find_predefined_viewer_role, assigned: :manually, assigned_by: U)
  vw = Client.new.sign_in(viewer.email, PASSWORD)
  refuses('role without core permission', row) { record(t, row, client: vw) }
  check 'not signed in', Client.new.call(:post, "/obt/tasks/#{t.id}/uses", body(row)).code != '200'
end

section 'Exactly once, at the same time' do
  t = open_task; row = item(INV, 10); uuid = SecureRandom.uuid
  answers = pair(*Array.new(4) { -> { record(t, row, uuid: uuid) } })
  check 'same form four times at once: one deduction, one answer', answers.map(&:code) == %w(200) * 4 && answers.map { |r| id_of(r) }.uniq.size == 1 && [amount(row), used(t, row)] == [9.0, 1.0], answers.map(&:code)
  refuses('same form, other content', row, 409) { record(t, row, uuid: uuid, amount: '2', outside: 2) }
  refuses('same form, other person', row, 409) { record(t, row, uuid: uuid, client: MATE_WEB) }
  row = item(INV, 10); t = open_task
  answers = pair(-> { record(t, row) }, -> { record(t, row, client: MATE_WEB) })
  check 'two people: two deductions, one assignment', answers.map(&:code) == %w(200 200) && [amount(row), used(t, row), MyModuleRepositoryRow.where(my_module: t).count] == [8.0, 2.0, 1], answers.map(&:body)
  bx = box; place = put(row, bx, [5, 5])
  answers = pair(-> { record(t, row, outside: 0, slots: [place.id]) }, -> { record(t, row, outside: 0, slots: [place.id], client: MATE_WEB) })
  check 'one slot for two: one wins, the other saves nothing', answers.map(&:code).sort == %w(200 409) && [amount(row), used(t, row), slots(row)] == [7.0, 3.0, []], answers.map(&:body)
  url = consume_url(t, INV, item(INV, 1).tap { |x| assign(t, x) })
  check 'a Consume dialog opened before still works for another item', web_consume(url, 1).code == '200'
end

section 'A failure anywhere leaves nothing' do
  t = open_task; bx = box; row = item(INV, 5); place = put(row, bx, [1, 1])
  boom = ->(target, name, after: false) do
    original = target.method(name)
    target.define_singleton_method(name) { |*a, **k, &b| original.call(*a, **k, &b) if after; raise 'injected' }
    before = everything(row)
    (yield_result = begin; Thread.current[:run].call; :saved; rescue RuntimeError => e; e.message; end)
    [yield_result, everything(row) == before]
  ensure
    target.define_singleton_method(name, original)
  end
  Thread.current[:run] = -> { S.record!(user: U, task: t, item: row, uuid: SecureRandom.uuid, params: { amount: '1', slots: [key(place.id)] }) }
  %i(assign! change_total! free_slot!).each { |name| check "record: after #{name}", boom.call(S, name, after: true) == ['injected', true] }
  check 'record: at the use row', boom.call(Use, :create!) == ['injected', true]
  use = Thread.current[:run].call
  Thread.current[:run] = -> { S.undo!(user: U, use: use, reason: 'mistake', slots: [{ location_id: bx.id, position: [1, 1] }]) }
  %i(change_total! fill_slot!).each { |name| check "undo: after #{name}", boom.call(S, name, after: true) == ['injected', true] && !use.reload.undone? }
end

section 'Moved, unshared, partly allowed' do
  bx = box; row = item(INV, 3); place = put(row, bx, [1, 3]); t = open_task; old = key(place.id)
  place.update!(metadata: { position: [2, 4] })
  refuses('tube moved while the form was open', row, 409) { record(t, row, outside: 0, slots: [old]) }
  refuses('slot without its place', row) { record(t, row, outside: 0, slots: [place.id.to_s]) }
  id = id_of(record(t, row, outside: 0, unknown: 1))
  check 'undo form offers the old slot', json(WEB.call(:get, "/obt/uses/#{id}/undo_form"))['unknown'] == 1
  refuses('more kept than unknown', row) { undo(id, kept: 2) }
  res = undo(id, kept: 1)
  check 'undo of "slot not known": stock back, no extra slot', res.code == '200' && [amount(row), slots(row)] == [3.0, [[bx.id, [2, 4]]]] && json(res).dig('undone', 'places') == ['1 still in its slot'], res.body[0, 300]
  id = id_of(record(t, row, outside: 0, slots: [place.id]))
  refuses('kept after a known slot', row) { undo(id, kept: 1) }

  far = Team.create!(name: uniq('Owner team'), created_by: U); inv = inventory(team: far); shared = item(inv, 5)
  UserAssignment.where(assignable: far, user: U).delete_all; UserAssignment.where(assignable: inv.repo, user: U).delete_all
  TeamSharedObject.create!(team: TEAM, shared_object: inv.repo, permission_level: :shared_write)
  inv.repo.team_assignments.find_or_create_by!(team: TEAM) { |a| a.user_role = UserRole.find_predefined_normal_user_role; a.assigned_by = U; a.assigned = :manually }
  U.permission_team = TEAM
  secret = StorageLocation.create!(name: uniq('Private box'), team: far, created_by: U, container: true, metadata: { display_type: 'grid', dimensions: [10, 10] }); put(shared, secret, [1, 1])
  check 'a shared inventory does not show the private box', S.form(U, t, shared)[:slots].empty?
  use = S.record!(user: U, task: t, item: shared, uuid: SecureRandom.uuid, params: { amount: '1', outside: 1 })
  TeamSharedObject.where(shared_object: inv.repo).delete_all; TeamAssignment.where(assignable: inv.repo, team: TEAM).delete_all
  tries = [-> { S.record!(user: U, task: t, item: shared, uuid: SecureRandom.uuid, params: { amount: '1', outside: 1 }) }, -> { S.undo!(user: U, use: use, reason: 'mistake', outside: 1) }]
  check 'share taken back: neither use nor undo', tries.all? { |f| (f.call; false) rescue $!.is_a?(S::Refused) } && amount(shared) == 4.0

  can = ->(*rights) { UserRole.create!(name: uniq('Role'), permissions: [PermissionExtends::MyModulePermissions::READ, *rights], created_by: U, last_modified_by: U) } rescue nil
  helper = person('Partly'); web = Client.new.sign_in(helper.email, PASSWORD); given = open_task; assign(given, row)
  role = lambda { |task, *rights| UserAssignment.where(assignable: task, user: helper).delete_all; UserAssignment.create!(assignable: task, user: helper, team: TEAM, assigned: :manually, assigned_by: U, user_role: can.call(*rights)) }
  p1 = PermissionExtends::MyModulePermissions
  role.(given, p1::STOCK_CONSUMPTION_UPDATE)
  loose = item(INV, 5); assign(given, loose)
  check 'may consume, item already assigned', record(given, loose, client: web).code == '200'
  new = item(INV, 5); refuses('may consume, not assign', new) { record(given, new, client: web) }
  role.(given, p1::REPOSITORY_ROWS_ASSIGN); plain = item(INV, nil)
  check 'may assign, item without stock', record(given, plain, client: web, amount: '', outside: 0).code == '200'
  refuses('may assign, not consume', loose) { record(given, loose, client: web) }
end

section 'Undo' do
  t = open_task; bx = box; row = item(INV, 5); place = put(row, bx, [1, 1]); put(item(INV), bx, [9, 9])
  use = id_of(record(t, row, amount: '2', outside: 1, slots: [place.id]))
  form = json(WEB.call(:get, "/obt/uses/#{use}/undo_form"))
  check 'undo form', form['places'] == 2 && form['freed'].map { |f| f.values_at('label', 'free') } == [["#{bx.name} A1", true]] && form['boxes'].any? { |b| b['id'] == bx.id }, form
  free = json(WEB.call(:get, "/obt/tasks/#{t.id}/free_slots?box=#{bx.id}"))['free']
  check 'free slots of a box', free.size == 99 && free.none? { |f| f['position'] == [9, 9] }, free.size
  # a member whose team role may not see boxes (review finding I3): no free slots, no box names, none in the box list
  blind_role = UserRole.create!(name: uniq('Role no boxes'), permissions: [::TeamPermissions::READ], created_by: U, last_modified_by: U)
  blind = member('QA No boxes', role: blind_role)
  [PROJECT, EXPERIMENT, t].each { |x| UserAssignment.create!(assignable: x, user: blind, team: TEAM, assigned: :manually, assigned_by: U, user_role: UserRole.find_predefined_owner_role) }
  blind_web = Client.new.sign_in(blind.email, PASSWORD)
  res = blind_web.call(:get, "/obt/tasks/#{t.id}/free_slots?box=#{bx.id}")
  check 'a member who may not see boxes gets no free slots', res.code == '200' && json(res)['free'] == [], [res.code, res.body[0, 120]]
  check '... and no box in the box list (an allowed user still sees it)', S.boxes(blind, TEAM).none? { |b| b[:id] == bx.id } && S.boxes(U, TEAM).any? { |b| b[:id] == bx.id }
  full = [{ location_id: bx.id, position: [1, 1] }]
  refuses('no reason', row) { undo(use, reason: '', slots: full, outside: 1) }
  refuses('quantity does not add up', row) { undo(use, slots: full) }
  refuses('occupied slot', row, 409) { undo(use, slots: [{ location_id: bx.id, position: [9, 9] }], outside: 1) }
  refuses('same slot twice', row, 409) { undo(use, slots: full * 2) }
  [[99, 99], [0, 1], [11, 1], [1]].each { |pos| refuses("slot #{pos}", row) { undo(use, slots: [{ location_id: bx.id, position: pos }], outside: 1) } }
  refuses('box without grid', row) { undo(use, slots: [{ location_id: box(grid: nil).id, position: [1, 1] }], outside: 1) }
  dead = box; dead.discard
  refuses('deleted box', row) { undo(use, slots: [{ location_id: dead.id, position: [1, 1] }], outside: 1) }
  far = box(team: Team.create!(name: uniq('Box team'), created_by: U))
  refuses('box of another team', row) { undo(use, slots: [{ location_id: far.id, position: [1, 1] }], outside: 1) }
  answers = pair(-> { undo(use, slots: full, outside: 1) }, -> { undo(use, slots: full, outside: 1, client: MATE_WEB) })
  check 'undo twice at once: one reversal', answers.map(&:code) == %w(200 200) && [amount(row), used(t, row), slots(row)] == [5.0, nil, [[bx.id, [1, 1]]]], [answers.map(&:body), amount(row), slots(row)]
  before = everything(row)
  check 'the same undo again (a retry): the saved result, nothing changes', undo(use, slots: full, outside: 1).code == '200' && everything(row) == before
  # a colleague's different answers are not silently dropped (review finding I4): 409 saying who undid it, nothing changes
  again = undo(use, reason: 'returned', outside: 2, client: MATE_WEB)
  check 'a different undo of an undone use: 409 naming who undid it, nothing changes',
        again.code == '409' && json(again)['obt_message'].to_s.include?('already undone by') && everything(row) == before && Use.find(use).undo_reason == 'mistake',
        [again.code, json(again)['obt_message']]
  ledger = RepositoryLedgerRecord.find(Use.find(use).undo_ledger_id)
  check 'undo has its own ledger row', ledger.amount.to_f == -2.0 && ledger.comment.include?('Undo'), ledger.attributes
  plain = item(INV, nil); u = id_of(record(t, plain, amount: '', outside: 0)); link(t, plain).destroy!
  check 'use without amount, item unassigned since', undo(u).code == '200' && Use.find(u).undone?
  row = item(INV, 5); u = id_of(record(t, row)); row.archive!(U); t.update_columns(archived: true)
  check 'archived item and task can still be corrected, by another person', undo(u, outside: 1, client: MATE_WEB).code == '200' && amount(row) == 5.0 && Use.find(u).undone_by_name == MATE.full_name
  check 'a use is never deleted or rewritten', [-> { Use.first.destroy! }, -> { Use.first.delete }, -> { Use.live.first.update!(comment: 'x') }, -> { Use.find(u).update!(undo_comment: 'x') }].all? { |f| begin; f.call; false; rescue ActiveRecord::ReadOnlyRecord; true; end }
end

section "Core's Consume" do
  t = open_task; row = item(INV, 10); record(t, row, amount: '3', outside: 3)
  check 'loose item: may still go up', web_consume(consume_url(t, INV, row), 5).code == '200' && [amount(row), used(t, row)] == [5.0, 5.0]
  check 'and down to the recorded uses', web_consume(consume_url(t, INV, row), 3).code == '200' && amount(row) == 7.0
  refuses('not below them (web)', row) { web_consume(consume_url(t, INV, row), 2, 'x') }
  refuses('not below them (REST)', row) { rest_consume(t, row, 0, rev(row)) }
  boxed = item(INV, 10); assign(t, boxed); consume!(t, boxed, 2); put(boxed, box, [1, 1])
  refuses('boxed item: no increase (web)', boxed) { web_consume(consume_url(t, INV, boxed), 3) }
  refuses('boxed item: no increase (REST)', boxed) { rest_consume(t, boxed, 3, rev(boxed)) }
  bx2 = box; back = ->(total, comment = 'not thawed', row: boxed, url: consume_url(t, INV, row), **places) { WEB.call(:post, url, { stock_consumption: total, comment: comment, places: places }) }
  refuses('decrease: the page asks where they are', boxed) { web_consume(consume_url(t, INV, boxed), 0, 'x') }
  ask = json(web_consume(consume_url(t, INV, boxed), 0, 'x'))['obt_return']
  check 'and gets what it needs', ask.values_at('places', 'text', 'total', 'comment') == [2, '2 vials', '0', 'x'] && ask['shown'].size == 1 && ask['url'].include?('obt_stock_revision') && ask['boxes'].any? { |b| b['id'] == bx2.id }, ask
  refuses('one answer missing', boxed) { back.(0, outside: 1) }
  refuses('no comment', boxed) { back.(0, '', outside: 2) }
  refuses('more kept than the boxes show', boxed) { back.(0, kept: 2) }
  other = item(INV, 1); put(other, bx2, [5, 5])
  refuses('taken slot: stock stays too', boxed, 409) { back.(0, slots: [{ location_id: bx2.id, position: [1, 1] }, { location_id: bx2.id, position: [5, 5] }]) }
  refuses('slot outside the grid', boxed) { back.(1, slots: [{ location_id: bx2.id, position: [11, 1] }]) }
  refuses('places do not allow an increase', boxed) { back.(3, outside: 1) }
  old = consume_url(t, INV, boxed); res = back.(1, slots: [{ location_id: bx2.id, position: [2, 3] }])
  led = RepositoryLedgerRecord.order(:id).last
  check 'stock and slot in one save, place in the ledger', res.code == '200' && [amount(boxed), used(t, boxed)] == [9.0, 1.0] && slots(boxed).last == [bx2.id, [2, 3]] && led.comment == "not thawed (now: #{S.label(bx2, [2, 3])})", [res.body, led.comment]
  refuses('sent twice: outdated, no second vial', boxed, 409) { back.(1, url: old, slots: [{ location_id: bx2.id, position: [2, 4] }]) }
  refuses('REST: asked too', boxed) { rest_consume(t, boxed, 0, rev(boxed)) }
  rest = API.call(:patch, "#{task_items_path(t)}/#{boxed.id}", { data: { type: 'inventory_items', id: boxed.id.to_s, attributes: { stock_consumption: 0, stock_revision: rev(boxed), stock_consumption_comment: 'back', stock_return: { kept: 1 } } } })
  check 'REST with stock_return', rest.code == '200' && amount(boxed) == 10.0 && slots(boxed).size == 2, rest.body[0, 300]
  # legacy state (before stock followed the slots, 2026-12-28): more filled slots than stock - placing them now raises the stock, so
  # the old state is set back by hand to keep testing the return flow on such data
  full = item(INV, 2); assign(t, full); consume!(t, full, 1); put(full, bx2, [7, 1]); put(full, bx2, [7, 2]); value(full).update_columns(amount: 1)
  refuses('old slot still shown: no second one', full) { back.(0, row: full, slots: [{ location_id: bx2.id, position: [7, 3] }]) }
  refuses('nor "not in a box" with the old slot still taken', full) { back.(0, row: full, outside: 1) }
  keys = slots(full) && StorageLocationRepositoryRow.where(repository_row_id: full.id).order(:id).pluck(:id)
  moved = item(INV, 1); assign(t, moved); consume!(t, moved, 1); at = put(moved, bx2, [6, 1]); value(moved).update_columns(amount: 0)
  check 'moved: old slot freed, new one filled, in one save', back.(0, row: moved, freed: [key(at.id)], slots: [{ location_id: bx2.id, position: [6, 2] }]).code == '200' && slots(moved) == [[bx2.id, [6, 2]]] && amount(moved) == 1.0
  refuses('old slot that is no longer there', full, 409) { back.(0, row: full, freed: ["#{keys[0]}-#{bx2.id}-9-9"], outside: 1) }
  wrong = consume_url(t, INV, full).sub("/repositories/#{INV.repo.id}/", "/repositories/#{inventory.repo.id}/")
  refuses('another inventory in the address', full, 409) { back.(0, row: full, url: wrong, kept: 1) }
  raced = item(INV, 2); assign(t, raced); consume!(t, raced, 1); pl = put(raced, bx2, [10, 1]); url = consume_url(t, INV, raced); taken = Queue.new; go = Queue.new
  mate = Thread.new { ActiveRecord::Base.connection_pool.with_connection { ActiveRecord::Base.transaction { pl.discard; taken << 1; go.pop } } }
  taken.pop; mine = Thread.new { back.(0, row: raced, url: url, kept: 1) }; sleep 1; held = mine.alive?; go << 1; mate.join
  check 'slot emptied during the save: "still in its slot" is refused', held && mine.value.code == '422' && amount(raced) == 1.0, mine.value.body[0, 200]
  check 'still in its slot', back.(0, row: full, kept: 1).code == '200' && slots(full).size == 2 && amount(full) == 2.0
  tube = item(INV, 10, unit: INV.ml); assign(t, tube); consume!(t, tube, 4); spot = put(tube, bx2, [8, 1])
  refuses('measured, in its slot: comment only', tube) { web_consume(consume_url(t, INV, tube), 3) }
  check 'and then saved without a question', web_consume(consume_url(t, INV, tube), 3, 'spilled less').code == '200' && amount(tube) == 7.0 && slots(tube).size == 1
  gone = item(INV, 5); assign(t, gone); consume!(t, gone, 1); was = put(gone, bx2, [9, 1]); url = consume_url(t, INV, gone); was.discard
  check 'slot emptied by a colleague meanwhile: the answer still counts', back.(0, row: gone, url: url, slots: [{ location_id: bx2.id, position: [9, 2] }]).code == '200' && slots(gone) == [[bx2.id, [9, 2]]], slots(gone)
  Repository.where('LOWER(TRIM(name)) = ?', 'cell_lots').each { |r| r.update_columns(name: "old #{r.id}") }   # the copied dev data may hold one
  lots = inventory; lots.repo.update!(name: 'cell_lots'); lot = item(lots, 5); assign(t, lot)
  refuses('grid-managed inventory with an empty map', lot) { web_consume(consume_url(t, lots, lot), 1) }
  check 'but Record use works', record(t, lot).code == '200' && amount(lot) == 4.0
  stale = consume_url(t, INV, row); record(t, row)
  refuses('dialog older than a use', row, 409) { web_consume(stale, 9) }
end

section 'Kept, protected, never copied' do
  t = open_task; row = item(INV, 5); u = id_of(record(t, row)); plain = item(INV, nil); record(t, plain, amount: '', outside: 0); loose = item(INV, 5); assign(t, loose)
  undo(u, outside: 1)
  MyModule.find(t.id).protocol.destroy_contents(U)
  check 'protocol replace keeps items with a recorded use, undone or without amount', link(t, row) && link(t, plain) && link(t, loose).nil?, [link(t, row), link(t, plain), link(t, loose)]
  only = open_task(experiment(project)); r2 = item(inventory, nil); record(only, r2, amount: '', outside: 0)
  { item: r2, task: only, experiment: only.experiment, project: only.experiment.project, inventory: r2.repository }.each do |name, thing|
    ok = begin; thing.class.find(thing.id).destroy!; false; rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotDestroyed; true; end
    check "#{name} with a recorded use cannot be deleted", ok && thing.class.exists?(thing.id)
  end
  before = [amount(row), Use.count]
  OpenbenchTaskLayout.with_note_writer { MyModule.find(t.id).update!(description: "<p>[#x~rep_item~#{b62(row)}] (used 1 vial, box A3)</p>") }
  MyModule.find(t.id).deep_clone(U) rescue nil
  check 'text in a note and a task copy change nothing', [amount(row), Use.count] == before
end

section 'Shown' do
  t = open_task; bx = box; row = item(INV, 3); 3.times { |i| put(row, bx, [1, i + 1]) }
  u = id_of(record(t, row, outside: 0, unknown: 1)); pnl = used_panel(row)
  check 'card: the use, and the box warning', pnl['used']['lines'][0].values_at('text', 'by', 'state') == ['used 1 vial, slot not known', U.full_name, 'ok'] && pnl['warning'].to_s.include?('boxes show 3'), pnl
  undo(u, outside: 1); pnl = used_panel(row)
  check 'undone: marked, warning gone, item back under Assigned', pnl['used']['lines'][0]['undone'] && pnl['warning'].nil? && pnl['assigned']['total'] == 1, pnl
  record(t, row, outside: 0, unknown: 1); StorageLocationRepositoryRow.where(repository_row_id: row.id).first.discard
  check 'corrected box: warning gone', used_panel(row)['warning'].nil?
  loose = item(INV, 10); assign(t, loose); consume!(t, loose, 2); record(t, loose)
  pnl = used_panel(loose)
  check 'card: what Consume took beyond the uses', pnl['used']['total'] == 2 && pnl['used']['lines'].pluck('text') == ['used 1 vial, not from a box', 'used 2 vials'] && pnl['assigned']['total'].zero?, pnl
  list = json(MATE_WEB.call(:get, "/obt/tasks/#{t.id}/uses"))
  check 'task list for another person', list['total'] == 3 && list['can_record'] && list['uses'][0]['name'] == loose.name, list
  t.update_columns(archived: true)
  check 'archived task: red line', used_panel(loose)['used']['lines'][0].values_at('state', 'what') == %w(archived task)
  page = WEB.call(:get, "/modules/#{open_task.id}/protocols", form: true).body
  check 'task page has the list and the form script', page.include?('id="obt-uses"') && page.include?('/obt/assets/uses.js') && WEB.call(:get, '/obt/assets/uses.js').code == '200'
end

finish!
