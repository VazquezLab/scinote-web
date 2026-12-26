# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Inventory guards (stock_gate.rb, stock_guards.rb, stock_consumption.rb, delete_guards.rb, link_history.rb, inventory_import.rb).
# Run only through .trial/bin/guards.sh: consumed test data cannot be deleted again, so it needs a disposable database and file folder.
# Talks HTTP to the running copy (OBT_BASE) and uses the models directly. Any failed assertion => exit 1.
abort 'Run .trial/bin/guards.sh (disposable copies only)' unless ENV['OBT_DISPOSABLE'] == '1' &&
                                                                 ActiveRecord::Base.connection_db_config.database == 'scinote_obt_guards'
require 'net/http'
ActiveRecord::Base.logger = nil
Rails.logger.level = :fatal
ActiveRecord::Base.lease_connection.disable_query_cache! # the running app writes too

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail && !ok ? "  (#{detail.to_s[0, 400]})" : ''}"
end

def section(name)
  puts "\n## #{name}"
  yield
rescue StandardError => e
  check "#{name}: no exception", false, "#{e.class}: #{e.message} @ #{e.backtrace.grep(/addons|app\//).first(3).join(' < ')}"
end

BASE = URI(ENV.fetch('OBT_BASE'))
class Client
  VERBS = { get: Net::HTTP::Get, post: Net::HTTP::Post, put: Net::HTTP::Put, patch: Net::HTTP::Patch, delete: Net::HTTP::Delete }.freeze
  def initialize(api_key = nil)
    @cookies = {}
    @api_key = api_key
    @mutex = Mutex.new
  end

  def call(verb, url, body = nil, form: false)
    uri = URI.join(BASE.to_s, url)
    uri.host = BASE.host
    uri.port = BASE.port
    req = VERBS.fetch(verb).new(uri)
    req['Cookie'] = @mutex.synchronize { @cookies.map { |k, v| "#{k}=#{v}" }.join('; ') }
    req['Accept'] = form ? 'text/html' : 'application/json'
    req['Api-Key'] = @api_key if @api_key
    req['X-CSRF-Token'] = @token if @token
    if form then req.set_form_data(body) if body
    elsif body
      req['Content-Type'] = 'application/json'
      req.body = body.to_json
    end
    res = Net::HTTP.start(uri.host, uri.port, read_timeout: 90) { |http| http.request(req) }
    @mutex.synchronize { Array(res.get_fields('Set-Cookie')).each { |c| n, v = c.split(';').first.split('=', 2); @cookies[n] = v } }
    res
  end

  def sign_in(email, password)
    csrf = ->(html) { html[/<meta name="csrf-token" content="([^"]+)"/, 1] }
    page = call(:get, '/users/sign_in', form: true)
    res = call(:post, '/users/sign_in', { 'authenticity_token' => csrf.call(page.body), 'user[email]' => email, 'user[password]' => password }, form: true)
    raise "sign-in failed #{res.code}" unless res.is_a?(Net::HTTPRedirection)

    @token = csrf.call(call(:get, '/dashboard', form: true).body) or raise 'no CSRF token'
    self
  end
end

def json(res) = (JSON.parse(res.body) rescue {})
def refused?(res, code) = res.code == code.to_s && json(res)['obt_stock_conflict'] == true && json(res)['obt_message'].present?
def wait_for(seconds = 40)
  Timeout.timeout(seconds) { sleep 0.3 until yield }
  true
rescue Timeout::Error
  false
end

U = User.find_by!(email: 'admin@example.org')
PASSWORD = SecureRandom.alphanumeric(20) + 'aA1!'
U.update!(password: PASSWORD)
TEAM = U.teams.first
U.update!(current_team_id: TEAM.id)
WEB = Client.new.sign_in(U.email, PASSWORD)
API = Client.new(U.regenerate_api_key!)
SEQ = Object.new.tap { |o| n = Concurrent::AtomicFixnum.new; o.define_singleton_method(:next) { n.increment } }
def uniq(text) = "QA #{text} #{SEQ.next}"

Inv = Struct.new(:repo, :col, :vial, :ml)
def inventory(team: TEAM)
  repo = Repository.create!(name: uniq('Inventory'), team: team, created_by: U)
  col = RepositoryColumn.create!(repository: repo, name: 'Stock', data_type: 'RepositoryStockValue', created_by: U, metadata: { decimals: '2' })
  vial, ml = %w(vial mL).map { |n| RepositoryStockUnitItem.create!(repository_column: col, data: n, created_by: U, last_modified_by: U) }
  Inv.new(repo, col, vial, ml)
end

def item(inv, amount = 10, name: uniq('Item'), unit: inv.vial)
  row = RepositoryRow.create!(repository: inv.repo, name: name, created_by: U, last_modified_by: U)
  if amount
    RepositoryStockValue.create!(amount: amount, repository_stock_unit_item: unit, created_by: U, last_modified_by: U,
                                 repository_cell_attributes: { repository_row: row, repository_column: inv.col })
  end
  RepositoryRow.find(row.id)
end

def project(team = TEAM) = Project.create!(name: uniq('Project'), team: team, created_by: U)
def experiment(proj) = Experiment.create!(name: uniq('Experiment'), project: proj, created_by: U, last_modified_by: U)
PROJECT = project
EXPERIMENT = experiment(PROJECT)
def task(exp = EXPERIMENT)
  n = SEQ.next
  MyModule.create!(name: "QA Task #{n}", experiment: exp, created_by: U, last_modified_by: U, x: (n % 50) * 32, y: (n / 50) * 32)
end

def assign(tsk, row) = tsk.my_module_repository_rows.create!(repository_row: row, assigned_by: U)
def link(tsk, row) = MyModuleRepositoryRow.find_by(my_module_id: tsk.id, repository_row_id: row.id)
def value(row) = RepositoryRow.find(row.id).repository_stock_value
def amount(row) = value(row)&.amount&.to_f
def rev(row) = OpenbenchTaskLayout::StockGuards.revision(value(row)&.id)
def used(tsk, row) = link(tsk, row)&.stock_consumption&.to_f
def consume!(tsk, row, qty) = link(tsk, row).consume_stock(U, qty, nil, revision: rev(row))
def state(row) = [amount(row), rev(row), MyModuleRepositoryRow.where(repository_row_id: row.id).order(:id).pluck(:id, :stock_consumption),
                  Activity.count, RepositoryLedgerRecord.count]

def consume_url(tsk, inv, row) = json(WEB.call(:get, "/modules/#{tsk.id}/repositories/#{inv.repo.id}/consume_modal?row_id=#{row.id}"))['update_url']
def web_consume(url, qty, comment = nil) = WEB.call(:post, url, { stock_consumption: qty, comment: comment })
def stock_url(inv, row, kind = 'edit')
  json(WEB.call(:get, "/repositories/#{inv.repo.id}/repository_rows/#{row.id}/repository_stock_value/#{kind}"))['stock_url']
end
def web_stock(url, inv, qty, unit: inv.vial, **extra)
  WEB.call(:post, url, { repository_stock_value: { amount: qty, unit_item_id: unit.id, comment: '' }.merge(extra), operator: 'set', change_amount: qty })
end
def item_path(inv, row) = "/api/v1/teams/#{TEAM.id}/inventories/#{inv.repo.id}/items/#{row.id}"
def task_items_path(tsk) = "/api/v1/teams/#{TEAM.id}/projects/#{tsk.experiment.project_id}/experiments/#{tsk.experiment_id}/tasks/#{tsk.id}/items"
def stock_cell(row) = RepositoryCell.find_by(repository_row_id: row.id, value_type: 'RepositoryStockValue')
def rest_cell(inv, row, val)
  cell = stock_cell(row)
  API.call(:patch, "#{item_path(inv, row)}/cells/#{cell.id}",
           { data: { id: cell.id.to_s, type: 'inventory_cells', attributes: { column_id: inv.col.id, value: val } } })
end
def rest_consume(tsk, row, qty, revision)
  attrs = { stock_consumption: qty }
  attrs[:stock_revision] = revision unless revision == :none
  API.call(:patch, "#{task_items_path(tsk)}/#{row.id}", { data: { type: 'inventory_items', id: row.id.to_s, attributes: attrs } })
end
def unchanged(row)
  before = state(row)
  res = yield
  [res, state(row) == before]
end

SHARE_URL = ->(_repo) { '/team_shared_objects/update' }
INV = inventory

section '1. Consume and stock dialogs' do
  row = item(INV); a = task; b = task; [a, b].each { |t| assign(t, row) }
  ua, ub = consume_url(a, INV, row), consume_url(b, INV, row)
  edit = stock_url(INV, row)
  check 'dialogs carry the revision', [ua, ub, edit].all? { |u| u.include?("obt_stock_revision=#{rev(row)}") }, [ua, edit]
  check 'first consume saved', web_consume(ua, '3', 'QA').code == '200' && amount(row) == 7 && used(a, row) == 3
  res, same = unchanged(row) { web_consume(ub, '2', 'QA') }
  check 'stale consume refused, nothing saved, message says the current stock', refused?(res, 409) && same && json(res)['obt_message'].include?('7 vial'), res.body
  res, same = unchanged(row) { web_stock(edit, INV, 20) }
  check 'stale stock dialog refused, nothing saved', refused?(res, 409) && same, res.body
  res, same = unchanged(row) { web_consume(ua, '3') }
  check 'double click on Save: second refused', refused?(res, 409) && same
  e2 = stock_url(INV, row)
  check 'fresh stock dialog saved', web_stock(e2, INV, 20).code == '200' && amount(row) == 20
  res, same = unchanged(row) { web_stock(e2, INV, 20) }
  check 'same value with an old revision refused', refused?(res, 409) && same
  check 'blank consumption means 0', web_consume(consume_url(a, INV, row), '').code == '200' && used(a, row).nil? && amount(row) == 23
  check 'fresh confirmed negative stock still allowed', web_consume(consume_url(a, INV, row), '30').code == '200' && amount(row) == -7
  res, same = unchanged(row) { web_consume(consume_url(a, INV, row), 'abc') }
  check 'text amount refused', refused?(res, 422) && same
  html = item(INV, 5, name: 'QA <i>x</i>'); assign(a, html); u = consume_url(a, INV, html); consume!(a, html, 1)
  res = web_consume(u, '2')
  check 'HTML in names is escaped where pages insert it', json(res)['flash'].include?('&lt;i&gt;') && json(res)['obt_message'].include?('<i>')
end

section '2. First stock value, A-B-A, missing revisions, no ledger' do
  row = item(INV, nil)
  n1, n2 = stock_url(INV, row, 'new'), stock_url(INV, row, 'new')
  check 'first value saved', web_stock(n1, INV, 4).code == '200' && amount(row) == 4
  res, same = unchanged(row) { web_stock(n2, INV, 9) }
  check 'second first-value (dialog) refused', refused?(res, 409) && same, res.body
  row2 = item(INV, nil); n = stock_url(INV, row2, 'new')
  res = API.call(:post, "#{item_path(INV, row2)}/cells", { data: { type: 'inventory_cells', attributes: { column_id: INV.col.id, value: { amount: 6, unit_item_id: INV.vial.id, revision: 'new' } } } })
  check 'first value by REST with revision new', res.code == '201' && amount(row2) == 6, res.body
  res, same = unchanged(row2) { web_stock(n, INV, 9) }
  check 'first value across endpoints refused', refused?(res, 409) && same
  row3 = item(INV, nil)
  res = API.call(:post, "#{item_path(INV, row3)}/cells", { data: { type: 'inventory_cells', attributes: { column_id: INV.col.id, value: { amount: 6, unit_item_id: INV.vial.id } } } })
  check 'REST first value without revision refused', refused?(res, 409) && value(row3).nil?
  row4 = item(INV); old = stock_url(INV, row4)
  web_stock(stock_url(INV, row4), INV, 5); web_stock(stock_url(INV, row4), INV, 10)
  res, same = unchanged(row4) { web_stock(old, INV, 11) }
  check 'A-B-A: old revision refused', refused?(res, 409) && same
  bad = ['', 'abc', '0', '-1'].map { |r| unchanged(row4) { web_stock(old.sub(/obt_stock_revision=\d+/, "obt_stock_revision=#{r}"), INV, 11) } }
  bad << unchanged(row4) { web_stock(old.sub(/[?&]obt_stock_revision=\d+/, ''), INV, 11) }
  check 'blank, text, zero, negative and missing revisions refused', bad.all? { |res, same| refused?(res, 409) && same }, bad.map { |r, s| [r.code, s] }
  row5 = item(INV); value(row5).repository_ledger_records.delete_all
  u = stock_url(INV, row5)
  codes = [web_stock(u, INV, 8).code, web_stock(u, INV, 9).code]
  check 'value without ledger: revision 0 works once', u.include?('revision=0') && codes == %w(200 409) && amount(row5) == 8, [u, codes]
end

section '2b. Column deleted while a dialog is open' do
  inv = inventory; row = item(inv); fresh = item(inv, nil); urls = [stock_url(inv, row), stock_url(inv, fresh, 'new')]; RepositoryColumn.find(inv.col.id).destroy!
  res = urls.map { |u| web_stock(u, inv, 3) }
  check 'both stock dialogs refused', res.all? { |r| refused?(r, 409) }, res.map(&:code)
  cols = "/api/v1/teams/#{TEAM.id}/inventories/#{inv.repo.id}/columns"
  res = API.call(:post, cols, { data: { type: 'inventory_columns', attributes: { name: 'Stock again', data_type: 'stock', metadata: { decimals: 0 } } } })
  check 'REST can create a Stock column', res.code == '201', res.body
end

section '3. REST writers' do
  row = item(INV); t = task; assign(t, row)
  shown = json(API.call(:get, "#{task_items_path(t)}/#{row.id}"))
  check 'REST shows stock_revision and cell revision', shown.dig('data', 'attributes', 'stock_revision') == rev(row) &&
                                                      shown['included'].to_a.any? { |i| i.dig('attributes', 'value', 'revision') == rev(row) }, shown
  r0 = rev(row)
  check 'REST consume with revision', rest_consume(t, row, 2, r0).code == '200' && amount(row) == 8
  outs = [r0, :none, nil, 'x'].map { |r| unchanged(row) { rest_consume(t, row, 3, r) } }
  check 'REST consume old / missing / null / text refused', outs.all? { |res, same| refused?(res, 409) && same }, outs.map { |r, _| r.body }
  check 'REST error body keeps the JSON:API errors list', json(outs[0][0])['errors'][0]['detail'].include?('8 vial')
  outs = [nil, ''].map { |q| unchanged(row) { rest_consume(t, row, q, rev(row)) } }
  outs << unchanged(row) { API.call(:patch, "#{task_items_path(t)}/#{row.id}", { data: { type: 'inventory_items', id: row.id.to_s, attributes: { stock_revision: rev(row), stock_consumption_comment: 'QA' } } }) }
  check 'REST consume without an amount refused, nothing given back', outs.all? { |res, same| refused?(res, 422) && same } && used(t, row) == 2, outs.map { |r, _| r.body }
  outs = [{ revision: rev(row) }, { amount: nil, revision: rev(row) }, { amount: '', revision: rev(row) }].map { |v| unchanged(row) { rest_cell(INV, row, v) } }
  check 'REST cell update without an amount changes nothing', outs.all? { |res, same| !res.code.start_with?('5') && same }, outs.map { |r, same| [r.code, same, r.body.to_s[0, 200]] }
  res, same = unchanged(row) { rest_cell(INV, row, { amount: 9, unit_item_id: INV.vial.id }) }
  check 'REST cell update without revision refused', refused?(res, 409) && same
  res = rest_cell(INV, row, { amount: 9, revision: rev(row) })
  check 'REST cell update; omitted unit is kept', res.code == '200' && amount(row) == 9 && value(row).repository_stock_unit_item_id == INV.vial.id, res.body
  put = lambda do |cells, attrs = {}|
    API.call(:patch, item_path(INV, row), { data: { id: row.id.to_s, type: 'inventory_items', attributes: { name: RepositoryRow.find(row.id).name }.merge(attrs) },
                                            included: cells.map { |v| { id: stock_cell(row).id, type: 'inventory_cells', attributes: { value: v } } } })
  end
  old = rev(row)
  check 'REST item update with revision', put.call([{ amount: 12, revision: old }]).code == '200' && amount(row) == 12
  res, same = unchanged(row) { put.call([{ amount: 12, revision: old }], { name: 'QA renamed' }) }
  check 'REST item update, same value + old revision: name not saved either', refused?(res, 409) && same && RepositoryRow.find(row.id).name != 'QA renamed'
  res, same = unchanged(row) { put.call([{ amount: 1, revision: rev(row) }, { amount: 2, revision: rev(row) }]) }
  check 'same stock cell twice refused', refused?(res, 422) && same
  res = API.call(:patch, item_path(INV, row), { data: { id: row.id.to_s, type: 'inventory_items', attributes: { name: 'QA odd id' } },
                                                included: [{ id: "0#{stock_cell(row).id}", type: 'inventory_cells', attributes: { value: { amount: 12 } } }] })
  check 'differently written cell id is checked too', refused?(res, 409) && RepositoryRow.find(row.id).name != 'QA odd id', res.body
  fresh = API.call(:post, "/api/v1/teams/#{TEAM.id}/inventories/#{INV.repo.id}/items",
                   { data: { type: 'inventory_items', attributes: { name: uniq('REST item') } },
                     included: [{ type: 'inventory_cells', attributes: { column_id: INV.col.id, value: { amount: 3, unit_item_id: INV.vial.id } } }] })
  check 'new REST item gets a starting stock without revision', fresh.code == '201' && amount(RepositoryRow.find(json(fresh)['data']['id'])) == 3, fresh.body
  res = WEB.call(:post, "/repositories/#{INV.repo.id}/repository_rows", { repository_row: { name: uniq('Web item') }, repository_cells: { INV.col.id => { amount: 4, unit_item_id: INV.vial.id } } })
  check 'new web item gets a starting stock', res.code == '200' && RepositoryRow.order(:id).last.repository_stock_value&.amount == 4, res.body
  web_cell = ->(v) { WEB.call(:post, "/repositories/#{INV.repo.id}/repository_rows/#{row.id}/repository_cells/#{INV.col.id}", v) }
  res, same = unchanged(row) { web_cell.call({ value: { amount: 1, unit_item_id: INV.vial.id } }) }
  check 'web cell update without revision refused', refused?(res, 409) && same
  check 'web cell update with revision', web_cell.call({ value: { amount: 13, unit_item_id: INV.vial.id, revision: rev(row) } }).code == '200' && amount(row) == 13
  web_row = ->(v, extra = {}) { WEB.call(:put, "/repositories/#{INV.repo.id}/repository_rows/#{row.id}", { repository_row: { name: 'QA web rename' }, repository_cells: { INV.col.id => v } }.merge(extra)) }
  res, same = unchanged(row) { web_row.call({ amount: 1, unit_item_id: INV.vial.id }) }
  check 'web item update without revision refused, name too', refused?(res, 409) && same && RepositoryRow.find(row.id).name != 'QA web rename', res.body
  check 'web item update with revision', web_row.call({ amount: 14, unit_item_id: INV.vial.id, revision: rev(row) }).code == '200' && amount(row) == 14
  res, same = unchanged(row) { web_row.call('', { obt_stock_revision: rev(row) }) }
  check 'blanking a consumed stock cell refused', refused?(res, 422) && same, res.body
  free = item(INV)
  del = ->(q) { API.call(:delete, "#{item_path(INV, free)}/cells/#{stock_cell(free).id}#{q}") }
  check 'REST cell delete needs the revision', refused?(del.call(''), 409) && del.call("?stock_revision=#{rev(free)}").code == '200' && value(free).nil?
end

section '4. Real concurrency' do
  5.times do |i|
    row = item(INV, 100); ts = Array.new(6) { task.tap { |t| assign(t, row) } }
    urls = ts.map { |t| consume_url(t, INV, row) } + [stock_url(INV, row)]
    codes = urls.map.with_index { |u, n| Thread.new { (n == 6 ? web_stock(u, INV, 50) : web_consume(u, '1')).code } }.map(&:value)
    ledger = value(row).repository_ledger_records.count
    ok = codes.count('200') == 1 && codes.count('409') == 6 && ledger == 2 && [99.0, 50.0].include?(amount(row))
    check "7 saves at once (round #{i + 1}): exactly one wins", ok, [codes, ledger, amount(row)]
  end
  row = item(INV, nil); u = Array.new(4) { stock_url(INV, row, 'new') }
  codes = u.map { |x| Thread.new { web_stock(x, INV, 5).code } }.map(&:value)
  check '4 first values at once: exactly one wins', codes.sort == %w(200 409 409 409) && RepositoryCell.where(repository_row_id: row.id).count == 1, codes
end

section '5. Units' do
  inv = inventory
  row = item(inv)
  res, same = unchanged(row) { web_stock(stock_url(inv, row), inv, 10, unit: inv.ml) }
  check 'changing the unit refused', refused?(res, 422) && same, res.body
  res, same = unchanged(row) { rest_cell(inv, row, { amount: 3, unit_item_id: 999_999_999, revision: rev(row) }) }
  check 'unknown unit refused', refused?(res, 422) && same
  bare = item(inv, 5, unit: nil); r = rev(bare)
  check 'first unit attached without an amount moves the revision',
        rest_cell(inv, bare, { unit_item_id: inv.ml.id, revision: r }).code == '200' && value(bare).repository_stock_unit_item_id == inv.ml.id &&
        rev(bare) != r && amount(bare) == 5 && refused?(rest_cell(inv, bare, { amount: 1, revision: r }), 409)
  units = "/api/v1/teams/#{TEAM.id}/inventories/#{inv.repo.id}/columns/#{inv.col.id}/stock_unit_items"
  res = API.call(:delete, "#{units}/#{inv.vial.id}")
  check 'deleting a used unit refused (REST)', refused?(res, 422) && value(row).repository_stock_unit_item_id == inv.vial.id, res.body
  res = API.call(:patch, "#{units}/#{inv.vial.id}", { data: { id: inv.vial.id.to_s, type: 'inventory_stock_unit_items', attributes: { data: 'tube' } } })
  check 'renaming a used unit refused (REST)', refused?(res, 422) && inv.vial.reload.data == 'vial', res.body
  col_url = "/repositories/#{inv.repo.id}/repository_columns/stock_columns/#{inv.col.id}"
  save_col = ->(name, names) { WEB.call(:put, col_url, { repository_column: { name: name, metadata: { decimals: '1' }, repository_stock_unit_items_attributes: names.map { |n| { data: n } } } }) }
  res = save_col.call('Stock renamed', %w(mL box))
  check 'UI: removing a used unit refused, name and new unit not saved either', refused?(res, 422) && inv.col.reload.name == 'Stock' && inv.col.repository_stock_unit_items.pluck(:data).sort == %w(mL vial), [res.code, res.body, inv.col.name]
  spare = RepositoryStockUnitItem.create!(repository_column: inv.col, data: 'spare', created_by: U, last_modified_by: U)
  check 'unused unit can be deleted', API.call(:delete, "#{units}/#{spare.id}").code == '200'
  check 'UI: column edit without unit loss works', save_col.call('Stock 2', %w(mL vial box)).code == '200' && inv.col.reload.name == 'Stock 2'
end

section '6. Import' do
  inv = inventory
  same_row, diff, blank, bare = item(inv, 5), item(inv, 5), item(inv, 5), item(inv, nil)
  import = lambda do |lines, preview|
    file = Tempfile.new(['qa', '.csv']); file.write((['ID,Name,Stock'] + lines).join("\n")); file.close
    sheet = SpreadsheetParser.open_spreadsheet(File.open(file.path))
    RepositoryImportParser::Importer.new(sheet, { '0' => '0', '1' => '-1', '2' => inv.col.id.to_s }, U, Repository.find(inv.repo.id), true, true, preview).run
  end
  lines = ["#{same_row.code},QA same renamed,5 vial", "#{diff.code},QA diff renamed,6 vial", "#{blank.code},QA blank renamed,", "#{bare.code},QA bare renamed,",
           ',QA import new,7 vial']
  before = [same_row, diff, blank].map { |r| [amount(r), rev(r)] }
  pre = import.call(lines, true)
  status = pre[:changes].to_json.scan(/"import_status":"(\w+)"/).flatten
  statuses = status.presence || pre[:changes][:data].map { |d| d[:attributes].values_at(:import_status, :import_message) }
  check 'preview marks changed and blanked stock invalid', statuses.count('invalid') == 2 && pre.to_json.include?('cannot be changed by import'), pre.to_json
  check 'preview saves nothing', [same_row, diff, blank].map { |r| [amount(r), rev(r)] } == before && !RepositoryRow.exists?(name: 'QA import new')
  real = import.call(lines, false)
  names = [same_row, diff, blank, bare].map { |r| r.reload.name }
  check 'import: same stock row updated, changed and blanked rows skipped whole', names[0] == 'QA same renamed' && names[1] != 'QA diff renamed' && names[2] != 'QA blank renamed' && names[3] == 'QA bare renamed', names
  check 'import never touched existing stock or its ledger', [same_row, diff, blank].map { |r| [amount(r), rev(r)] } == before && value(bare).nil?
  check 'new item got its starting stock', RepositoryRow.find_by(name: 'QA import new', repository: inv.repo)&.repository_stock_value&.amount == 7
  # core's confirmed import counts only cell changes as updated, its preview also name changes
  check 'counts right', real[:created_rows_count] == 1 && real[:updated_rows_count].zero? && pre[:created_rows_count] == 1 && pre[:updated_rows_count] == 2, [real.except(:changes), pre.except(:changes)]
  import.call(["#{bare.code},QA bare 2,3 vial"], false)
  sheet = Tempfile.new(['qa', '.csv']); sheet.write("ID,Name,Stock\n,QA gone 1,1 vial\n,QA gone 2,2 vial"); sheet.close
  gone = inventory
  imp = RepositoryImportParser::Importer.new(SpreadsheetParser.open_spreadsheet(File.open(sheet.path)), { '0' => '0', '1' => '-1', '2' => gone.col.id.to_s }, U, gone.repo, true, true, false)
  first = true
  imp.define_singleton_method(:import_row) { |*a| super(*a).tap { RepositoryColumn.find(gone.col.id).destroy! if first; first = false } }
  res = imp.run
  check 'Stock column deleted during an import: rest skipped, result still returned', res[:status] == :ok && res[:created_rows_count] == 1 && !RepositoryRow.exists?(name: 'QA gone 2'), res.except(:changes)
  gone = inventory; id = gone.col.id; RepositoryColumn.find(id).destroy!
  res = RepositoryImportParser::Importer.new(SpreadsheetParser.open_spreadsheet(File.open(sheet.path)), { '0' => '0', '1' => '-1', '2' => " 0#{id}" }, U, Repository.find(gone.repo.id), true, true, false).run
  check 'Stock column deleted before the import: refused, no items', res[:status] == :error && gone.repo.repository_rows.none?, res
  check 'existing item without stock: value refused', value(bare).nil? && bare.reload.name == 'QA bare renamed'
end

section '7. Unassign' do
  t = task; used_row, free1, free2 = item(INV), item(INV), item(INV)
  [used_row, free1, free2].each { |r| assign(t, r) }; consume!(t, used_row, 2)
  path = "/modules/#{t.id}/repositories/#{INV.repo.id}"
  res = WEB.call(:post, "#{path}/batch_destroy", { rows_to_unassign: [free1.id, used_row.id] })
  check 'batch with one consumed: nothing unassigned, message names it', refused?(res, 422) && link(t, free1) && link(t, used_row) && json(res)['obt_message'].include?("#{used_row.name}: 2 vial"), res.body
  res = WEB.call(:put, path, { rows_to_unassign: [used_row.id] })
  check 'single unassign refused', refused?(res, 422) && link(t, used_row), res.body
  res = API.call(:delete, "#{task_items_path(t)}/#{used_row.id}")
  check 'REST unassign refused', refused?(res, 422) && link(t, used_row), res.body
  down = task; Connection.create!(output_id: t.id, input_id: down.id); [free1, used_row].each { |r| assign(down, r) }; consume!(down, used_row, 1)
  res = WEB.call(:put, path, { rows_to_unassign: [free1.id, used_row.id], downstream: true })
  check 'downstream refused as a whole', refused?(res, 422) && link(t, free1) && link(down, free1), res.body
  res = WEB.call(:post, "#{path}/batch_destroy", { rows_to_unassign: [free1.id, free2.id] })
  act = Activity.where(subject_type: 'MyModule', subject_id: t.id).order(:id).last
  check 'unconsumed batch works and logs the names', res.code == '200' && link(t, free1).nil? && act.values.to_json.include?(free1.name) && act.values.to_json.include?(free2.name), res.body
  consume!(t, used_row, 0)
  check 'after setting to 0: allowed', API.call(:delete, "#{task_items_path(t)}/#{used_row.id}").code == '200' && link(t, used_row).nil?
  other = Team.create!(name: uniq('Team'), created_by: U); shared = inventory; srow = item(shared)
  tt = task(experiment(project(other))); TeamSharedObject.create!(team: other, shared_object: shared.repo, permission_level: :shared_write)
  assign(tt, srow); consume!(tt, srow, 1); acts = Activity.count
  svc = Repositories::MultipleShareUpdateService.call(repository: Repository.find(shared.repo.id), user: U, team: TEAM, team_ids_for_unshare: [other.id])
  check 'refused unshare: link, sharing and activities as before, warning says why', link(tt, srow) && TeamSharedObject.exists?(team: other, shared_object_id: shared.repo.id) && Activity.count == acts && svc.warnings.join.include?('consumed in this task'), svc.warnings
end

section '7b. Sharing' do
  other = Team.create!(name: uniq('Team'), created_by: U); inv = inventory; row = item(inv); tt = task(experiment(project(other)))
  TeamSharedObject.create!(team: other, shared_object: inv.repo, permission_level: :shared_write)
  assign(tt, row); consume!(tt, row, 1); acts = Activity.count
  share = ->(body) { WEB.call(:post, SHARE_URL.call(inv.repo), { object_type: 'Repository', object_id: inv.repo.id, team_share_params: [] }.merge(body)) }
  res = share.call({})
  check 'share dialog: refused unshare says why, nothing changed', refused?(res, 422) && link(tt, row) && TeamSharedObject.exists?(team: other, shared_object_id: inv.repo.id) && Activity.count == acts, [res.code, res.body]
  TeamSharedObject.where(shared_object_id: inv.repo.id).delete_all; Repository.find(inv.repo.id).update_columns(permission_level: Repository.permission_levels[:shared_write])
  res = share.call({})
  check 'share dialog: refused global unshare', refused?(res, 422) && link(tt, row) && Repository.find(inv.repo.id).shared_write?, [res.code, res.body]
  svc = Repositories::MultipleShareUpdateService.call(repository: Repository.find(inv.repo.id), user: U, team: TEAM, shared_with_all: false, shared_permissions_level: 'shared_read')
  check 'older sharing route: refused global unshare becomes a warning', svc.warnings.join.include?('consumed in this task') && Repository.find(inv.repo.id).shared_write?, svc.warnings
  free = inventory; Repository.find(free.repo.id).update_columns(permission_level: Repository.permission_levels[:shared_write])
  bad = 8.times.flat_map do |i|
    a = Thread.new { WEB.call(:post, SHARE_URL.call(free.repo), { object_type: 'Repository', object_id: free.repo.id, team_share_params: [], select_all_teams: i.odd? }).code }
    b = Array.new(3) { Thread.new { WEB.call(:post, "/repositories/#{free.repo.id}/repository_rows", { repository_row: { name: uniq('Race') } }).code } }
    [a, *b].map(&:value)
  end.reject { |c| c.start_with?('2') }
  check 'sharing changes and item creation at once: no deadlock', bad.empty?, bad
  bare = Repository.create!(name: uniq('Inventory'), team: TEAM, created_by: U)
  codes = Array.new(5) { |i| Thread.new { WEB.call(:post, "/repositories/#{bare.id}/repository_columns/stock_columns", { repository_column: { name: "S#{i}", metadata: { decimals: '0' }, repository_stock_unit_items_attributes: [{ data: 'vial' }] } }).code } }.map(&:value)
  check '5 Stock columns created at once: one', codes.count('201') == 1 && bare.repository_columns.count == 1, codes
end

section '8. Protocol replace' do
  source = Protocol.new(name: uniq('Template'), team: TEAM, protocol_type: :in_repository_draft, added_by: U); source.save!
  t = task; consumed, free, fresh = item(INV), item(INV), item(INV)
  [consumed, free].each { |r| assign(t, r) }; consume!(t, consumed, 2)
  [consumed, fresh].each { |r| source.protocol_repository_rows.create!(repository_row: r) }
  source.steps.create!(name: 'QA step', position: 0, user: U, completed: false, last_modified_by: U)
  source.update!(protocol_type: :in_repository_published_original, published_by: U, published_on: Time.current)
  keep = link(t, consumed).id
  res = WEB.call(:post, "/protocols/#{t.protocol.id}/load_from_repository", { source_id: source.id, load_mode: 'replace' })
  rows = t.reload.repository_rows.pluck(:id).sort
  check 'replace over HTTP: consumed kept, unconsumed removed, new added once', res.code == '200' && rows == [consumed.id, fresh.id].sort && link(t, consumed).id == keep && used(t, consumed) == 2 && amount(consumed) == 8, [res.code, res.body, rows]
  assign(t, free); proto = MyModule.find(t.id).protocol
  proto.my_module.my_module_repository_rows.load; proto.my_module.repository_rows.load
  Protocol.transaction { proto.load_from_repository(source, U, 'replace') }
  rows = MyModule.find(t.id).repository_rows.pluck(:id).sort
  check 'replace with associations already loaded', rows == [consumed.id, fresh.id].sort && link(t, consumed).id == keep, rows
  Protocol.find(proto.id).update_columns(updated_at: 1.minute.from_now) # core offers revert only for a changed copy
  res = WEB.call(:post, "/protocols/#{t.protocol.id}/revert", {})
  check 'revert keeps consumed items', res.code == '200' && link(t, consumed)&.id == keep, res.body
end

section '9. Delete' do
  make = lambda do |mode, exp = EXPERIMENT, inv = inventory|
    row = item(inv); t = task(exp); assign(t, row)
    if mode != :never
      consume!(t, row, 2)
      if mode == :zeroed
        consume!(t, row, 0); link(t, row).destroy!
      end
    end
    [inv, row, t]
  end
  %i(consumed zeroed).each do |mode|
    inv, row, t = make.call(mode); extra = item(inv)
    [row, extra].each { |r| r.archive!(U) }
    acts = Activity.count
    res = WEB.call(:post, "/repositories/#{inv.repo.id}/delete_records", { selected_rows: [extra.id, row.id] })
    check "#{mode}: selection with one protected item deletes nothing", refused?(res, 422) && RepositoryRow.exists?(extra.id) && Activity.count == acts && json(res)['obt_message'].include?(row.name), res.body
    check "#{mode}: REST item delete refused", refused?(API.call(:delete, item_path(inv, row)), 422) && RepositoryRow.exists?(row.id)
    res = WEB.call(:delete, "/repositories/#{inv.repo.id}/repository_columns/#{inv.col.id}")
    check "#{mode}: Stock column delete refused, consumption untouched", refused?(res, 422) && RepositoryColumn.exists?(inv.col.id) && (mode == :zeroed || used(t, row) == 2), res.body
    check "#{mode}: REST column delete refused", refused?(API.call(:delete, "/api/v1/teams/#{TEAM.id}/inventories/#{inv.repo.id}/columns/#{inv.col.id}"), 422)
    inv.repo.archive!(U); acts = Activity.count
    res = WEB.call(:delete, "/repositories/#{inv.repo.id}")
    check "#{mode}: inventory delete refused, no activity", refused?(res, 422) && Repository.exists?(inv.repo.id) && Activity.count == acts, res.body
    check "#{mode}: REST inventory delete refused", refused?(API.call(:delete, "/api/v1/teams/#{TEAM.id}/inventories/#{inv.repo.id}"), 422) && Repository.exists?(inv.repo.id)
    exp = experiment(project); _, _, t2 = make.call(mode, exp)
    outcomes = [t2, exp, exp.project].map { |r| r.class.find(r.id).destroy && :deleted rescue $!.class.name.demodulize }
    check "#{mode}: task, experiment, project delete refused", outcomes == %w(Refused Refused Refused) && MyModule.exists?(t2.id), outcomes
  end
  inv, row, = make.call(:never); row.archive!(U)
  res = WEB.call(:post, "/repositories/#{inv.repo.id}/delete_records", { selected_rows: [row.id] })
  check 'never-consumed item can be deleted', res.code == '200' && !RepositoryRow.exists?(row.id), res.body
  inv.repo.archive!(U)
  res = WEB.call(:delete, "/repositories/#{inv.repo.id}")
  check 'never-consumed inventory deleted by the job', res.code == '200' && wait_for { RepositoryBase.unscoped.where(id: inv.repo.id).none? }, res.body
  # consumed between the discard and the job (cannot happen through the guards: the row is written directly)
  inv, row, t = make.call(:never); repo = Repository.find(inv.repo.id); repo.discard
  link(t, row).update_columns(stock_consumption: 1)
  repo.destroy_discarded_without_delay(U.id)
  check 'job finds history: inventory restored', Repository.exists?(inv.repo.id) && RepositoryRow.exists?(row.id)
  inv, row, t = make.call(:never); held = link(t, row); inv.repo.discard
  err = held.consume_stock(U, 1, nil, revision: rev(row)) && nil rescue $!
  err2 = task.my_module_repository_rows.create!(repository_row: row, assigned_by: U) && nil rescue $!
  check 'no consumption or assignment in a discarded inventory', [err, err2].all?(OpenbenchTaskLayout::StockGate::StaleStock), [err, err2]
  _, row, t = make.call(:consumed)
  snap = RepositorySnapshot.create_preliminary!(row.repository, t, U)
  Repositories::SnapshotProvisioningService.call(repository_snapshot: snap)
  snap = RepositorySnapshot.find(snap.id)
  check 'snapshot of consumed stock can be made and deleted', snap.repository_rows.count == 1 && snap.destroy && !RepositoryBase.unscoped.exists?(snap.id)
end

section '10. Files survive a refused or failed change' do
  inv = inventory; fcol = RepositoryColumn.create!(repository: inv.repo, name: 'File', data_type: 'RepositoryAssetValue', created_by: U)
  row = item(inv)
  data = ->(t) { { file_name: 'qa.txt', file_data: Base64.strict_encode64(t) } }
  RepositoryCell.create_with_value!(row, fcol, data.call('one').with_indifferent_access, U)
  asset = row.repository_cells.find_by(repository_column: fcol).value.asset
  asset.file_pdf_preview.attach(io: StringIO.new('%PDF-1.4 qa'), filename: 'p.pdf'); blob = asset.file_pdf_preview.blob
  fcell = row.repository_cells.find_by(repository_column: fcol)
  put = lambda do |name, stock|
    API.call(:patch, item_path(inv, row), { data: { id: row.id.to_s, type: 'inventory_items', attributes: { name: name } },
                                            included: [{ id: fcell.id, type: 'inventory_cells', attributes: { value: data.call('two') } }] +
                                                      stock.map { |v| { id: stock_cell(row).id, type: 'inventory_cells', attributes: { value: v } } } })
  end
  alive = -> { Asset.find(asset.id).file_pdf_preview.attached? && blob.service.exist?(blob.key) }
  codes = [put.call('QA f', [{ amount: 1, revision: '1' }]), put.call('QA f', [{ amount: 1, revision: rev(row) }] * 2), put.call('', [])].map(&:code)
  check 'old revision, duplicate cell, invalid name: preview file kept', alive.call && codes == %w(409 422 400), codes
  check 'successful change removes the old preview', put.call('QA f', [{ amount: 1, revision: rev(row) }]).code == '200' && !blob.service.exist?(blob.key)
  team = Team.create!(name: uniq('Cleanup team'), created_by: U); tinv = inventory(team: team)
  tcol = RepositoryColumn.create!(repository: tinv.repo, name: 'File', data_type: 'RepositoryAssetValue', created_by: U); trow = item(tinv)
  RepositoryCell.create_with_value!(trow, tcol, data.call('keep').with_indifferent_access, U)
  tblob = trow.repository_cells.find_by(repository_column: tcol).value.asset.file.blob
  tt = task(experiment(project(team))); assign(tt, trow)
  quiet = lambda do |&block|
    old = $stdout.dup
    $stdout.reopen(File::NULL)
    block.call
  ensure
    $stdout.reopen(old)
    ActiveRecord::Base.logger = nil
  end
  consume!(tt, trow, 1)
  err = nil; quiet.call { UserDataDeletion.delete_team_data(Team.find(team.id)) rescue err = $! }
  check 'team clean-up with history refused before anything', err.is_a?(OpenbenchTaskLayout::StockGate::Refused) && tblob.service.exist?(tblob.key) && Repository.exists?(tinv.repo.id), err
  team2 = Team.create!(name: uniq('Cleanup team'), created_by: U); i2 = inventory(team: team2)
  c2 = RepositoryColumn.create!(repository: i2.repo, name: 'File', data_type: 'RepositoryAssetValue', created_by: U); r2 = item(i2)
  RepositoryCell.create_with_value!(r2, c2, data.call('keep').with_indifferent_access, U); assign(task(experiment(project(team2))), r2)
  b2 = r2.repository_cells.find_by(repository_column: c2).value.asset.file.blob
  history = OpenbenchTaskLayout::LinkHistory.singleton_class
  history.alias_method(:qa_insert, :insert); history.define_method(:insert) { |*| raise 'QA forced failure' }
  err = nil; quiet.call { UserDataDeletion.delete_team_data(Team.find(team2.id)) rescue err = $! }
  history.alias_method(:insert, :qa_insert)
  check 'failure half way through team clean-up keeps every file', err&.message == 'QA forced failure' && b2.service.exist?(b2.key) && Repository.exists?(i2.repo.id), err
end

section '11. Link history' do
  log = OpenbenchTaskLayout::LinkHistory
  of = ->(row) { log.where(item_id: row.id).order(:id) }
  t = task; web, rest, stale, back = Array.new(4) { item(INV) }
  [web, rest, stale, back].each { |r| assign(t, r) }
  WEB.call(:post, "/modules/#{t.id}/repositories/#{INV.repo.id}/batch_destroy", { rows_to_unassign: [web.id] })
  API.call(:delete, "#{task_items_path(t)}/#{rest.id}")
  got = [web, rest].map { |r| of.call(r).pluck(:source, :user_id, :task_name, :item_name, :inventory_name, :consumption) }
  want = [[['web', U.id, t.name, web.name, INV.repo.name, 0]], [['rest', U.id, t.name, rest.name, INV.repo.name, 0]]]
  check 'web and REST removals: one row each, right user and source', got == want, got
  consume!(t, stale, 2); old1, old2 = link(t, stale), link(t, stale); consume!(t, stale, 0)
  old1.destroy!; old2.destroy rescue $!
  check 'stale object: recorded as 0, second removal adds nothing', of.call(stale).pluck(:consumption) == [0], of.call(stale).to_a
  MyModuleRepositoryRow.transaction { link(t, back).destroy!; raise ActiveRecord::Rollback }
  check 'rolled back removal leaves no row', of.call(back).none? && link(t, back)
  objs = Array.new(4) { link(t, back) }
  objs.map { |o| Thread.new { ActiveRecord::Base.connection_pool.with_connection { o.destroy } rescue $! } }.each(&:join)
  check '4 removals of one link at once: one row', of.call(back).count == 1
  parent, child = item(INV), item(INV)
  conn = RepositoryRowConnection.create!(parent: parent, child: child, created_by: U, last_modified_by: U)
  res = WEB.call(:delete, "/repositories/#{INV.repo.id}/repository_rows/#{child.id}/repository_row_connections/#{conn.id}")
  check 'parent-child removal recorded', of.call(parent).pluck(:kind, :child_item_id, :source) == [['parent_child', child.id, 'web']], [res.code, of.call(parent).to_a]
  conn = RepositoryRowConnection.create!(parent: parent, child: child, created_by: U, last_modified_by: U)
  res = API.call(:delete, "/api/v2/teams/#{TEAM.id}/inventories/#{INV.repo.id}/items/#{parent.id}/child_relationships/#{conn.id}")
  check 'REST v2 removal recorded', of.call(parent).last.source == 'rest' && of.call(parent).count == 2, res.body
  inv = inventory; r = item(inv); assign(task, r); inv.repo.archive!(U)
  WEB.call(:delete, "/repositories/#{inv.repo.id}")
  check 'cascade from the inventory job: recorded with its user', wait_for { of.call(r).exists? } && of.call(r).pluck(:source, :user_id) == [['job', U.id]], of.call(r).to_a
  tt = task; late = item(INV); tt.my_module_repository_rows.load; assign(MyModule.find(tt.id), late); tt.destroy!
  check 'link added after the task was loaded is removed and recorded', of.call(late).count == 1 && MyModuleRepositoryRow.where(repository_row_id: late.id).none?
  row = log.last
  check 'history rows cannot be changed or destroyed', [-> { row.update!(item_name: 'x') }, -> { row.destroy }].all? { |c| c.call && false rescue $!.is_a?(ActiveRecord::ReadOnlyRecord) }
  scan = Dir[Rails.root.join('{app,lib}/**/*.rb')].reject { |f| f.include?('/addons/') }.flat_map { |f| File.readlines(f).grep(/delete_all/).grep(/MyModuleRepositoryRow|my_module_repository_rows|RepositoryRowConnection|_connections/) }
  check 'core still removes these links with callbacks only', scan.empty?, scan
end

section '12. Unchanged' do
  before = RepositoryLedgerRecord.where(reference_type: 'MyModuleRepositoryRow').count
  t = task; row = item(INV); assign(t, row); consume!(t, row, 1)
  dup = RepositoryActions::DuplicateRows.new(U, INV.repo, [row.id]); dup.call
  copy = RepositoryRow.where(repository: INV.repo).order(:id).last
  check 'item duplication works', dup.number_of_duplicated_items == 1 && copy.id != row.id, copy.name
  check 'only the real consumption wrote a consumption record', RepositoryLedgerRecord.where(reference_type: 'MyModuleRepositoryRow').count == before + 1
  twin = Repository.find(INV.repo.id).copy(U, uniq('Copied inventory'))
  check 'inventory copy keeps the Stock column and units', twin && twin.repository_stock_column.repository_stock_unit_items.pluck(:data).sort == %w(mL vial)
  clone = t.deep_clone(U)
  check 'task copy finishes in the worker; as in core it takes no items along', wait_for { clone.reload.provisioning_status.to_s != 'in_progress' } && link(clone, row).nil? && amount(row) == 9, clone.provisioning_status
  kept = Protocol.new(name: uniq('From task'), team: TEAM, added_by: U, protocol_type: :in_repository_draft)
  Protocol.transaction { t.protocol.copy_to_repository(kept, U, include_assigned_rows: true) }
  check 'task protocol saved as template with its items', kept.persisted? && kept.protocol_repository_rows.pluck(:repository_row_id) == [row.id]
  check 'copies wrote no consumption record', RepositoryLedgerRecord.where(reference_type: 'MyModuleRepositoryRow').count == before + 1
  threshold = rest_cell(INV, row, { low_stock_threshold: 2, amount: '' })
  check 'threshold alone needs no revision (REST: core ignores it as before)', %w(200 204).include?(threshold.code), threshold.body
  err = link(t, row).update!(stock_consumption: 5) && nil rescue $!
  check 'consumption cannot be written around Consume', err.is_a?(OpenbenchTaskLayout::StockGate::Refused) && used(t, row) == 1
end

failed = RESULTS.reject(&:last)
puts "\n#{RESULTS.size - failed.size}/#{RESULTS.size} passed"
failed.each { |label, _| puts "FAILED: #{label}" }
exit(failed.empty? ? 0 : 1)
