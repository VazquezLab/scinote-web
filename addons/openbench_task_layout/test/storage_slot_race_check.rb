# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# One kept item per storage grid slot under concurrency (lib/openbench_task_layout/storage_slots.rb + the add-on migration
# 20261130120000_obt_unique_storage_slot.rb).
# Run: OBT_BASE=http://<host>:3000 OBT_PASSWORD_FILE=<file with the admin password> \
#        .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/storage_slot_race_check.rb
# Model races run on separate pooled connections; controller races run the REAL controller stack in this process
# (ActionDispatch::Integration::Session, Warden login, forgery protection off in this process only) so the test can capture each
# request's PostgreSQL backend and inject a deadlock; a short live-HTTP smoke (OBT_BASE) proves the running app has the patch.
# Creates disposable synthetic boxes and items and deletes them afterwards. Any failed assertion => exit 1.
require 'net/http'
ActiveRecord::Base.logger = nil

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end

TAKEN = I18n.t('activerecord.errors.models.storage_location.not_uniq_position')
SS = OpenbenchTaskLayout::StorageSlots
SLRR = StorageLocationRepositoryRow

# ---- test-only instrumentation (this process only) ----
# The backend PID of each in-process request, recorded when its action starts (before any locking read), keyed by test tag.
PIDS = Concurrent::Map.new
module ObtTestPidProbe
  %i(create update move import_container).each do |name|
    define_method(name) do
      tag = Thread.current.thread_variable_get(:obt_tag)
      PIDS[tag] = ActiveRecord::Base.connection.select_value('SELECT pg_backend_pid()') if tag
      super()
    end
  end
end
module ObtTestDeadlockInjection
  private

  def log_activity(*args)
    raise ActiveRecord::Deadlocked, 'injected by test' if Thread.current.thread_variable_get(:obt_deadlock)

    super
  end
end
StorageLocationRepositoryRowsController.prepend(ObtTestDeadlockInjection)
StorageLocationRepositoryRowsController.prepend(ObtTestPidProbe)
StorageLocationsController.prepend(ObtTestPidProbe)
module ObtTestImportDeadlockInjection
  private

  def import_row!(row)
    super
    raise ActiveRecord::Deadlocked, 'injected by test' if Thread.current.thread_variable_get(:obt_deadlock)
  end
end
StorageLocations::ImportService.prepend(ObtTestImportDeadlockInjection)
# After a failed placement save in a thread that set :obt_free_after_fail, free the slot (committed, other connection).
FREED = Concurrent::AtomicFixnum.new(0)
module ObtTestFreeAfterFail
  def save(**options, &block)
    saved = super
    free = Thread.current.thread_variable_get(:obt_free_after_fail)
    if !saved && free
      Thread.current.thread_variable_set(:obt_free_after_fail, nil)
      FREED.increment if free.call # true only when the freeing thread finished and committed
    end
    saved
  end
end
StorageLocationRepositoryRow.prepend(ObtTestFreeAfterFail)
# What the import really did before it lost the slot (keyed by box id): omitted placements discarded, rows saved.
IMPORT_TRACE = Concurrent::Map.new
module ObtTestImportTrace
  private

  def unassign_repository_rows!
    super
    (IMPORT_TRACE[@storage_location.id] ||= Concurrent::Array.new) << [:unassigned, @unassigned_count]
  end

  def import_row!(row)
    super
    (IMPORT_TRACE[@storage_location.id] ||= Concurrent::Array.new) << [:saved, row[:position]]
  end
end
StorageLocations::ImportService.prepend(ObtTestImportTrace)
ActionController::Base.allow_forgery_protection = false
Warden.test_mode!
include Warden::Test::Helpers # rubocop:disable Style/MixinUsage

def backend_pid = ActiveRecord::Base.connection.select_value('SELECT pg_backend_pid()')

def blocked_by?(writer_pid, blocker_pid)
  ActiveRecord::Base.connection.select_value("SELECT #{blocker_pid.to_i} = ANY(pg_blocking_pids(#{writer_pid.to_i}))")
end

# Wait until the writer's backend (pid from the block) is blocked by blocker_pid.
def wait_blocked(blocker_pid, deadline: 10)
  t_end = Time.now + deadline
  while Time.now < t_end
    pid = yield
    return true if pid && blocked_by?(pid, blocker_pid)

    sleep 0.05
  end
  false
end

# A transaction on its own connection that runs `work`, reports its backend pid, then waits for :commit / :rollback.
HOLDERS = []
class Holder
  attr_reader :pid, :error

  def initialize(&work)
    HOLDERS << self
    @ready = Queue.new
    @go = Queue.new
    @thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActiveRecord::Base.transaction do
          @pid = ActiveRecord::Base.connection.select_value('SELECT pg_backend_pid()')
          work.call
          @ready << :ok
          raise ActiveRecord::Rollback if @go.pop == :rollback
        end
      rescue StandardError => e
        @error = e
        @ready << :error
      end
    end
    state = @ready.pop(timeout: 15)
    raise "holder failed: #{@error&.class}: #{@error&.message || 'timeout'}" unless state == :ok
  end

  # true when the holder's transaction ended as asked (no hang, no error after the ready signal)
  def finish(action = :commit)
    return @ok unless @ok.nil?

    @go << action
    @ok = !@thread.join(30).nil? && @error.nil?
    check "holder #{action} ok", false, (@error ? "#{@error.class}: #{@error.message}" : 'hung') unless @ok
    @ok
  end
end

# A writer thread with its own connection; its pid is published before the write starts.
class Writer
  attr_reader :pid

  def initialize(tag = nil, &work)
    @thread = Thread.new do
      Thread.current.report_on_exception = false
      ActiveRecord::Base.connection_pool.with_connection do
        @pid = ActiveRecord::Base.connection.select_value('SELECT pg_backend_pid()')
        Thread.current.thread_variable_set(:obt_tag, tag) if tag
        work.call
      end
    end
  end

  def value = @thread.join(30) ? @thread.value : :hung

  def alive? = @thread.alive?
end

def new_session(user)
  s = ActionDispatch::Integration::Session.new(Rails.application)
  # Loading the integration helpers loads ActiveSupport::TestCase, which makes the execution context nestable (test mode).
  # These requests run outside a test case: keep the production behaviour, or contexts get popped past their bottom.
  ActiveSupport::ExecutionContext.nestable = false
  s.host! 'localhost'
  login_as(user, scope: :user)
  s.get '/dashboard'
  s
end

def req(session, method, path, params, tag: nil, deadlock: false)
  Thread.current.thread_variable_set(:obt_tag, tag)
  Thread.current.thread_variable_set(:obt_deadlock, deadlock)
  if params.is_a?(Hash) && params[:file]
    session.public_send(method, path, params: params, headers: { 'ACCEPT' => 'application/json' })
  else
    session.public_send(method, path, params: params.to_json,
                                      headers: { 'CONTENT_TYPE' => 'application/json', 'ACCEPT' => 'application/json' })
  end
  [session.response.status, (JSON.parse(session.response.body) rescue session.response.body)] # rubocop:disable Style/RescueModifier
ensure
  Thread.current.thread_variable_set(:obt_tag, nil)
  Thread.current.thread_variable_set(:obt_deadlock, nil)
end

def result(thread) = thread.join(30) ? thread.value : [:hung, nil]

# Run a request in its own thread (own connection); returns [thread, tag].
def req_async(user, method, path, params, tag)
  session = new_session(user)
  [Thread.new { ActiveRecord::Base.connection_pool.with_connection { req(session, method, path, params, tag: tag) } }, tag]
end

def kept_at(box, pos) = SLRR.where(storage_location_id: box.id).where("metadata->'position' = ?", pos.to_json).to_a

admin = User.find_by!(email: 'admin@example.org')
team = admin.teams.first
stamp = Time.now.to_i
repo = nil
boxes = []
begin
  index_def = ActiveRecord::Base.connection.select_value(
    "SELECT indexdef FROM pg_indexes WHERE indexname = '#{SS::INDEX}'"
  ).to_s
  check 'index present (unique, kept rows, non-null position)',
        index_def.include?('UNIQUE') && index_def.include?("(metadata -> 'position'::text)") &&
        index_def.include?('discarded_at IS NULL') && index_def.include?("'null'::jsonb"), index_def

  repo = Repository.create!(name: "OBT QA Slot Race #{stamp}", team: team, created_by: admin)
  items = (1..12).map { |i| RepositoryRow.create!(repository: repo, name: "QA Slot Item #{i}", created_by: admin, last_modified_by: admin) }
  mkbox = lambda do |name, grid = true|
    b = StorageLocation.create!(name: "OBT QA #{name} #{stamp}", team: team, created_by: admin, container: true,
                                metadata: grid ? { display_type: 'grid', dimensions: [3, 3] } : { display_type: 'no_grid' })
    boxes << b
    b
  end
  place = ->(box, item, pos = nil) { SLRR.create!(repository_row: item, storage_location: box, created_by: admin, metadata: pos ? { position: pos } : {}) }
  base = ->(box) { "/storage_locations/#{box.id}/storage_location_repository_rows" }

  # ---- 1. model race: create! loses with core's message; save -> false; enclosing transaction stays usable ----
  box = mkbox.call('Box One')
  h = Holder.new { place.call(box, items[0], [2, 2]) }
  w = Writer.new do
    ActiveRecord::Base.transaction do
      r = begin
        place.call(box, items[1], [2, 2])
        :saved
      rescue ActiveRecord::RecordInvalid => e
        e.record.errors.full_messages
      end
      place.call(box, items[1], [3, 3]) # the same transaction can still write after the violation
      r
    end
  end
  blocked = wait_blocked(h.pid) { w.pid }
  h.finish
  r = w.value
  check 'model race: create! blocked by the holder, then "Position already taken"', blocked && r == [TAKEN], r.inspect
  check 'model race: one kept placement in B2, enclosing transaction committed C3',
        kept_at(box, [2, 2]).map(&:repository_row_id) == [items[0].id] && kept_at(box, [3, 3]).map(&:repository_row_id) == [items[1].id]

  h = Holder.new { place.call(box, items[2], [1, 1]) }
  w = Writer.new do
    rec = SLRR.new(repository_row: items[3], storage_location: box, created_by: admin, metadata: { position: [1, 1] })
    [rec.save, rec.errors.full_messages, rec.new_record?]
  end
  blocked = wait_blocked(h.pid) { w.pid }
  h.finish
  r = w.value
  check 'model race: save -> false with "Position already taken", record still new', blocked && r == [false, [TAKEN], true], r.inspect
  rec = SLRR.new(repository_row: items[3], storage_location: box, created_by: admin, metadata: { position: [1, 1] })
  check 'sequential save into an occupied slot -> exactly false (validator)', rec.save == false && rec.errors.full_messages == [TAKEN]

  # ---- 2. holder rolls back -> writer succeeds; 3. different slots -> no blocking ----
  h = Holder.new { place.call(box, items[4], [1, 2]) }
  w = Writer.new { place.call(box, items[5], [1, 2]) && :ok }
  blocked = wait_blocked(h.pid) { w.pid }
  h.finish(:rollback)
  check 'holder rolls back -> the waiting placement succeeds', blocked && w.value == :ok && kept_at(box, [1, 2]).map(&:repository_row_id) == [items[5].id]
  h = Holder.new { place.call(box, items[6], [1, 3]) }
  w = Writer.new { place.call(box, items[7], [2, 1]) && :ok }
  r = w.value
  h.finish
  check 'different slots -> both commit without waiting', r == :ok && kept_at(box, [1, 3]).size == 1 && kept_at(box, [2, 1]).size == 1

  # ---- real PostgreSQL deadlock between two multi-slot writers (either victim) ----
  box_d = mkbox.call('Box Deadlock')
  q1 = Queue.new
  q2 = Queue.new
  go = Queue.new
  t = [[items[0], [1, 1], [1, 2], q1], [items[1], [1, 2], [1, 1], q2]].map do |item, first, second, q|
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActiveRecord::Base.transaction do
          place.call(box_d, item, first)
          q << :first
          go.pop
          place.call(box_d, item, second)
        end
        :ok
      rescue ActiveRecord::Deadlocked
        :deadlock
      rescue ActiveRecord::RecordInvalid
        :taken
      end
    end
  end
  firsts = [q1.pop(timeout: 15), q2.pop(timeout: 15)]
  2.times { go << :go }
  outcomes = t.map { |x| x.join(30) ? x.value : :hung }
  outcomes = [:no_first_write] * 2 unless firsts == %i(first first)
  winner = outcomes.index(:ok)
  placed = SLRR.where(storage_location_id: box_d.id).pluck(:repository_row_id).sort
  check 'real deadlock: one victim, its first slot rolled back, the survivor holds both slots',
        outcomes.sort == %i(deadlock ok) && placed == [items[winner].id] * 2, outcomes.inspect

  # ---- 4. controller races (in-process, request backend PID captured) ----
  box2 = mkbox.call('Box Two')
  box3 = mkbox.call('Box Three')
  h = Holder.new { place.call(box2, items[0], [2, 2]) }
  th, tag = req_async(admin, :post, base.call(box2), { repository_row_id: items[1].id, positions: [[2, 2, { occupied: false }]] }, 'create')
  blocked = wait_blocked(h.pid) { PIDS[tag] }
  h.finish
  code, body = result(th)
  check 'request create: blocked by the holder, then 422 "Position already taken"', blocked && code == 422 && body['errors'] == [TAKEN], [code, body].inspect
  check 'request create: one kept placement in B2', kept_at(box2, [2, 2]).map(&:repository_row_id) == [items[0].id]

  src = place.call(box3, items[2], [1, 1])
  h = Holder.new { place.call(box2, items[3], [3, 3]) }
  th, tag = req_async(admin, :post, "#{base.call(box2)}/#{src.id}/move", { repository_row_id: items[2].id, positions: [[3, 3, { occupied: false }]] }, 'move')
  blocked = wait_blocked(h.pid) { PIDS[tag] }
  h.finish
  code, body = result(th)
  check 'request move: blocked, then 422 "Position already taken", source placement kept',
        blocked && code == 422 && body['errors'] == [TAKEN] && SLRR.exists?(src.id) && kept_at(box2, [3, 3]).size == 1, [code, body].inspect

  # two moves of the same placement: the loser waits on the source, then 422 STALE, no second destination, no activity
  twin = place.call(box3, items[11], [2, 1])
  h = Holder.new do
    t = SLRR.kept.lock.find(twin.id)
    t.discard
    place.call(box2, items[11], [3, 1])
  end
  moves_before = Activity.where(subject: box2, type_of: Activity.type_ofs[:storage_location_repository_row_moved]).count
  th, tag = req_async(admin, :post, "#{base.call(box2)}/#{twin.id}/move", { repository_row_id: items[11].id, positions: [[3, 2, { occupied: false }]] }, 'move2')
  blocked = wait_blocked(h.pid) { PIDS[tag] }
  h.finish
  code, body = result(th)
  moves_after = Activity.where(subject: box2, type_of: Activity.type_ofs[:storage_location_repository_row_moved]).count
  check 'concurrent move of the same placement: loser blocked, then 422 STALE, item placed once, no move logged',
        blocked && code == 422 && body['errors'] == [SS::STALE] && SLRR.where(repository_row_id: items[11].id).count == 1 &&
        kept_at(box2, [3, 2]).empty? && moves_after == moves_before, [code, body].inspect

  mover = place.call(box2, items[4], [1, 1])
  h = Holder.new { place.call(box2, items[5], [1, 2]) }
  th, tag = req_async(admin, :patch, "#{base.call(box2)}/#{mover.id}", { repository_row_id: items[4].id, metadata: { position: [1, 2] } }, 'update')
  blocked = wait_blocked(h.pid) { PIDS[tag] }
  h.finish
  code, body = result(th)
  check 'request update: blocked, then 422 "Position already taken", row still at A1 (one attempt)',
        blocked && code == 422 && body['errors'] == [TAKEN] && mover.reload.metadata['position'] == [1, 1], [code, body].inspect

  # a second save attempt (core's update did update + save) would succeed if the slot is freed right after the first failure
  box6 = mkbox.call('Box Six')
  mover2 = place.call(box6, items[9], [3, 1])
  blocker = place.call(box6, items[10], [3, 2])
  Thread.current.thread_variable_set(:obt_free_after_fail, nil)
  free_blocker = lambda do
    th = Thread.new { ActiveRecord::Base.connection_pool.with_connection { SLRR.where(id: blocker.id).update_all(discarded_at: Time.current) } }
    th.join(15) && th.value == 1 && !SLRR.exists?(blocker.id)
  end
  s2 = new_session(admin)
  Thread.current.thread_variable_set(:obt_free_after_fail, free_blocker)
  code, body = req(s2, :patch, "#{base.call(box6)}/#{mover2.id}", { repository_row_id: items[9].id, metadata: { position: [3, 2] } })
  Thread.current.thread_variable_set(:obt_free_after_fail, nil)
  check 'request update: slot freed right after the first failed attempt -> still 422 (one attempt), row unchanged',
        code == 422 && body['errors'] == [TAKEN] && mover2.reload.metadata['position'] == [3, 1] && FREED.value.positive?, [code, body, FREED.value].inspect

  victim = place.call(box2, items[6], [2, 1])
  h = Holder.new { SLRR.find(victim.id).discard }
  th, tag = req_async(admin, :patch, "#{base.call(box2)}/#{victim.id}", { repository_row_id: items[6].id, metadata: { position: [2, 3] } }, 'update2')
  blocked = wait_blocked(h.pid) { PIDS[tag] }
  acts_before = Activity.where(subject: box2, type_of: Activity.type_ofs[:storage_location_repository_row_moved]).count
  h.finish
  code, body = result(th)
  acts_after = Activity.where(subject: box2, type_of: Activity.type_ofs[:storage_location_repository_row_moved]).count
  check 'request update of a row discarded meanwhile: blocked, then 422 STALE, no move logged',
        blocked && code == 422 && body['errors'] == [SS::STALE] && acts_after == acts_before && kept_at(box2, [2, 3]).empty?, [code, body].inspect

  # import racing a held slot; an unrelated placement the file omits must survive (whole import rolled back)
  box4 = mkbox.call('Box Four')
  keep = place.call(box4, items[7], [1, 1])
  h = Holder.new { place.call(box4, items[8], [2, 2]) }
  csv = Tempfile.new(['obt_slots', '.csv'])
  csv.write("Box position,Item ID\nC3,IT#{items[10].id}\nB2,IT#{items[9].id}\n") # C3 is placed first, then B2 blocks
  csv.close
  upload = Rack::Test::UploadedFile.new(csv.path, 'text/csv', original_filename: 'obt_slots.csv')
  th, tag = req_async(admin, :post, "/storage_locations/#{box4.id}/import_container", { file: upload }, 'import')
  blocked = wait_blocked(h.pid) { PIDS[tag] }
  h.finish
  code, body = result(th)
  trace = IMPORT_TRACE[box4.id].to_a
  check 'import performed work before blocking (A1 discarded, C3 saved)', trace.first(2) == [[:unassigned, 1], [:saved, [3, 3]]], trace.inspect
  check 'import: blocked, then 422 "Position already taken"; its C3 placement and the discard of omitted A1 rolled back',
        blocked && code == 422 && body['message'] == TAKEN && SLRR.exists?(keep.id) && kept_at(box4, [2, 2]).size == 1 &&
        kept_at(box4, [3, 3]).empty?, [code, body].inspect

  # injected deadlocks -> 409 RETRY, rolled back
  s = new_session(admin)
  code, body = req(s, :post, base.call(box3), { repository_row_id: items[10].id, positions: [[3, 1, { occupied: false }], [3, 2, { occupied: false }]] }, deadlock: true)
  check 'deadlock in create -> 409 RETRY, nothing kept', code == 409 && body['errors'] == [SS::RETRY] && kept_at(box3, [3, 1]).empty? && kept_at(box3, [3, 2]).empty?, [code, body].inspect
  code, body = req(s, :post, "#{base.call(box3)}/#{src.id}/move", { repository_row_id: items[2].id, positions: [[3, 3, { occupied: false }]] }, deadlock: true)
  check 'deadlock in move -> 409 RETRY, source kept, target empty', code == 409 && body['errors'] == [SS::RETRY] && SLRR.exists?(src.id) && kept_at(box3, [3, 3]).empty?, [code, body].inspect
  code, body = req(s, :patch, "#{base.call(box3)}/#{src.id}", { repository_row_id: items[2].id, metadata: { position: [2, 2] } }, deadlock: true)
  check 'deadlock in update -> 409 RETRY, row unchanged', code == 409 && body['errors'] == [SS::RETRY] && src.reload.metadata['position'] == [1, 1], [code, body].inspect
  upload = Rack::Test::UploadedFile.new(csv.path, 'text/csv', original_filename: 'obt_slots.csv')
  box5 = mkbox.call('Box Five')
  keep5 = place.call(box5, items[7], [1, 1])
  code, body = req(s, :post, "/storage_locations/#{box5.id}/import_container", { file: upload }, deadlock: true)
  check 'deadlock in import -> 409 RETRY message, rolled back', code == 409 && body['message'] == SS::RETRY && SLRR.exists?(keep5.id) && kept_at(box5, [2, 2]).empty?, [code, body].inspect

  # ---- 7. sequential behaviour ----
  code, body = req(s, :post, base.call(box2), { repository_row_id: items[11].id, positions: [[2, 2, { occupied: false }]] })
  check 'sequential create into an occupied slot -> 422 "Position already taken"', code == 422 && body['errors'] == [TAKEN], [code, body].inspect
  occ = kept_at(box2, [2, 2]).first
  code, body = req(s, :post, base.call(box2), { repository_row_id: items[11].id, positions: [[2, 2, { occupied: true, id: occ.id }]] })
  check 'replacement (occupied: true) still works', code == 200 && !SLRR.exists?(occ.id) && kept_at(box2, [2, 2]).map(&:repository_row_id) == [items[11].id], [code, body].inspect
  code, body = req(s, :post, base.call(box2), { repository_row_id: items[10].id, positions: [[2, 2, { occupied: true, id: occ.id }]] })
  check 'stale replacement id (already replaced) -> 422 STALE, nothing changed',
        code == 422 && body['errors'] == [SS::STALE] && kept_at(box2, [2, 2]).map(&:repository_row_id) == [items[11].id], [code, body].inspect
  moved = place.call(box3, items[9], [2, 3])
  code, body = req(s, :post, base.call(box3), { repository_row_id: items[10].id, positions: [[2, 2, { occupied: true, id: moved.id }]] })
  check 'replacement id now at another slot -> 422 STALE, that row kept', code == 422 && body['errors'] == [SS::STALE] && SLRR.exists?(moved.id), [code, body].inspect
  code, body = req(s, :post, base.call(box3), { repository_row_id: items[10].id, positions: [[2, 3, { occupied: true, id: "0#{moved.id}" }]] })
  check 'replacement id in another spelling ("0<id>") is matched like core find_by', code == 200 && !SLRR.exists?(moved.id), [code, body].inspect
  occ_s = kept_at(box3, [2, 3]).first
  code, body = req(s, :post, base.call(box3), { repository_row_id: items[11].id, positions: [['2', '3', { occupied: true, id: occ_s.id }]] })
  check 'replacement with string coordinates ["2","3"] works, stored as [2,3]',
        code == 200 && !SLRR.exists?(occ_s.id) && kept_at(box3, [2, 3]).map(&:repository_row_id) == [items[11].id], [code, body].inspect

  gone = place.call(box3, items[8], [3, 2])
  h = Holder.new { SLRR.find(gone.id).discard }
  th, tag = req_async(admin, :post, base.call(box3), { repository_row_id: items[7].id, positions: [[3, 2, { occupied: true, id: gone.id }]] }, 'replace_wait')
  blocked = wait_blocked(h.pid) { PIDS[tag] }
  h.finish
  code, body = result(th)
  check 'replacement waiting on a concurrent discard of its occupant -> 422 STALE, slot left empty',
        blocked && code == 422 && body['errors'] == [SS::STALE] && kept_at(box3, [3, 2]).empty?, [code, body].inspect

  strpos = SLRR.create!(repository_row: items[5], storage_location: box6, created_by: admin, metadata: { position: %w(1 1) })
  dup_str = SLRR.new(repository_row: items[6], storage_location: box6, created_by: admin, metadata: { position: [1, 1] })
  check 'digit-string coordinates are stored as integers (one stored form per slot)',
        strpos.reload.metadata['position'] == [1, 1] && dup_str.save == false && dup_str.errors.full_messages == [TAKEN]

  odd = [[2, 2, 0], [2], [0, 1], [1.5, 1], ['x', 1]].map do |pos|
    r = SLRR.new(repository_row: items[7], storage_location: box6, created_by: admin, metadata: { position: pos })
    [pos, r.save, r.errors.full_messages]
  end
  check 'grid positions must be exactly [column, row] positive integers ([2,2,0] is not a second B2)',
        odd.all? { |_, saved, msgs| saved == false && msgs.include?(SS::INVALID_POSITION) }, odd.inspect

  again = kept_at(box2, [2, 2]).first
  again.discard
  check 'discard then re-place the same slot works', place.call(box2, items[0], [2, 2]).persisted?
  nogrid = mkbox.call('Shelf', false)
  a = place.call(nogrid, items[0])
  b = place.call(nogrid, items[1])
  check 'non-grid container takes two items', a.persisted? && b.persisted?
  a.update_columns(metadata: { position: [1, 1] })
  code, body = req(s, :patch, "/storage_locations/#{nogrid.id}/storage_location_repository_rows/#{b.id}", { repository_row_id: items[1].id, metadata: { position: [1, 1] } })
  check 'non-grid update with a duplicate array position -> 422 (documented tightening)', code == 422 && body['errors'] == [TAKEN], [code, body].inspect

  # ---- live HTTP smoke against the running app ----
  if ENV['OBT_BASE'] && ENV['OBT_PASSWORD_FILE']
    base_uri = URI(ENV['OBT_BASE'])
    cookies = {}
    http = lambda do |method, path, body = nil, token = nil|
      uri = URI.join(base_uri.to_s, path)
      r = (method == :get ? Net::HTTP::Get : Net::HTTP::Post).new(uri)
      r['Cookie'] = cookies.map { |k, v| "#{k}=#{v}" }.join('; ')
      r['Accept'] = body.is_a?(String) ? 'application/json' : 'text/html'
      if body.is_a?(String)
        r['Content-Type'] = 'application/json'
        r['X-CSRF-Token'] = token
        r.body = body
      elsif body
        r.set_form_data(body)
      end
      res = Net::HTTP.start(uri.host, uri.port, read_timeout: 60) { |c| c.request(r) }
      Array(res.get_fields('Set-Cookie')).each { |c| n, v = c.split(';').first.split('=', 2); cookies[n] = v }
      res
    end
    csrf = ->(html) { html[/<meta name="csrf-token" content="([^"]+)"/, 1] }
    page = http.call(:get, '/users/sign_in')
    http.call(:post, '/users/sign_in', { 'authenticity_token' => csrf.call(page.body), 'user[email]' => admin.email,
                                         'user[password]' => File.read(ENV['OBT_PASSWORD_FILE']).strip })
    token = csrf.call(http.call(:get, "/storage_locations/#{box2.id}").body)
    res = http.call(:post, base.call(box2), { repository_row_id: items[3].id, positions: [[2, 2, { occupied: false }]] }.to_json, token)
    check 'live app: sequential occupied -> 422 "Position already taken"', res.code == '422' && JSON.parse(res.body)['errors'] == [TAKEN], res.code
    h = Holder.new { place.call(box2, items[1], [1, 3]) }
    th = Thread.new { http.call(:post, base.call(box2), { repository_row_id: items[2].id, positions: [[1, 3, { occupied: false }]] }.to_json, token) }
    blocked = wait_blocked(h.pid) do
      ActiveRecord::Base.connection.select_value(
        "SELECT pid FROM pg_stat_activity WHERE #{h.pid.to_i} = ANY(pg_blocking_pids(pid)) AND query ILIKE '%INSERT INTO \"storage_location_repository_rows\"%' LIMIT 1"
      )
    end
    h.finish
    res = th.value
    check 'live app race: request blocked by the holder, then 422 "Position already taken", one placement',
          blocked && res.code == '422' && JSON.parse(res.body)['errors'] == [TAKEN] && kept_at(box2, [1, 3]).size == 1, res.code
  else
    puts 'SKIP live app smoke (set OBT_BASE and OBT_PASSWORD_FILE)'
  end
ensure
  HOLDERS.each { |hh| hh.finish(:rollback) }
  ids = boxes.map(&:id)
  Activity.where(subject_type: 'StorageLocation', subject_id: ids).delete_all if ids.any?
  SLRR.unscoped.where(storage_location_id: ids).delete_all if ids.any?
  StorageLocation.unscoped.where(id: ids).delete_all if ids.any?
  repo&.destroy!
  csv&.unlink
end

failed = RESULTS.count { |_, ok| !ok }
puts "#{RESULTS.size - failed}/#{RESULTS.size} passed"
exit(failed.zero? ? 0 : 1)
