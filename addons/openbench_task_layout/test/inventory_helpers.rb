# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Shared by inventory_guards_check.rb and item_mentions_check.rb: assertions, HTTP clients of the running copy, synthetic records.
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
# Uncached: rails runner keeps a query cache, so a repeated query would return its first answer for ever (a job's result never seen).
def wait_for(seconds = 40)
  Timeout.timeout(seconds) { sleep 0.3 until ActiveRecord::Base.uncached { yield } }
  true
rescue Timeout::Error
  false
end

U = User.find_by!(email: 'admin@example.org')
# guards.sh writes the copy's admin password to OBT_PASSWORD_FILE: reuse it, so later scripts in the same copy can still sign in
PASSWORD = (ENV['OBT_PASSWORD_FILE'] && File.exist?(ENV['OBT_PASSWORD_FILE']) ? File.read(ENV['OBT_PASSWORD_FILE']).strip : nil) ||
           (SecureRandom.alphanumeric(20) + 'aA1!')
U.update!(password: PASSWORD)
TEAM = U.teams.first
U.update!(current_team_id: TEAM.id)
WEB = Client.new.sign_in(U.email, PASSWORD)
API = Client.new(U.regenerate_api_key!)
SEQ = Object.new.tap { |o| n = Concurrent::AtomicFixnum.new; o.define_singleton_method(:next) { n.increment } }
# A tag per script run: several checks share one guards copy, and SEQ restarts in each (it also places tasks, so it stays small)
RUN = SecureRandom.alphanumeric(4)
def uniq(text) = "QA #{text} #{RUN}-#{SEQ.next}"

Inv = Struct.new(:repo, :col, :vial, :ml)
def inventory(team: TEAM)
  repo = Repository.create!(name: uniq('Inventory'), team: team, created_by: U)
  # as SciNote's own "new inventory" does: open to every member of the team
  repo.team_assignments.find_or_create_by!(team: team) { |a| a.user_role = UserRole.find_predefined_normal_user_role; a.assigned_by = U; a.assigned = :manually }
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

# A team member (normal user unless role:), signed in by Client.new.sign_in(user.email, PASSWORD). Name made unique unless exact:.
def member(name, role: UserRole.find_predefined_normal_user_role, team: TEAM, exact: false)
  user = User.create!(full_name: exact ? name : uniq(name), initials: 'QA', email: "qa-#{SecureRandom.hex(5)}@example.org", password: PASSWORD,
                      confirmed_at: Time.current, current_team_id: team.id)
  UserAssignment.create!(assignable: team, user: user, user_role: role, assigned: :manually, assigned_by: U)
  user
end
# Runs the blocks at the same instant on their own connections; each block's value, or the exception it raised.
def pair(*blocks)
  barrier = Concurrent::CyclicBarrier.new(blocks.size)
  blocks.map { |b| Thread.new { ActiveRecord::Base.connection_pool.with_connection { barrier.wait; b.call } rescue $! } }.map(&:value)
end
def list_column(inv, name, type = 'RepositoryListValue') = RepositoryColumn.create!(repository: inv.repo, name: name, data_type: type, created_by: U)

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

def finish!
  failed = RESULTS.reject(&:last)
  puts "\n#{RESULTS.size - failed.size}/#{RESULTS.size} passed"
  failed.each { |label, _| puts "FAILED: #{label}" }
  exit(failed.empty? ? 0 : 1)
end
