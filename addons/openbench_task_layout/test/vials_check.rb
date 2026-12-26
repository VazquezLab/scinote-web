# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# "Vials in stock" (vials.rb, items_controller.rb#vials). Run through .trial/bin/guards.sh: disposable copies only, synthetic records.
load File.expand_path('inventory_helpers.rb', __dir__)
V = OpenbenchTaskLayout::Vials

# The inventories have these exact names; ones already in the copied database step aside.
Repository.where('LOWER(TRIM(name)) IN (?)', V.lines + V.lots).each { |r| r.update_columns(name: "old #{r.id}") }
def named(name) = inventory.tap { |inv| inv.repo.update!(name: name) }
LINES = Repository.create!(name: 'Cell_Lines', team: TEAM, created_by: U).tap do |r|
  r.team_assignments.find_or_create_by!(team: TEAM) { |a| a.user_role = UserRole.find_predefined_normal_user_role; a.assigned_by = U; a.assigned = :manually }
end
LOTS = named('Cell_Lots')
def column(repo, name, type, **meta) = RepositoryColumn.create!(repository: repo, name: name, data_type: type, created_by: U, metadata: meta)
PASSAGE = column(LOTS.repo, 'Passage', 'RepositoryTextValue')
OWNER = column(LOTS.repo, 'Owner', 'RepositoryListValue')
STATUS = column(LOTS.repo, 'Status', 'RepositoryListValue')
def cell(row, col, text)
  return unless text

  val = col.data_type == 'RepositoryListValue' ? RepositoryListItem.find_or_create_by!(repository_column: col, data: text) { |i| i.created_by = i.last_modified_by = U }.id : text
  RepositoryCell.create_with_value!(row, col, val, U)
end
def line(name = uniq('Line')) = RepositoryRow.create!(repository: LINES, name: name, created_by: U, last_modified_by: U)
def parent(child, *parents) = parents.each { |p| RepositoryRowConnection.create!(parent: p, child: child, created_by: U, last_modified_by: U) }
def lot(vials, *parents, passage: nil, owner: nil, status: nil, **rest)
  item(LOTS, vials, **rest).tap { |row| cell(row, PASSAGE, passage); cell(row, OWNER, owner); cell(row, STATUS, status); parent(row, *parents) }
end
FREEZER, RACK2 = %w(FreezerX RackB).map { |n| StorageLocation.create!(name: "QA #{n}", team: TEAM, created_by: U, container: false) }
def box(name, up) = StorageLocation.create!(name: name, team: TEAM, created_by: U, container: true, parent: up, metadata: { display_type: 'grid', dimensions: [10, 10] })
B1 = box('QA Box 3', FREEZER)
B2 = box('QA Box 3', RACK2)
def put(row, box, *positions) = positions.each { |p| StorageLocationRepositoryRow.create!(repository_row: row, storage_location: box, created_by: U, metadata: { position: p }) }
def get(row, client = WEB) = json(client.call(:get, "/obt/vials?id=#{row.id}"))
def owners(group) = group['owners'].map { |o| [o['owner'], o['vials'], o['passages'].map { |p| "#{p['passage']}:#{p['vials']}" }.join(' ')] }

section 'one line, several lots' do
  a = line
  f1 = lot(9, a, passage: 'P12', owner: 'Ana', name: 'QA F1'); put(f1, B1, *(1..9).map { |n| [1, n] })
  f2 = lot(5, a, passage: '12', owner: 'ana', name: 'QA F2'); put(f2, B2, [3, 2], [3, 3], [3, 4], [4, 10])
  lot(3, a, passage: 'p 03', owner: 'Ben', name: 'QA F10', status: 'Hold')
  lot(2, a, passage: 'P12', name: 'QA F9')
  lot(0, a, passage: 'P1', owner: 'Ana'); lot(4, a, passage: 'P12', owner: 'Ana').archive!(U)
  lot(7, a, passage: 'P12', owner: 'Ana', unit: LOTS.ml); lot(nil, a, passage: 'P12', owner: 'Ana')
  res = get(a); g = res['groups'][0]
  check 'one group, total without archived, empty, mL and unentered', res['groups'].size == 1 && g['total'] == '19' && g['uncounted'] == 2, g
  check 'per owner and passage', owners(g) == [['Ana', '14', 'P12:14'], ['Ben', '3', 'P3:3'], ['No owner', '2', 'P12:2']], owners(g)
  check 'on Hold is named', g['owners'][1]['blocked'] == '3 Hold' && g['owners'][0]['blocked'].nil?
  check 'per passage, in number order', g['passages'].map { |p| [p['passage'], p['vials']] } == [%w(P3 3), %w(P12 16)], g['passages']
  lots = g['passages'][1]['lots'].index_by { |l| l['name'] }
  check 'slots with the full path, runs shortened', lots['QA F1']['slots'] == ['QA FreezerX / QA Box 3: A1-A9'] && lots['QA F2']['slots'] == ['QA RackB / QA Box 3: C2-C4, D10'], lots.values.map { |l| l['slots'] }
  check 'vial without a slot', lots['QA F1']['note'].nil? && lots['QA F2']['note'] == '1 without a recorded slot'
  check 'the card has the same', json(WEB.call(:get, "/obt/items/#{a.id}/where_used"))['vials'] == res
  from_lot = get(f1)['groups']
  check 'a lot shows its line, itself marked', from_lot.size == 1 && from_lot[0]['line']['id'] == a.id && from_lot[0]['total'] == '19' &&
                                               from_lot[0]['passages'].flat_map { |p| p['lots'] }.select { |l| l['current'] }.map { |l| l['id'] } == [f1.id]
  check 'by code as in a mention', json(WEB.call(:get, "/obt/vials?key=#{a.id.base62_encode}")) == res
  t = task; assign(t, f2); wait_for { UserAssignment.exists?(assignable: t, user: U) }
  RepositoryStockValue.find(value(f2).id).update_columns(amount: 3)
  low = lot(1, a, passage: 'P12', owner: 'Ana', name: 'QA F0'); RepositoryStockValue.find(value(low).id).update_columns(amount: -2)
  now = get(a)['groups'][0]
  check 'negative stock in no total', now['total'] == '17' && now['passages'].sum { |p| p['vials'].to_i } == 17, now['passages'].map { |p| p['vials'] }
  RepositoryStockValue.find(value(low).id).update_columns(amount: 0)
  check 'fewer in stock than in the boxes: said', get(a)['groups'][0]['passages'][1]['lots'].find { |l| l['name'] == 'QA F2' }['warning'].to_s.include?('boxes show 4, the stock says 3')
end

section 'parents' do
  a, b = line, line
  old = lot(1, a, passage: 'P1', owner: 'Ana'); media = item(inventory, 5)
  new = lot(6, a, old, media, passage: 'P5', owner: 'Ana'); pooled = lot(4, a, b, passage: 'P5', owner: 'Ben')
  check 'thawed lot and media are not lines', get(new)['groups'].map { |g| g['line']['id'] } == [a.id] && get(media).nil?
  two = get(pooled)['groups']
  check 'pooled lot: one group per line, not added up', two.map { |g| [g['line']['id'], g['total']] } == [[a.id, '11'], [b.id, '4']], two.map { |g| g['total'] }
  alone = lot(2, passage: '7', owner: 'Ana')
  check 'lot without a line', get(alone)['groups'].map { |g| [g['line'], g['total']] } == [[nil, '2']]
  alone.archive!(U)
  check 'archived lot without a line: nothing in stock', get(alone)['groups'].map { |g| [g['total'], g['passages']] } == [['0', []]]
  check 'line without lots', get(line)['groups'].map { |g| [g['total'], g['owners']] } == [['0', []]]
end

section 'values and access' do
  check 'passage spellings', ['P12', 'p12', ' 012 ', 'P 12', '12'].map { |x| V.passage(x) }.uniq == ['P12'] && V.passage('P12+3') == 'P12+3' && V.passage(' ') == 'No passage' && V.passage('P0') == 'P0'
  check 'runs', V.runs([[1, 10], [1, 9], [2, 1], [1, 1]]) == 'A1, A9-A10, B1', V.runs([[1, 10], [1, 9], [2, 1], [1, 1]])
  a = line; row = lot(2, a, owner: 'Ana')
  number = column(LOTS.repo, 'passage ', 'RepositoryNumberValue', decimals: 2)
  RepositoryCell.create_with_value!(row, number, 12, U)
  check 'number column, no padding', get(a)['groups'][0]['passages'].map { |p| p['passage'] } == ['P12'], get(a)
  count = lambda do |item|
    n = 0; sub = ActiveSupport::Notifications.subscribe('sql.active_record') { |*, p| n += 1 unless p[:name] == 'SCHEMA' || p[:cached] }
    V.new(RepositoryRow.find(item.id), U).as_json; ActiveSupport::Notifications.unsubscribe(sub); n
  end
  U.permission_team = TEAM
  few = line; one = lot(2, few, passage: 'P1', owner: 'Ana', status: 'Hold'); put(one, B1, [8, 1]); many = line
  25.times { |i| put(lot(2, many, passage: "P#{i}", owner: 'Ana', status: 'Hold'), i.even? ? B1 : B2, [5 + (i / 10), (i % 10) + 1]) }
  count.(few); x, y = count.(few), count.(many)
  check 'same number of queries for 1 and 25 lots', x == y, "#{x} / #{y}"
  LINES.archive!(U)
  check 'archived line inventory: the lot still shows its line', get(one)['groups'].map { |g| g['line']['id'] } == [few.id]
  LINES.restore!(U)
  LOTS.repo.archive!(U)
  check 'archived inventory: not counted', get(few)['groups'][0]['total'] == '0'
  LOTS.repo.restore!(U)
  check 'unknown item, bad code', %w(id=999999999 key=*** id=x).map { |q| WEB.call(:get, "/obt/vials?#{q}").code }.uniq == ['404']
  check 'signed out: no data', Client.new.call(:get, "/obt/vials?id=#{a.id}").code.to_i.between?(300, 499)
end
finish!
