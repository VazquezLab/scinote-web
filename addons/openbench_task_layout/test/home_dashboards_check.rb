# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The Lab and PI views of Home, the quick widget's endpoints and the PI notes. .trial/bin/guards.sh <this file>
# Requests run in this process (so OBT_PI_USER_IDS can change between them), against the same disposable database.
require_relative 'inventory_helpers'

H = OpenbenchTaskLayout::HomeDashboards
Note = OpenbenchTaskLayout::PiNote
Warden.test_mode!
ActionController::Base.allow_forgery_protection = false
ENV.delete('OBT_LAB_MANAGER_EMAIL')

class Visitor
  include Warden::Test::Helpers
  attr_reader :session

  def initialize(user)
    @user = user
    @session = ActionDispatch::Integration::Session.new(Rails.application)
    @session.host!('localhost')
  end

  def call(verb, path, params = nil, json: false)
    login_as(User.find(@user.id), scope: :user)
    options = { headers: { 'Accept' => json ? 'application/json' : 'text/html' } }
    options[:params] = json && params && verb != :get ? params.to_json : params
    options[:headers]['Content-Type'] = 'application/json' if json && verb != :get
    # its own thread: a request resets the per-request state of the thread it runs on, which here would be this script's
    Thread.new { @session.process(verb, path, **options.compact) }.join
    @session.response
  end
  def get(path, **) = call(:get, path, **)
  def json_get(path) = JSON.parse(call(:get, path, json: true).body)
  def post_json(path, body) = call(:post, path, body, json: true)
end

def pi!(*users) = ENV['OBT_PI_USER_IDS'] = users.map { |u| u.respond_to?(:id) ? u.id : u }.join(',')
def rows_of(response, section) = Nokogiri::HTML(response.body).css("[data-obt='#{section}'] tbody tr").map { |tr| tr.css('td').map { |td| td.text.strip } }

PI = member('PI')
MATE = member('Mate')
OWNER = member('Owner', role: UserRole.find_predefined_owner_role)
OTHER_TEAM = Team.create!(name: uniq('Team'), created_by: U)
STRANGER = member('Stranger', team: OTHER_TEAM)
pi!(PI)
V = { pi: Visitor.new(PI), mate: Visitor.new(MATE), owner: Visitor.new(OWNER), admin: Visitor.new(U), stranger: Visitor.new(STRANGER) }

section 'Who is the PI' do
  ENV['OBT_PI_USER_IDS'] = " #{PI.id} , 1abc,-2, 3 4,,x"
  check 'only all-digit ids count', H.pi_ids == [PI.id], H.pi_ids
  note = Note.create!(team_id: TEAM.id, member_id: MATE.id, kind: 'meeting', note_date: Date.current, body: 'QA secret-ish body', author_id: PI.id)
  base = "/obt/home/pi/members/#{MATE.id}"
  routes = [[:get, '/obt/home/pi'], [:get, base], [:post, "#{base}/notes"], [:get, "#{base}/notes/#{note.id}/edit"], [:patch, "#{base}/notes/#{note.id}"], [:delete, "#{base}/notes/#{note.id}"]]
  body = { note: { kind: 'meeting', note_date: Date.current.iso8601, body: 'intruder', lock_version: 0 } }
  blocked = ->(who) { routes.map { |verb, path| V[who].call(verb, path, (body unless verb == :get)).status }.uniq }
  check 'member: 404 on every PI route', blocked.(:mate) == [404], blocked.(:mate)
  check 'team owner who is not listed: 404', blocked.(:owner) == [404], blocked.(:owner)
  check 'another team: 404', blocked.(:stranger) == [404]
  ['', 'abc, ,1x', nil].each do |value|
    value.nil? ? ENV.delete('OBT_PI_USER_IDS') : ENV['OBT_PI_USER_IDS'] = value
    check "env #{value.inspect}: 404 even for the PI", blocked.(:pi) == [404], blocked.(:pi)
  end
  pi!(PI)
  check 'nothing was changed by the refused requests', Note.where(member_id: MATE.id).count == 1 && note.reload.body == 'QA secret-ish body'
  pi!(STRANGER)
  check 'a listed person only sees their own team', V[:stranger].get(base).status == 404 && V[:stranger].get('/obt/home/pi').status == 200
  pi!(PI)
  PI.update!(current_team_id: nil)
  res = V[:pi].get('/obt/home/pi')
  check 'no team selected: the first team is picked, as everywhere in SciNote', res.status == 200
  res = V[:pi].get('/obt/home/pi')
  check 'PI: 200, not cached', res.status == 200 && res.headers['Cache-Control'].include?('no-store'), [res.status, res.headers['Cache-Control']]
  note.destroy!
end

section 'PI notes' do
  base = "/obt/home/pi/members/#{MATE.id}"
  before = Activity.count
  today = OpenbenchTaskLayout::Minus80.today
  res = V[:pi].call(:post, "#{base}/notes", { note: { kind: 'research_goals', note_date: today.iso8601, body: "QA goal zebrafish\n<script>x</script>" } })
  note = Note.last
  check 'create', res.status == 303 && note.member_id == MATE.id && note.team_id == TEAM.id && note.author_id == PI.id, [res.status, note&.attributes]
  V[:pi].call(:post, "#{base}/notes", { note: { kind: 'meeting', note_date: (today - 800).iso8601, body: 'QA old meeting' } })
  page = V[:pi].get(base)
  check 'shown, escaped', page.status == 200 && page.body.include?('QA goal zebrafish') && !page.body.include?('<script>x</script>')
  check 'earlier years collapsed', Nokogiri::HTML(page.body).css('details').text.include?('QA old meeting')
  check 'empty body refused', V[:pi].call(:post, "#{base}/notes", { note: { kind: 'meeting', note_date: today.iso8601, body: ' ' } }).status == 422
  check 'unknown kind refused', V[:pi].call(:post, "#{base}/notes", { note: { kind: 'grades', note_date: today.iso8601, body: 'x' } }).status == 422
  res = V[:pi].call(:patch, "#{base}/notes/#{note.id}", { note: { kind: 'research_goals', note_date: today.iso8601, body: 'QA goal edited', lock_version: note.lock_version } })
  check 'edit', res.status == 303 && note.reload.body == 'QA goal edited'
  res = V[:pi].call(:patch, "#{base}/notes/#{note.id}", { note: { kind: 'research_goals', note_date: today.iso8601, body: 'QA typed in the other tab', lock_version: 0 } })
  check 'stale edit: refused, typed text kept, saved text shown', res.status == 409 && note.reload.body == 'QA goal edited' && res.body.include?('QA typed in the other tab') && res.body.include?('QA goal edited'), res.status
  check 'note of another member not reachable by id', [V[:pi].get("/obt/home/pi/members/#{OWNER.id}/notes/#{note.id}/edit").status,
                                                        V[:pi].call(:delete, "/obt/home/pi/members/#{OWNER.id}/notes/#{note.id}").status] == [404, 404]
  check 'a person outside the team is not a member', V[:pi].get("/obt/home/pi/members/#{STRANGER.id}").status == 404
  other = Note.create!(team_id: OTHER_TEAM.id, member_id: MATE.id, kind: 'meeting', note_date: today, body: 'QA other team', author_id: U.id)
  check 'note of another team not reachable', V[:pi].get("#{base}/notes/#{other.id}/edit").status == 404 && !V[:pi].get(base).body.include?('QA other team')
  check 'no activities', Activity.count == before
  found = V[:admin].get('/search?q=zebrafish').body.include?('QA goal') || V[:admin].call(:get, '/obt/mentions/search?q=zebrafish', json: true).body.include?('QA goal')
  check 'not in search', !found
  check 'delete', V[:pi].call(:delete, "#{base}/notes/#{note.id}").status == 303 && !Note.exists?(note.id)
end

def column(inv, name, type, **extra) = RepositoryColumn.create!(repository: inv.repo, name: name, data_type: type, created_by: U, **extra)
def set(row, col, data) = RepositoryCell.create_with_value!(row, col, data, U)
def monitor(row) = OpenbenchTaskLayout::Monitoring.set!(row, true, U)
def set_amount(row, inv, qty) = value(row).update_data!({ amount: qty, unit_item_id: inv.vial.id, revision: rev(row) }, U)

section 'Lab view' do
  Time.zone = 'UTC'
  RepositoryLedgerRecord.update_all(created_at: 40.days.ago) # the dev data's own usage would fill the top 20
  inv = inventory
  hidden = inventory
  hidden.repo.team_assignments.destroy_all
  hidden.repo.user_assignments.where(user_id: MATE.id).destroy_all
  archived = inventory
  today = OpenbenchTaskLayout::Minus80.today
  expires = column(inv, 'Expires', 'RepositoryDateValue')
  status = column(inv, 'Status', 'RepositoryStatusValue')
  closed = RepositoryStatusItem.create!(repository_column: status, status: 'Closed', icon: 'X', created_by: U, last_modified_by: U)
  opening = column(inv, 'Opening hour', 'RepositoryTimeValue')

  low = item(inv, 10, name: uniq('Low'))
  value(low).update!(low_stock_threshold: 3)
  monitor(low)
  set_amount(low, inv, 2)
  unmonitored = item(inv, 0, name: uniq('Unmonitored'))
  secret = item(hidden, 0, name: uniq('Hidden'))
  monitor(secret)
  gone = item(archived, 0, name: uniq('ArchivedInv'))
  monitor(gone)
  archived.repo.update!(archived: true, archived_by: U, archived_on: Time.current)

  # 4 of 10 used in a task, 1 of them taken back; 2 lowered by editing; a restock is not "removed"
  t = task
  used_row = item(inv, 10, name: uniq('Used'))
  assign(t, used_row)
  consume!(t, used_row, 4)
  consume!(t, used_row, 3)
  set_amount(used_row, inv, 5)
  set_amount(used_row, inv, 8)
  undone = item(inv, 10, name: uniq('Undone'))
  assign(t, undone)
  consume!(t, undone, 2)
  consume!(t, undone, 0)
  old_undone = item(inv, 10, name: uniq('OldUndone'))
  assign(t, old_undone)
  consume!(t, old_undone, 2)
  RepositoryLedgerRecord.where(repository_stock_value_id: value(old_undone).id).update_all(created_at: 40.days.ago)
  consume!(t, old_undone, 0)
  two_units = item(inv, 10, name: uniq('TwoUnits'))
  set_amount(two_units, inv, 9)
  value(two_units).repository_ledger_records.create!(user: U, amount: -5, balance: 0, unit: 'mL', reference: inv.repo)

  soon = item(inv, 1, name: uniq('ExpiresSoon'))
  set(soon, expires, (today + 5).iso8601)
  late = item(inv, 1, name: uniq('ExpiredAlready'))
  set(late, expires, (today - 400).iso8601)
  far = item(inv, 1, name: uniq('ExpiresFar'))
  set(far, expires, (today + 90).iso8601)
  shut = item(inv, 1, name: uniq('ClosedExpired'))
  set(shut, expires, (today - 1).iso8601)
  set(shut, status, closed.id)
  timed = item(inv, 1, name: uniq('TimeOnly'))
  set(timed, opening, '2020-01-01 09:00')
  calibration = column(inv, 'Calibrate by', 'RepositoryDateTimeValue', metadata: { 'reminder_unit' => '86400', 'reminder_value' => '1' })
  due = item(inv, 1, name: uniq('Calibrate'))
  cell = set(due, calibration, "#{today + 2} 10:00")
  HiddenRepositoryCellReminder.create!(repository_cell: cell, user: MATE)

  lab = H::Lab.new(MATE, TEAM)
  MATE.permission_team = TEAM
  names = lab.repositories.map(&:name)
  check 'readable, unarchived inventories only', names.include?(inv.repo.name) && !names.include?(hidden.repo.name) && !names.include?(archived.repo.name), names
  page = V[:mate].get('/obt/home/lab')
  check 'open to a member, not cached', page.status == 200 && page.headers['Cache-Control'].include?('no-store'), page.status
  low_rows = rows_of(page, 'low-stock')
  check 'low stock: the monitored item only', low_rows.any? { |r| r[0] == low.name && r[2] == '2 vial' && r[3] == '3 vial' } && low_rows.none? { |r| [unmonitored.name, secret.name, gone.name].include?(r[0]) }, low_rows
  used_rows = rows_of(page, 'used').to_h { |r| [r[0], r[2..3]] }
  check 'used and lowered separately, a restock not counted', used_rows[used_row.name] == ['3 vial', '2 vial'], used_rows[used_row.name]
  check 'undo nets to zero, also of an older use', !used_rows.key?(undone.name) && !used_rows.key?(old_undone.name), used_rows.keys
  two = rows_of(page, 'used').select { |r| r[0] == two_units.name }.map { |r| r[3] }
  check 'units are not added together', two.sort == ['1 vial', '5 mL'], two
  dates = rows_of(page, 'dates').map { |r| r[2] }
  check 'due dates: overdue and soon, sorted', dates.index(late.name) && dates.index(soon.name) && dates.index(late.name) < dates.index(soon.name), dates
  check 'due dates: far, closed and time-of-day left out', ([far.name, shut.name, timed.name] & dates).empty?, dates
  check 'a dismissed reminder is still listed', dates.include?(due.name), dates
  today_item = item(inv, 1, name: uniq('ExpiresToday'))
  set(today_item, expires, today.iso8601)
  MATE.update!(settings: MATE.settings.merge('time_zone' => 'America/New_York'))
  today_row = rows_of(V[:mate].get('/obt/home/lab'), 'dates').find { |r| r[2] == today_item.name }
  check 'west of UTC: a date keeps its day and is not overdue today', today_row && today_row[0] == today.iso8601, today_row

  # the three "needs action" counts follow the reader's inventories
  counts = -> { H::Lab.new(MATE, TEAM).needs_action }
  whole = -> { OpenbenchTaskLayout::Reports::Audit.new(TEAM).needs_action }
  before = [counts.(), whole.()]
  freezer = StorageLocation.create!(name: uniq('-80 freezer box'), team: TEAM, created_by: U, container: true, metadata: { display_type: 'grid', dimensions: [3, 3] })
  secret_move = column(hidden, 'Move_By', 'RepositoryDateValue')
  cold = item(hidden, 0, name: uniq('HiddenCold'))
  set_amount(cold, hidden, 1)
  set(cold, secret_move, (today - 3).iso8601)
  StorageLocationRepositoryRow.create!(repository_row: cold, storage_location: freezer, metadata: { position: [1, 1] }, created_by: U)
  boxed = item(hidden, nil, name: uniq('HiddenBoxed'))
  StorageLocationRepositoryRow.create!(repository_row: boxed, storage_location: freezer, metadata: { position: [1, 2] }, created_by: U)
  after = [counts.(), whole.()]
  check 'audit counts leave unreadable inventories out', after[0] == before[0] && after[1][:cold] > before[1][:cold], [before, after]
  full = OpenbenchTaskLayout::Reports::Audit.new(TEAM)
  # 9 sections since the ontology work added 'Obsolete ontology terms' (last); points still count the first two only
  check 'weekly check: points and sections as before', full.points == full.sections.first(2).sum { |s| s[:rows].size } &&
    full.sections.size == 9 && full.sections.last[:title] == 'Obsolete ontology terms', full.sections.map { |s| s[:title] }

  if Repository.equipment_booking_enabled?
    booking = lambda do |row, name, **at|
      CalendarEvent.create!(name: name, subject: row, team: TEAM, created_by: U, event_type: 'equipment_booking', event_sub_type: 'maintenance', **at)
    end
    booking.(soon, 'QA timed', start_datetime: 2.days.from_now, end_datetime: 2.days.from_now + 3600)
    booking.(late, 'QA all day', start_date: today + 3, end_date: today + 4)
    booking.(far, 'QA later', start_date: today + 30, end_date: today + 30)
    booking.(secret, 'QA hidden', start_date: today + 1, end_date: today + 1)
    list = rows_of(V[:mate].get('/obt/home/lab'), 'equipment').map { |r| r[3] }
    check 'bookings: next 14 days, readable equipment', (list & ['QA timed', 'QA all day', 'QA later', 'QA hidden']) == ['QA timed', 'QA all day'], list
  end
end

section 'Quick stock update (core endpoints)' do
  inv = inventory
  row = item(inv, 10)
  check 'search without or with a malformed query', [V[:mate].call(:get, '/obt/home/items', json: true), V[:mate].call(:get, '/obt/home/items?q[]=x', json: true)].map(&:status) == [200, 200]
  template = V[:mate].json_get("/obt/home/items/#{row.id.base62_encode}")
  check 'template gives core\'s stock form', template['stock'].values_at('column', 'manageable', 'exists') == [true, true, true] && template['stock']['form_url'].include?('repository_stock_value/edit'), template['stock']
  save = lambda do |operator, change, total, url = nil|
    url ||= URI(V[:mate].json_get(template['stock']['form_url'])['stock_url']).request_uri
    [V[:mate].post_json(url, { operator: operator, change_amount: change, repository_stock_value: { amount: total, unit_item_id: inv.vial.id, comment: 'QA' } }), url]
  end
  { 'add' => %w(5 15), 'remove' => %w(3 12), 'set' => %w(7 7) }.each do |operator, (change, total)|
    before = [RepositoryLedgerRecord.count, Activity.count]
    res, = save.(operator, change, total)
    check "#{operator}: one ledger row, one activity", res.status == 200 && amount(row) == total.to_f && [RepositoryLedgerRecord.count, Activity.count] == before.map { |n| n + 1 }, [res.status, res.body[0, 200]]
  end
  _, url = save.('set', '6', '6')
  res, = save.('set', '9', '9', url)
  check 'stale revision refused', res.status == 409 && amount(row) == 6.0, [res.status, res.body[0, 200]]
  viewer = member('Viewer', role: UserRole.find_predefined_viewer_role)
  inv.repo.team_assignments.update_all(user_role_id: UserRole.find_predefined_viewer_role.id)
  seen = Visitor.new(viewer).json_get("/obt/home/items/#{row.id.base62_encode}")['stock']
  res = Visitor.new(viewer).post_json(URI(stock_url(inv, row)).request_uri, { operator: 'set', change_amount: '1', repository_stock_value: { amount: '1', unit_item_id: inv.vial.id } })
  check 'no stock permission: not offered and refused', seen['manageable'] == false && !seen.key?('form_url') && res.status == 403 && amount(row) == 6.0, [seen, res.status]
  new_row = item(inv, nil)
  inv.repo.team_assignments.update_all(user_role_id: UserRole.find_predefined_normal_user_role.id)
  template = V[:mate].json_get("/obt/home/items/#{new_row.id.base62_encode}")
  res, = save.('set', '4', '4')
  check 'first stock through new.json', template['stock']['form_url'].include?('/new') && res.status == 200 && amount(new_row) == 4.0, [res.status, res.body[0, 200]]
end

section 'Quick add' do
  inv = inventory
  notes = column(inv, 'Vendor', 'RepositoryTextValue')
  size = column(inv, 'Size', 'RepositoryNumberValue')
  kind = column(inv, 'Kind', 'RepositoryListValue')
  option = RepositoryListItem.create!(repository_column: kind, data: 'QA enzyme', created_by: U, last_modified_by: U)
  tags = column(inv, 'Tags', 'RepositoryChecklistValue')
  tag = RepositoryChecklistItem.create!(repository_column: tags, data: 'QA tag', created_by: U, last_modified_by: U)
  expires = column(inv, 'Expires', 'RepositoryDateValue')
  opened = column(inv, 'Opened at', 'RepositoryDateTimeValue')
  status = column(inv, 'Status', 'RepositoryStatusValue')
  available = RepositoryStatusItem.create!(repository_column: status, status: 'Available', icon: 'A', created_by: U, last_modified_by: U)
  owner = column(inv, 'Owner', 'RepositoryTextValue')
  parent = item(inv, 1, name: uniq('Parent'))
  source = item(inv, 5, name: uniq('Source'))
  set(source, notes, 'QA vendor')
  set(source, size, '2.5')
  set(source, kind, option.id)
  set(source, tags, [tag.id])
  set(source, expires, '2030-01-01')
  set(source, status, available.id)
  set(source, owner, 'Somebody else')
  value(source).update!(low_stock_threshold: 2)
  source.parent_connections.create!(parent: parent, created_by: U, last_modified_by: U)
  box = StorageLocation.create!(name: uniq('Box'), team: TEAM, created_by: U, container: true, metadata: { display_type: 'grid', dimensions: [3, 3] })
  StorageLocationRepositoryRow.create!(repository_row: source, storage_location: box, metadata: { position: [1, 1] }, created_by: U)

  template = V[:mate].json_get("/obt/home/items/#{source.id.base62_encode}")
  values = template['values']
  check 'template: values copied', [values[notes.id.to_s], values[size.id.to_s], values[kind.id.to_s], values[tags.id.to_s]] == ['QA vendor', '2.5', option.id, [tag.id]], values
  check 'template: dates, status and Owner not copied', ([expires, status, owner].map { |c| c.id.to_s } & values.keys).empty?, values
  check 'template: unit, threshold, parent, box, no amount', template.values_at('unit_item_id', 'low_stock_threshold', 'box_id') == [inv.vial.id, '2', box.id] && template['parents'].pluck('id') == [parent.id] && !template.key?('amount'), template
  schema = V[:mate].json_get("/obt/home/inventories/#{inv.repo.id}/schema")
  check 'schema: fields without Owner, free slots', schema['columns'].pluck('name') == ['Vendor', 'Size', 'Kind', 'Tags', 'Expires', 'Opened at', 'Status'] && schema['boxes'].find { |b| b['id'] == box.id }['free'].size == 8, schema['columns']
  same = V[:mate].json_get("/obt/home/inventories/#{inv.repo.id}/same_name?name=#{ERB::Util.url_encode(source.name.upcase)}")
  check 'same name reported', same.pluck('code') == [source.code], same

  add = ->(who, **extra) { V[who].post_json('/obt/home/quick_add', { repository_id: inv.repo.id, name: uniq('Added') }.merge(extra)) }
  before = Activity.count
  res = add.(:mate, cells: { notes.id => 'QA vendor edited', size.id => '3', kind.id => option.id, tags.id => [tag.id], opened.id => '2030-02-03T10:15' },
                    stock: { amount: '2', unit_item_id: inv.vial.id, low_stock_threshold: '2' }, parent_ids: [parent.id],
                    location: { storage_location_id: box.id, positions: [[2, 1], [2, 2]] })
  row = RepositoryRow.find_by(id: JSON.parse(res.body)['id'])
  check 'added from a template', res.status == 200 && row, [res.status, res.body[0, 300]]
  cells = row.repository_cells.index_by(&:repository_column_id)
  check 'edited values saved, dates blank, creator is Owner', cells[notes.id].value.data == 'QA vendor edited' && cells[expires.id].nil? && cells[status.id].nil? && cells[owner.id].value.data == MATE.full_name, cells.transform_values { |c| c.value.formatted }
  check 'stock, parent and both slots', amount(row) == 2.0 && row.parent_connections.pluck(:parent_id) == [parent.id] && StorageLocationRepositoryRow.where(repository_row_id: row.id).count == 2
  types = Activity.order(:id).offset(before).map(&:type_of)
  check 'the activities core logs', types.sort == %w(create_item_inventory inventory_item_relationships_linked storage_location_repository_row_created).sort, types
  none = [V[:mate].json_get('/obt/home/items?q=QA%20no%20such%20thing'), V[:mate].json_get("/obt/home/inventories/#{inv.repo.id}/same_name?name=QA%20no%20such%20thing")]
  check 'no match is an empty list', none == [[], []], none
  res = add.(:mate, name: uniq('Brand new'))
  row = RepositoryRow.find_by(id: JSON.parse(res.body)['id'])
  check 'brand new name, empty form', res.status == 200 && row && amount(row).nil?, res.body[0, 200]

  counts = -> { [RepositoryRow.count, Activity.count, StorageLocationRepositoryRow.count, RepositoryRowConnection.count, RepositoryLedgerRecord.count] }
  place = ->(positions) { { storage_location_id: box.id, positions: positions } }
  stock = { amount: '1', unit_item_id: inv.vial.id }
  bad = {
    'location without stock' => { location: place.([[3, 1]]) },
    'taken slot' => { stock: stock, location: place.([[1, 1]]) },
    'slot outside the box' => { stock: stock, location: place.([[9, 9]]) },
    'more slots than vials' => { stock: stock, location: place.([[3, 1], [3, 2]]) },
    'stock without a unit' => { stock: { amount: '1' } },
    'negative amount' => { stock: { amount: '-1', unit_item_id: inv.vial.id } },
    'garbage amount' => { stock: { amount: 'lots', unit_item_id: inv.vial.id } },
    'too many decimals' => { stock: { amount: '1.000000001', unit_item_id: inv.vial.id } },
    'bad number' => { cells: { size.id => 'abc' } },
    'bad date' => { cells: { expires.id => '2030-02-31' } },
    'bad date and time' => { cells: { opened.id => 'soon' } },
    'missing list option' => { cells: { kind.id => 0 } },
    'missing status' => { cells: { status.id => 999_999_999 } },
    'foreign checklist option' => { cells: { tags.id => [999_999_999] } },
    'column of another inventory' => { cells: { inventory.col.id => 'x' } },
    'unknown parent' => { parent_ids: [999_999_999] },
    'no name' => { name: '' },
    'name too long' => { name: 'x' * 300 }
  }
  bad.each do |label, extra|
    before = counts.()
    res = add.(:mate, **extra)
    check "refused, nothing created: #{label}", res.status == 422 && counts.() == before && JSON.parse(res.body)['obt_message'].to_s.end_with?('Nothing was saved.'), [res.status, res.body[0, 200], before, counts.()]
  end
  before = counts.()
  check 'another team\'s person cannot add here', add.(:stranger).status == 404 && counts.() == before
  inv.repo.team_assignments.update_all(user_role_id: UserRole.find_predefined_viewer_role.id)
  res = add.(:mate)
  check 'no create permission: nothing created', res.status == 422 && counts.() == before, [res.status, res.body[0, 200]]
end

section 'Home default' do
  ENV['OBT_LAB_MANAGER_EMAIL'] = " #{MATE.email.upcase} "
  to = ->(who, path) { r = V[who].get(path); [r.status, r.location && URI(r.location).path] }
  check 'PI lands on the PI view', to.(:pi, '/dashboard') == [302, '/obt/home/pi'] && to.(:pi, '/') == [302, '/obt/home/pi'], to.(:pi, '/dashboard')
  check 'lab manager lands on the lab view', to.(:mate, '/dashboard') == [302, '/obt/home/lab'], to.(:mate, '/dashboard')
  check 'everyone else keeps Home', to.(:owner, '/dashboard') == [200, nil]
  check '?home=all and ?team= keep core Home', to.(:pi, '/?home=all') == [200, nil] && to.(:mate, "/dashboard?team=#{TEAM.id}").first != 302 || V[:mate].session.response.location.to_s.exclude?('/obt/')
  tabs = ->(who) { Nokogiri::HTML(V[who].get('/?home=all').body).css('.obt-home-tabs a').map(&:text) }
  check 'tabs: PI tab only for the PI', tabs.(:pi) == %w(Home Lab PI) && tabs.(:owner) == %w(Home Lab), [tabs.(:pi), tabs.(:owner)]
  check 'the lab manager setting grants nothing', V[:mate].get('/obt/home/pi').status == 404
  ENV.delete('OBT_LAB_MANAGER_EMAIL')
  check 'PI page renders with data', V[:pi].get('/obt/home/pi').status == 200
end

section 'PI view' do
  pr = project
  ex = experiment(pr)
  today = OpenbenchTaskLayout::Minus80.today
  [PI, MATE].each do |u|
    [pr, ex].each { |o| UserAssignment.find_or_create_by!(assignable: o, user: u, team: TEAM) { |a| a.user_role = UserRole.find_predefined_owner_role; a.assigned = :manually; a.assigned_by = U } }
  end
  ex.update!(due_date: today - 1, started_at: 3.days.ago)
  t = task(ex)
  t.update!(due_date: 2.days.ago)
  [PI, MATE].each { |u| UserAssignment.find_or_create_by!(assignable: t, user: u, team: TEAM) { |a| a.user_role = UserRole.find_predefined_owner_role; a.assigned = :manually; a.assigned_by = U } }
  UserMyModule.create!(my_module: t, user: MATE, assigned_by: U)
  page = V[:pi].get('/obt/home/pi')
  html = Nokogiri::HTML(page.body)
  check 'overdue experiment and task listed', html.css("[data-obt='experiments']").text.include?(ex.name) && html.css("[data-obt='tasks']").text.include?(t.name), page.status
  project_row = rows_of(page, 'projects').find { |r| r[0] == pr.name }
  check 'project row: experiments and overdue tasks', project_row && project_row[4..5] == ['0 / 1', '1'], project_row
  mate_row = rows_of(page, 'members').find { |r| r[0] == MATE.full_name }
  check 'member row: open and overdue', mate_row && mate_row[1..2] == %w(1 1), mate_row
  check 'no inventory section', html.css("[data-obt='low-stock']").empty?
end

finish!
