# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Stale Consume dialogs on Assigned Items (lib/openbench_task_layout/stock_consumption.rb).
# Run: OBT_BASE=http://<host>:3000 OBT_PASSWORD_FILE=<file with the admin password> \
#        .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/stock_consumption_check.rb
# Talks HTTP to the RUNNING app (OBT_BASE) as admin@example.org (the password is read from the file, never printed), so requests
# really run concurrently in Puma. Creates a disposable synthetic inventory, project and two tasks in the app's database and
# deletes them afterwards. Any failed assertion => exit 1.
require 'net/http'
ActiveRecord::Base.logger = nil

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end

BASE = URI(ENV.fetch('OBT_BASE', 'http://127.0.0.1:3000'))
PASSWORD_FILE = ENV.fetch('OBT_PASSWORD_FILE') { abort 'set OBT_PASSWORD_FILE' }

# Minimal cookie-keeping HTTP client (one per "browser"); thread-safe enough for one request per thread.
class Client
  def initialize
    @cookies = {}
    @mutex = Mutex.new
  end

  def request(method, path, body: nil, json: false, headers: {})
    uri = URI.join(BASE.to_s, path)
    req = (method == :get ? Net::HTTP::Get : Net::HTTP::Post).new(uri)
    req['Cookie'] = @mutex.synchronize { @cookies.map { |k, v| "#{k}=#{v}" }.join('; ') }
    req['Accept'] = json ? 'application/json' : 'text/html'
    headers.each { |k, v| req[k] = v }
    if body
      if json
        req['Content-Type'] = 'application/json'
        req.body = body.to_json
      else
        req.set_form_data(body)
      end
    end
    res = Net::HTTP.start(uri.host, uri.port, read_timeout: 60) { |http| http.request(req) }
    @mutex.synchronize do
      Array(res.get_fields('Set-Cookie')).each do |c|
        name, value = c.split(';').first.split('=', 2)
        @cookies[name] = value
      end
    end
    res
  end

  def csrf(html)
    html[/<meta name="csrf-token" content="([^"]+)"/, 1]
  end

  def sign_in(email)
    page = request(:get, '/users/sign_in')
    res = request(:post, '/users/sign_in', body: { 'authenticity_token' => csrf(page.body), 'user[email]' => email,
                                                   'user[password]' => File.read(PASSWORD_FILE).strip })
    raise 'sign-in failed' unless res.is_a?(Net::HTTPRedirection) && !res['Location'].to_s.include?('sign_in')

    @token = csrf(request(:get, '/dashboard').body) or raise 'no CSRF token after sign-in'
  end

  def post_json(path, body)
    request(:post, path, body: body, json: true, headers: { 'X-CSRF-Token' => @token })
  end
end

admin = User.find_by!(email: 'admin@example.org')
team = admin.teams.first
stamp = Time.now.to_i
repo = project = nil
begin
  repo = Repository.create!(name: "OBT QA Stock Guard #{stamp}", team: team, created_by: admin)
  col = RepositoryColumn.create!(repository: repo, name: 'QA Stock', data_type: 'RepositoryStockValue', created_by: admin,
                                 metadata: { decimals: '2' })
  ml = RepositoryStockUnitItem.create!(repository_column: col, data: 'mL', created_by: admin, last_modified_by: admin)
  vial = RepositoryStockUnitItem.create!(repository_column: col, data: 'QA vial', created_by: admin, last_modified_by: admin)
  item = RepositoryRow.create!(repository: repo, name: 'QA Beta <i>', created_by: admin, last_modified_by: admin)
  sv = RepositoryStockValue.create!(amount: 1.25, repository_stock_unit_item: ml, created_by: admin, last_modified_by: admin,
                                    repository_cell_attributes: { repository_row: item, repository_column: col })
  project = Project.create!(name: "OBT QA Stock Guard #{stamp}", team: team, created_by: admin)
  exp = Experiment.create!(name: 'OBT QA Stock Guard', project: project, created_by: admin, last_modified_by: admin)
  task_a, task_b = %w(A B).each_with_index.map do |n, i|
    t = MyModule.create!(name: "OBT QA Stock Guard #{n}", experiment: exp, created_by: admin, last_modified_by: admin, x: i * 32, y: 0)
    t.my_module_repository_rows.create!(repository_row: item, assigned_by: admin)
    t
  end
  mrr = ->(task) { MyModuleRepositoryRow.find_by!(my_module: task, repository_row: item) }

  reset = lambda do |stock = 1.25, a: nil, b: nil|
    sv.reload.update_columns(amount: stock, repository_stock_unit_item_id: ml.id)
    mrr.call(task_a).update_columns(stock_consumption: a, repository_stock_unit_item_id: ml.id)
    mrr.call(task_b).update_columns(stock_consumption: b, repository_stock_unit_item_id: ml.id)
  end
  stock = -> { sv.reload.amount.to_d }
  used = ->(task) { mrr.call(task).stock_consumption&.to_d }
  ledger = -> { RepositoryLedgerRecord.where(repository_stock_value_id: sv.id).count }

  web = Client.new
  web.sign_in(admin.email)
  modal = lambda do |task|
    res = web.request(:get, "/modules/#{task.id}/repositories/#{repo.id}/consume_modal?row_id=#{item.id}", json: true)
    raise "consume_modal #{res.code}" unless res.code == '200'

    JSON.parse(res.body)
  end
  save = ->(url, amount, comment = nil) { web.post_json(url, { stock_consumption: amount, comment: comment }) }

  # 0. The dialog's JSON keeps core's keys; the save URL carries the snapshot.
  reset.call
  m = modal.call(task_a)
  check 'consume_modal keeps core keys', %w(stock_consumption name unit formatted_stock_consumption decimals initial_stock
                                            formatted_stock update_url).all? { |k| m.key?(k) }, m.keys.inspect
  check 'update_url carries the snapshot', m['update_url'].include?('obt_seen_stock=1.25') &&
                                           m['update_url'].include?('obt_seen_consumption=0.0') &&
                                           m['update_url'].include?("module_row_id=#{mrr.call(task_a).id}"), m['update_url']

  # 1. The report: both dialogs open at 1.25 mL, both save 1.25 mL.
  reset.call
  ua = modal.call(task_a)['update_url']
  ub = modal.call(task_b)['update_url']
  l0 = ledger.call
  ra = save.call(ua, '1.25')
  rb = save.call(ub, '1.25', 'QA comment')
  body = JSON.parse(rb.body) rescue {}
  check 'stale second save refused (409, marked, clear message)',
        ra.code == '200' && rb.code == '409' && body['obt_stock_conflict'] == true &&
        body['message'].to_s.include?('now 0 mL') && body['message'].include?('QA Beta <i>'), "#{ra.code}/#{rb.code} #{body}"
  check 'nothing saved for the refused save', stock.call == 0 && used.call(task_b).nil? && ledger.call == l0 + 1,
        "stock #{stock.call} b #{used.call(task_b).inspect} ledger +#{ledger.call - l0}"

  # 2. Fresh dialog going negative: the server leaves it to core's client warning (the confirmed save goes through).
  ub = modal.call(task_b)['update_url']
  r = save.call(ub, '1.25')
  check 'fresh confirmed negative save (stored consumption nil) accepted', r.code == '200' && stock.call == -1.25 &&
                                                                           used.call(task_b) == 1.25, "#{r.code} #{stock.call}"

  # 3. Stale but stays non-negative: core behaviour (no warning needed).
  reset.call
  ua = modal.call(task_a)['update_url']
  ub = modal.call(task_b)['update_url']
  codes = [save.call(ua, '0.5').code, save.call(ub, '0.5').code]
  check 'stale non-negative saves accepted', codes == %w(200 200) && stock.call == 0.25, "#{codes} #{stock.call}"

  # 4. Same task: an untouched stale form posts its OLD absolute amount after another tab raised it (negative delta) -> saved.
  reset.call(0.75, a: 0.5)
  old_url = modal.call(task_a)['update_url']
  new_url = modal.call(task_a)['update_url']
  r1 = save.call(new_url, '2')
  r2 = save.call(old_url, '0.5', 'QA comment only')
  check 'same task: stale old amount (decrease) accepted', r1.code == '200' && r2.code == '200' && used.call(task_a) == 0.5 &&
                                                           stock.call == 0.75, "#{r1.code}/#{r2.code} #{used.call(task_a)} #{stock.call}"

  # 5. Same task: stale request posting the newly stored amount -> zero delta, no stock change.
  reset.call(0.75, a: 0.5)
  old_url = modal.call(task_a)['update_url']
  new_url = modal.call(task_a)['update_url']
  save.call(new_url, '3')
  l0 = ledger.call
  r = save.call(old_url, '3', 'QA same amount')
  check 'same task: stale zero-delta save accepted, no stock change', r.code == '200' && stock.call == -1.75 && ledger.call == l0,
        "#{r.code} #{stock.call}"

  # 6. Same task: stale form whose absolute amount is now an increase that goes negative -> refused.
  reset.call
  old_url = modal.call(task_a)['update_url']
  new_url = modal.call(task_a)['update_url']
  save.call(new_url, '1')
  r = save.call(old_url, '1.5')
  check 'same task: stale increase into negative refused', r.code == '409' && used.call(task_a) == 1 && stock.call == 0.25,
        "#{r.code} #{used.call(task_a)} #{stock.call}"

  # 7. Same task: stale apparent decrease that is a real decrease -> saved.
  reset.call
  old_url = modal.call(task_a)['update_url']
  new_url = modal.call(task_a)['update_url']
  save.call(new_url, '2')
  r = save.call(old_url, '1')
  check 'same task: stale real decrease accepted', r.code == '200' && used.call(task_a) == 1 && stock.call == 0.25,
        "#{r.code} #{used.call(task_a)} #{stock.call}"

  # 8. Inventory edit between dialog load and save (core's inventory stock edit path).
  reset.call
  ua = modal.call(task_a)['update_url']
  sv.reload.update_data!({ amount: '0.5', unit_item_id: ml.id }, admin)
  check 'inventory stock edit still works', stock.call == 0.5
  r = save.call(ua, '1')
  check 'save after an inventory edit that makes it negative refused', r.code == '409' && used.call(task_a).nil? && stock.call == 0.5,
        "#{r.code} #{stock.call}"
  r = save.call(ua, '0.25')
  check 'save after an inventory edit that stays non-negative accepted', r.code == '200' && stock.call == 0.25, "#{r.code} #{stock.call}"

  # 9. Malformed / half snapshots and amounts -> 422, nothing saved.
  reset.call
  url = modal.call(task_a)['update_url']
  bad = [
    [url.sub(/obt_seen_stock=[^&]+/, 'obt_seen_stock=abc'), '1'],
    [url.sub(/&?obt_seen_consumption=[^&]+/, ''), '1'],
    [url.sub(/obt_seen_stock=[^&]+/, 'obt_seen_stock=Infinity'), '1'],
    [url, 'abc'],
    [url, 'Infinity']
  ].map { |u, amount| save.call(u, amount) }
  # both snapshot keys present but null (JSON body), no snapshot in the URL
  bad << web.post_json(url.gsub(/&?obt_seen_(stock|consumption)=[^&]+/, ''),
                       { stock_consumption: '1', obt_seen_stock: nil, obt_seen_consumption: nil })
  check 'malformed snapshot / amount -> 422 marked', bad.all? { |x| x.code == '422' && JSON.parse(x.body)['obt_stock_conflict'] },
        bad.map(&:code).inspect
  check 'nothing saved for 422s', stock.call == 1.25 && used.call(task_a).nil?

  # 9b. Blank amount with a snapshot clears an existing consumption (treated as 0, like the guard's own check).
  reset.call(0.75, a: 0.5)
  url_a = modal.call(task_a)['update_url']
  r = web.post_json(url_a, { stock_consumption: nil, comment: nil })
  check 'blank amount with snapshot clears the consumption', r.code == '200' && used.call(task_a).nil? && stock.call == 1.25,
        "#{r.code} #{used.call(task_a).inspect} #{stock.call}"

  # 10. No snapshot (other clients): core behaviour.
  reset.call(0)
  r = save.call(url.gsub(/&?obt_seen_(stock|consumption)=[^&]+/, ''), '1')
  check 'no snapshot -> core behaviour (saved)', r.code == '200' && stock.call == -1, "#{r.code} #{stock.call}"

  # Lock helpers: a separate autocommit connection polls pg_stat_activity (fresh statement each poll). It runs in its own thread:
  # with_connection in the holder's thread would reuse the holder's connection, inside its transaction (stale stats snapshot).
  poll_waiters = lambda do |holder_pid, expected|
    deadline = Time.now + 20
    loop do
      found = ActiveRecord::Base.connection_pool.with_connection do |c|
        rows = c.select_rows(<<~SQL)
          SELECT pid, pg_blocking_pids(pid)::text, query FROM pg_stat_activity
          WHERE datname = current_database() AND wait_event_type = 'Lock'
        SQL
        graph = rows.to_h { |pid, blockers, _| [pid.to_i, blockers.delete('{}').split(',').map(&:to_i)] }
        reaches = lambda do |pid|
          seen = []
          queue = [pid]
          until queue.empty?
            p = queue.shift
            next if seen.include?(p)

            seen << p
            return true if graph.fetch(p, []).include?(holder_pid)

            queue.concat(graph.fetch(p, []))
          end
          false
        end
        rows.count { |pid, _, query| query =~ /repository_stock_values.*FOR UPDATE/m && reaches.call(pid.to_i) }
      end
      return true if found >= expected
      return false if Time.now > deadline

      sleep 0.1
    end
  end

  waiting_on = ->(holder_pid, expected) { Thread.new { poll_waiters.call(holder_pid, expected) }.value }

  # 11. True concurrency: both requests (fresh snapshots) wait on the stock lock, then race.
  reset.call
  ua = modal.call(task_a)['update_url']
  ub = modal.call(task_b)['update_url']
  l0 = ledger.call
  threads = nil
  both_blocked = nil
  ActiveRecord::Base.transaction do
    RepositoryStockValue.lock.find(sv.id)
    holder = ActiveRecord::Base.connection.select_value('SELECT pg_backend_pid()').to_i
    threads = [ua, ub].map { |u| Thread.new { save.call(u, '1.25').code } }
    both_blocked = waiting_on.call(holder, 2)
  end
  codes = threads.map(&:value).sort
  check 'both concurrent requests were blocked on the stock lock', both_blocked
  check 'concurrent saves: one 200, one 409', codes == %w(200 409), codes.inspect
  check 'concurrent saves: stock 0, one consumption ledger record', stock.call == 0 && ledger.call == l0 + 1 &&
                                                                    [used.call(task_a), used.call(task_b)].compact == [1.25],
        "stock #{stock.call} ledger +#{ledger.call - l0}"

  # 12. Forced overlap with core's inventory unit change (S then module rows) = core's pre-existing reverse lock order.
  reset.call
  ub = modal.call(task_b)['update_url']
  l0 = ledger.call
  inv0 = RepositoryLedgerRecord.where(repository_stock_value_id: sv.id, reference_type: 'MyModuleRepositoryRow').count
  thread = nil
  holder_error = nil
  blocked = nil
  begin
    ActiveRecord::Base.transaction do
      locked = RepositoryStockValue.lock.find(sv.id)
      holder = ActiveRecord::Base.connection.select_value('SELECT pg_backend_pid()').to_i
      thread = Thread.new { save.call(ub, '1.25').code }
      blocked = waiting_on.call(holder, 1)
      locked.update_data!({ amount: '2', unit_item_id: vial.id }, admin)
    end
  rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout => e
    holder_error = e.class.name
  end
  code = thread.value
  cons_records = RepositoryLedgerRecord.where(repository_stock_value_id: sv.id, reference_type: 'MyModuleRepositoryRow').count - inv0
  unit_rows = MyModuleRepositoryRow.where(repository_row: item).distinct.pluck(:repository_stock_unit_item_id)
  check 'overlap: POST was blocked before the inventory edit', blocked
  if holder_error
    check 'overlap: inventory edit aborted -> rolled back, POST complete',
          code == '200' && sv.reload.repository_stock_unit_item_id == ml.id && unit_rows == [ml.id] && stock.call == 0 &&
          cons_records == 1 && ledger.call == l0 + 1 && used.call(task_b) == 1.25,
          "#{holder_error} #{code} stock #{stock.call} ledger +#{ledger.call - l0}"
  else
    check 'overlap: POST aborted -> no trace of it, inventory edit complete',
          code == '500' && sv.reload.repository_stock_unit_item_id == vial.id && unit_rows == [vial.id] && stock.call == 2 &&
          cons_records.zero? && ledger.call == l0 + 1 && used.call(task_b).nil?,
          "#{code} stock #{stock.call} ledger +#{ledger.call - l0} unit_rows #{unit_rows}"
  end
ensure
  if project
    exps = project.experiments.to_a
    # The consumption saves logged activities on the project / its tasks (they block Project#destroy).
    Activity.where(project_id: project.id).or(Activity.where(experiment_id: exps.map(&:id)))
            .or(Activity.where(my_module_id: MyModule.where(experiment: exps).select(:id))).delete_all
    MyModule.where(experiment: exps).find_each(&:destroy!)
    exps.each(&:destroy!)
    project.destroy!
  end
  repo&.destroy!
end

failed = RESULTS.count { |_, ok| !ok }
puts "#{RESULTS.size - failed}/#{RESULTS.size} passed"
exit(failed.zero? ? 0 : 1)
