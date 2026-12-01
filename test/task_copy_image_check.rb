# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Task copies keep their Notes image references (lib/openbench_task_layout/task_copy.rb + InternalController provisioning gate).
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/task_copy_image_check.rb
# Creates a disposable synthetic project in the current database (one task with a task-owned image in its Notes), copies it through
# core's copy paths with MyModules::CopyContentJob run in this process, and deletes the project, its experiments and tasks afterwards.
# Needs collaborative Notes on (OBT_COLLAB_NOTES unset or not 'off'). Any failed assertion => exit 1.
include Warden::Test::Helpers
Warden.test_mode!
ActionController::Base.allow_forgery_protection = false
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs) if defined?(ActiveRecord::QueryLogs)
Rails.logger.level = Logger::WARN
ActiveRecord::Base.logger = nil
Delayed::Worker.delay_jobs = false   # core's `object.delay(...)` side jobs run here, never land in the shared queue

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end
abort 'collaborative Notes are off (OBT_COLLAB_NOTES=off): nothing to check' unless OpenbenchTaskLayout.collab_notes_enabled?

PNG = Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
TOKEN_RE = /data-mce-token="([^"]+)"/
tokens = ->(task) { task.reload.description.to_s.scan(TOKEN_RE).flatten }
owned = ->(task) { TinyMceAsset.where(object_type: 'MyModule', object_id: task.id).pluck(:id).map { |i| Base62.encode(i) } }
fresh = ->(id) { MyModule.uncached { MyModule.find(id) } }
with_adapter = lambda do |adapter, &blk|
  previous = ActiveJob::Base.queue_adapter
  ActiveJob::Base.queue_adapter = adapter
  blk.call
ensure
  ActiveJob::Base.queue_adapter = previous
end
# Integration requests run on their own thread: a request's executor would otherwise reset this thread's execution state
# (CurrentAttributes), which core callbacks use later in the run.
in_thread = ->(&blk) { t = Thread.new(&blk); ActiveSupport::Dependencies.interlock.permit_concurrent_loads { t.value } }
internal = ENV.fetch('OBT_INTERNAL_SECRET')
api = lambda do |path, method: :get, params: {}|
  in_thread.call do
    s = ActionDispatch::Integration::Session.new(Rails.application)
    s.host! 'localhost'
    s.send(method, path, params: params, headers: { 'X-OBT-Secret' => internal }, as: (method == :post ? :json : nil))
    [s.response.status, (JSON.parse(s.response.body) rescue nil)]
  end
end

# Test-only hooks in THIS process: reject one target's description change (core validation) / fail protocol cloning for one target.
$obt_reject_description_of = nil
$obt_fail_protocol_for = nil
MyModule.validate { errors.add(:description, 'rejected by the check') if id && $obt_reject_description_of == id && will_save_change_to_description? }
Protocol.prepend(Module.new do
  def deep_clone_my_module(target, *args, **kwargs)
    raise 'protocol cloning failed (check)' if $obt_fail_protocol_for == target.id

    super
  end
end)

admin = User.find_by!(email: 'admin@example.org')
team = admin.teams.first
admin.permission_team = team
project = nil
begin
  project = Project.create!(name: "OBT QA Task Copy #{Time.now.to_i}", team: team, created_by: admin)
  src_exp = Experiment.create!(name: 'OBT QA copy src', project: project, created_by: admin, last_modified_by: admin)
  # one destination experiment per copy: a copy keeps the source's canvas position, which must be free in its experiment
  dst = -> { Experiment.create!(name: 'OBT QA copy dst', project: project, created_by: admin, last_modified_by: admin) }
  src = MyModule.create!(name: 'OBT QA copy source', experiment: src_exp, created_by: admin, last_modified_by: admin, x: 0, y: 0)
  asset = TinyMceAsset.create!(object: src, team: team, estimated_size: PNG.bytesize, saved: true)
  asset.image.attach(io: StringIO.new(PNG), filename: 'qa-gel.png', content_type: 'image/png')
  src_token = Base62.encode(asset.id)
  OpenbenchTaskLayout.with_note_writer do
    src.update!(description: %(<p>QA gel</p><p><img data-mce-token="#{src_token}" alt="description-#{src_token}"></p>))
  end
  src_description = src.reload.description
  copy_ok = lambda do |label, copy|
    copy = fresh.(copy.id)
    t = tokens.(copy)
    check "#{label}: provisioning done", copy.done?, copy.provisioning_status
    check "#{label}: Notes image token re-pointed at the copy's own image", t.size == 1 && owned.(copy) == t && t != [src_token],
          "description #{t.inspect}, owned #{owned.(copy).inspect}"
    check "#{label}: source unchanged", src.reload.description == src_description && owned.(src) == [src_token]
  end
  pending_copy = ->(name) { with_adapter.(:test) { src.deep_clone_to_experiment(admin, dst.()).tap { |c| c.update_columns(name: name) } } }
  run_job = ->(copy) { MyModules::CopyContentJob.perform_now(admin.id, src.id, copy.id, skip_activities: true) }

  # a) MyModule#deep_clone_to_experiment (duplicate / copy to experiment / experiment template copies)
  a = with_adapter.(:inline) { src.deep_clone_to_experiment(admin, dst.()) }
  copy_ok.('deep_clone_to_experiment', a)

  # b) ExperimentsController#duplicate path: dup + CopyContentJob
  b = src.dup
  b.update!(provisioning_status: :in_progress, name: 'OBT QA copy dup', created_by: admin, x: 50, y: 50)
  MyModules::CopyContentJob.perform_now(admin.id, src.id, b.id)
  copy_ok.('experiments#duplicate path', b)

  # c) the single-writer guard is still active outside the copy
  b = fresh.(b.id)
  check 'guard still refuses a plain description update of the copy', !b.update(description: "#{b.description}<p>x</p>") &&
                                                                       b.errors[:description].any?
  # d) no room and no store for a copy still in progress; after the copy the seed carries the copy's token
  d = pending_copy.('OBT QA copy pending')
  st, = api.("/obt/internal/docs/#{d.id}?load=1")
  check 'internal load of an in-progress copy -> 503', st == 503, "HTTP #{st}"
  st, = api.("/obt/internal/docs/#{d.id}")
  check 'internal read of an in-progress copy -> 503', st == 503, "HTTP #{st}"
  st, = api.("/obt/internal/docs/#{d.id}", method: :post,
                                           params: { room_id: 'c' * 64, base_generation: 0, ydoc: Base64.strict_encode64("\x00\x00".b), html: '<p>n</p>',
                                                     seed_digest: Digest::SHA256.hexdigest(d.description.to_s) })
  check 'internal store for an in-progress copy -> 503, nothing stored',
        st == 503 && !OpenbenchTaskLayout::NoteDoc.exists?(my_module_id: d.id) && tokens.(d) == [src_token], "HTTP #{st}"
  run_job.(d)
  copy_ok.('copy job after a refused load', d)
  st, j = api.("/obt/internal/docs/#{d.id}?load=1")
  check 'internal load after the copy -> 200, seeded with the copy\'s own token',
        st == 200 && j['generation'].zero? && j['seed_html'].to_s.scan(TOKEN_RE).flatten == owned.(d), "HTTP #{st}"

  # e) remap rejected by a core validation -> the copy fails (rolled back) instead of reporting success
  e = pending_copy.('OBT QA copy rejected')
  $obt_reject_description_of = e.id
  run_job.(e)
  $obt_reject_description_of = nil
  e = fresh.(e.id)
  check 'rejected remap: provisioning failed (not stuck in_progress)', e.failed?, e.provisioning_status
  check 'rejected remap: copied description kept, no cloned attachment left', e.description == src_description && owned.(e).empty?,
        owned.(e).inspect
  # e2) failure AFTER a successful remap (protocol cloning raises)
  e2 = pending_copy.('OBT QA copy protocol fails')
  $obt_fail_protocol_for = e2.id
  run_job.(e2)
  $obt_fail_protocol_for = nil
  e2 = fresh.(e2.id)
  check 'failure after the remap: provisioning failed (not stuck in_progress)', e2.failed?, e2.provisioning_status
  check 'failure after the remap: rolled back to the copied description, no cloned attachment', e2.description == src_description &&
                                                                                                 owned.(e2).empty?, owned.(e2).inspect
  # e3) re-execution is a no-op for finished copies
  before = [a.reload.description, owned.(a), a.protocol.id]
  run_job.(a)
  a.reload
  check 're-executed job on a done copy: nothing changed', [a.description, owned.(a), a.protocol.id] == before && a.done?
  run_job.(e)
  check 're-executed job on a failed copy: stays failed, nothing copied', fresh.(e.id).failed? && owned.(e).empty?

  # e4) overlapping executions of the same copy (query cache enabled in the waiting execution)
  overlap = lambda do |copy, first_ends_with|
    key = OpenbenchTaskLayout::TaskCopy::JobFailSafe.lock_key(copy.id)
    held = Queue.new
    release = Queue.new
    holder = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |c|
        c.select_value("SELECT pg_advisory_lock(#{key})")
        held << true
        release.pop
        MyModule.where(id: copy.id).update_all(provisioning_status: MyModule.provisioning_statuses[:failed]) if first_ends_with == :failed
        c.select_value("SELECT pg_advisory_unlock(#{key})")
      end
    end
    held.pop
    waiter = Thread.new do
      Rails.application.executor.wrap do
        ActiveRecord::Base.connection_pool.with_connection { ActiveRecord::Base.cache { run_job.(copy) } }
      end
    end
    ActiveSupport::Dependencies.interlock.permit_concurrent_loads { sleep 2.5 }
    waited = waiter.alive? && fresh.(copy.id).in_progress?
    release << true
    ActiveSupport::Dependencies.interlock.permit_concurrent_loads { holder.join(30); waiter.join(60) }
    waited
  end
  e4 = pending_copy.('OBT QA copy overlap')
  check 'overlap: a second execution waits while the first holds the copy', overlap.(e4, :in_progress)
  copy_ok.('overlap: first ended without a status -> the waiting execution copies', e4)
  e5 = pending_copy.('OBT QA copy overlap failed')
  check 'overlap (first fails): the second execution waits', overlap.(e5, :failed)
  check 'overlap (first fails): the waiting execution is a no-op', fresh.(e5.id).failed? && owned.(e5).empty? && tokens.(e5) == [src_token]

  # f) legacy description endpoint during a copy
  f = pending_copy.('OBT QA copy legacy')
  s = ActionDispatch::Integration::Session.new(Rails.application)
  s.host! 'localhost'
  login_as(admin, scope: :user)
  legacy = lambda do |task|
    html = task.reload.description
    in_thread.call do
      s.patch "/modules/#{task.id}/description", params: { my_module: { description: html }, tiny_mce_images: '[]' }, as: :json
      s.response.status
    end
  end
  st = legacy.(f)
  check 'legacy update_description on an in-progress copy -> 422, nothing changed', st == 422 && fresh.(f.id).in_progress? && owned.(f).empty?,
        "HTTP #{st}"
  deny = Module.new { def can_update_my_module_description?(*) = false }
  MyModulesController.prepend(deny)
  st = legacy.(f)
  check 'legacy update_description without description permission -> core 403 (not 422)', st == 403, "HTTP #{st}"
  deny.send(:define_method, :can_update_my_module_description?) { |*args| super(*args) }   # neutralize the stub for the rest of the run
  run_job.(f)
  st = legacy.(f)
  check 'legacy update_description (unchanged HTML) on a done copy -> core behaviour 200, image kept', st == 200 && owned.(f) == tokens.(f) &&
                                                                                                         tokens.(f).size == 1, "HTTP #{st}"
ensure
  if project
    exp_ids = Experiment.where(project_id: project.id).pluck(:id)
    task_ids = MyModule.where(experiment_id: exp_ids).pluck(:id)
    OpenbenchTaskLayout::NoteDoc.where(my_module_id: task_ids).delete_all
    OpenbenchTaskLayout::NoteVersion.where(my_module_id: task_ids).delete_all
    TinyMceAsset.where(object_type: 'MyModule', object_id: task_ids).find_each(&:destroy)
    Activity.where(project_id: project.id).delete_all
    MyModule.where(id: task_ids).find_each(&:destroy!)   # Project#destroy does not cascade to experiments and tasks
    Experiment.where(id: exp_ids).find_each(&:destroy!)
    project.destroy!
    check 'cleanup: synthetic project, experiments and tasks removed', !Project.exists?(project.id) && !MyModule.exists?(id: task_ids)
  end
end
failed = RESULTS.reject { |_, ok| ok }
puts "SUMMARY: #{RESULTS.size - failed.size}/#{RESULTS.size} passed" + (failed.empty? ? '' : "  FAILED: #{failed.map(&:first).join(' | ')}")
$stdout.flush
exit!(failed.empty? && RESULTS.any? ? 0 : 1)
