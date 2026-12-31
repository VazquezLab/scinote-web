# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Lab activity heatmap: Notes saves recorded as activity, the query, the endpoints and the widget. Synthetic records only, all in ONE
# transaction that is rolled back, requests in-process (no running server needed). Disposable or per-worktree databases only:
#   .trial/bin/guards.sh addons/openbench_task_layout/test/activity_heatmap_check.rb
#   (worktree) .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/activity_heatmap_check.rb
require 'securerandom'
DB = ActiveRecord::Base.connection.current_database
abort "refusing to run against #{DB}" unless DB == 'scinote_obt_guards' || DB.match?(/\Ascinote_wt\d+_(development|test)\z/)
include Warden::Test::Helpers
Warden.test_mode!
ActionController::Base.allow_forgery_protection = false
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs) if defined?(ActiveRecord::QueryLogs)   # integration requests clear execution context
Rails.logger.level = :fatal
ActiveRecord::Base.logger = nil

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail && !ok ? "  (#{detail.to_s[0, 400]})" : ''}"
end

H = OpenbenchTaskLayout::ActivityHeatmap

ActiveRecord::Base.transaction do
  password = "Aa1!#{SecureRandom.hex(8)}"
  person = lambda do |team, owner = nil|
    user = User.new(full_name: "QA Heat #{SecureRandom.hex(3)}", initials: 'QA', email: "qa-#{SecureRandom.hex(6)}@example.org",
                    password: password, confirmed_at: Time.current)
    user.save!
    if team
      UserAssignment.create!(user: user, assignable: team, user_role: UserRole.find_predefined_owner_role, assigned: :manually,
                             assigned_by: owner || user)
      user.update_columns(current_team_id: team.id)
    end
    user
  end
  boss = person.call(nil)
  team = Team.create!(name: "QA heat #{SecureRandom.hex(3)}", created_by: boss)
  other_team = Team.create!(name: "QA heat other #{SecureRandom.hex(3)}", created_by: boss)
  [team, other_team].each do |t|
    UserAssignment.find_or_create_by!(user: boss, assignable: t) do |a|
      a.user_role = UserRole.find_predefined_owner_role
      a.assigned = :manually
      a.assigned_by = boss
    end
  end
  boss.update_columns(current_team_id: team.id)
  mate = person.call(team, boss)
  homeless = person.call(nil)
  viewer = person.call(nil)
  UserAssignment.create!(user: viewer, assignable: team, user_role: UserRole.find_predefined_viewer_role, assigned: :manually, assigned_by: boss)
  viewer.update_columns(current_team_id: team.id)
  project = Project.create!(name: 'QA heat project', team: team, created_by: boss)
  experiment = Experiment.create!(name: 'QA heat experiment', project: project, created_by: boss, last_modified_by: boss)
  new_task = lambda do |name, desc = '<p>seed</p>'|
    MyModule.create!(name: name, description: desc, experiment: experiment, created_by: boss, last_modified_by: boss, x: rand(5000), y: rand(5000))
  end
  note_task = new_task.call('QA heat notes task')
  failing_task = new_task.call('QA heat failing task')
  tasks = (1..3).map { |i| new_task.call("QA heat task #{i}") }
  template = Protocol.create!(name: 'QA heat template', team: team, added_by: boss, protocol_type: :in_repository_draft)
  result = Result.create!(my_module: tasks[2], name: 'QA heat result', user: boss)
  result.update_columns(discarded_at: Time.current) if result.has_attribute?(:discarded_at)

  act = lambda do |type, subject, at, owner: boss, in_team: team, subject_type: nil|
    subject_type ||= subject.is_a?(Result) ? 'ResultBase' : subject.class.name
    Activity.insert_all!([{ type_of: Activity.type_ofs.fetch(type.to_s), owner_id: owner.id, team_id: in_team.id,
                            subject_type: subject_type, subject_id: subject.id, values: {}, created_at: at, updated_at: at }])
  end

  private_project = Project.create!(name: 'QA heat private', team: team, created_by: boss)
  private_experiment = Experiment.create!(name: 'QA heat private exp', project: private_project, created_by: boss, last_modified_by: boss)
  hidden = MyModule.create!(name: 'QA heat hidden task', experiment: private_experiment, created_by: boss, last_modified_by: boss, x: 1, y: 1)

  notes = -> { Activity.where(subject_type: 'MyModule', subject_id: note_task.id, type_of: :change_module_description) }
  session = lambda do |user|
    s = ActionDispatch::Integration::Session.new(Rails.application)
    s.host! 'localhost'
    login_as(user, scope: :user) if user
    s
  end

  # ---------- Notes saves -> activities (the sync server's internal API) ----------
  secret = OpenbenchTaskLayout::Secrets.internal
  sync = session.call(nil)
  room = SecureRandom.hex(32)
  generation = 0
  store = lambda do |task, extra, room_id: room, base: nil|
    body = { base_generation: base || generation, room_id: room_id, ydoc: Base64.strict_encode64("\x00\x00".b),
             html: "<p>note #{SecureRandom.hex(4)}</p>" }.merge(extra)
    body[:seed_digest] = Digest::SHA256.hexdigest(task.description.to_s) if body[:base_generation].zero?
    sync.post "/obt/internal/docs/#{task.id}", params: body.to_json,
                                               headers: { 'Content-Type' => 'application/json', 'X-OBT-Secret' => secret }
    generation += 1 if sync.response.status == 200 && !base
    sync.response.status
  end
  status = store.call(note_task, { editor_ids: [], last_editor_id: nil })
  check 'a save without an editor (initial conversion) records nothing', status == 200 && notes.call.count.zero?, [status, sync.response.body]
  statuses = Array.new(4) { store.call(note_task, { editor_ids: [boss.id], last_editor_id: boss.id }) }
  check 'many saves: 1 activity per person, task and hour', statuses.uniq == [200] && notes.call.pluck(:owner_id) == [boss.id], [statuses, notes.call.count]
  status = store.call(note_task, { editor_ids: [boss.id, mate.id, 'x', -1, 999_999_999], last_editor_id: boss.id })
  check 'two co-editors give 2 (junk ids ignored)', status == 200 && notes.call.pluck(:owner_id).sort == [boss.id, mate.id].sort, notes.call.pluck(:owner_id)
  activity = notes.call.find_by(owner_id: mate.id)
  check 'shaped as core writes it', activity && [activity.team_id, activity.project_id, activity.message_items.dig('my_module', 'id')] == [team.id, project.id, note_task.id], activity&.attributes
  notes.call.update_all(created_at: 2.hours.ago)
  status = store.call(note_task, { last_editor_id: mate.id })
  check 'a later hour records again; no editor_ids key falls back to last_editor_id', status == 200 && notes.call.where(owner_id: mate.id).count == 2, [status, notes.call.count]
  count = notes.call.count
  status = store.call(note_task, { editor_ids: [boss.id] }, base: 99)
  check 'a refused (conflict) save records nothing', status == 409 && notes.call.count == count, status

  original = Activities::CreateActivityService.method(:call)
  Activities::CreateActivityService.define_singleton_method(:call) { |**| raise 'synthetic activity failure' }
  generation = 0
  status = store.call(failing_task, { editor_ids: [boss.id] }, room_id: SecureRandom.hex(32))
  Activities::CreateActivityService.singleton_class.send(:remove_method, :call)
  check 'a raising activity write leaves the note saved', status == 200 && failing_task.reload.description.start_with?('<p>note ') &&
                                                          OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: failing_task.id)&.generation == 1,
        [status, original.owner]
  check 'service restored', Activities::CreateActivityService.method(:call).owner == original.owner

  # ---------- the query ----------
  Activity.where(team_id: team.id).delete_all
  noon = Time.utc(2026, 6, 10, 12)
  day = Date.new(2026, 6, 10)
  Time.use_zone('UTC') do
    3.times { act.call(:change_module_description, tasks[0], noon) }          # repeated
    act.call(:complete_step, tasks[0].protocol, noon + 60)                     # same task through its protocol
    act.call(:add_result, result, noon, owner: mate)                           # soft-deleted result, other task, other person
    act.call(:change_module_description, tasks[0], noon, owner: mate)          # two people on one task
    act.call(:create_module, tasks[1], noon)                                   # type not counted
    act.call(:task_protocol_save_to_template, tasks[1].protocol, noon)         # type not counted
    act.call(:complete_step, template, noon)                                   # protocol template
    act.call(:change_module_description, tasks[1], noon, in_team: other_team)  # other team
    check 'distinct (person, task, day); excluded types, templates and other teams', H.counts(team, day..day) == { day => 3 }, H.counts(team, day..day)
    check 'scope me', H.counts(team, day..day, owner: boss) == { day => 1 } && H.counts(team, day..day, owner: mate) == { day => 2 },
          [H.counts(team, day..day, owner: boss), H.counts(team, day..day, owner: mate)]
    check 'task ids of the day', H.task_ids(team, day).sort == [tasks[0].id, tasks[2].id].sort, H.task_ids(team, day)
  end

  # New York: DST starts 2026-03-08 (23 h) and ends 2026-11-01 (25 h)
  [['spring', Time.utc(2026, 3, 8, 4, 59), Time.utc(2026, 3, 8, 5, 0), Time.utc(2026, 3, 9, 3, 59), Time.utc(2026, 3, 9, 4, 0), Date.new(2026, 3, 8)],
   ['autumn', Time.utc(2026, 11, 1, 3, 59), Time.utc(2026, 11, 1, 4, 0), Time.utc(2026, 11, 2, 4, 59), Time.utc(2026, 11, 2, 5, 0), Date.new(2026, 11, 1)]]
    .each do |name, before, first, last, after, date|
    Activity.where(team_id: team.id).delete_all
    act.call(:change_module_description, tasks[0], first)
    act.call(:change_module_description, tasks[1], last)
    act.call(:change_module_description, tasks[2], before)
    act.call(:change_module_description, note_task, after)
    Time.use_zone('America/New_York') do
      counts = H.counts(team, (date - 1)..(date + 1))
      check "#{name} DST day and midnights bucketed locally", counts == { date - 1 => 1, date => 2, date + 1 => 1 }, counts
      check "#{name} DST day task list uses the same bounds", H.task_ids(team, date).sort == [tasks[0].id, tasks[1].id].sort, H.task_ids(team, date)
    end
  end

  # ---------- levels ----------
  levels = ->(*n) { H.levels(n.each_with_index.to_h { |v, i| [i, v] }).values }
  check 'levels: nothing / zero days', H.levels({}) == {} && levels.call(0, 0) == [0, 0]
  check 'levels: all equal is never dark', levels.call(3, 3, 3) == [1, 1, 1], levels.call(3, 3, 3)
  check 'levels: sparse data keeps the minimum at 1', levels.call(1, 1, 1, 9) == [1, 1, 1, 4], levels.call(1, 1, 1, 9)
  check 'levels: spread', levels.call(1, 2, 3, 4, 5, 6, 7, 8) == [1, 1, 2, 2, 3, 3, 4, 4], levels.call(1, 2, 3, 4, 5, 6, 7, 8)

  # ---------- endpoints and widget ----------
  Activity.where(team_id: team.id).delete_all
  at = 1.day.ago.utc.change(hour: 12)
  date = at.to_date.iso8601
  act.call(:change_module_description, tasks[0], at)
  act.call(:change_module_description, hidden, at, owner: mate)
  web = session.call(boss)
  web.get '/obt/activity_heatmap', params: { scope: 'lab' }
  body = JSON.parse(web.response.body) rescue {}
  check 'grid: lab, range starts on a Sunday', web.response.status == 200 && body.dig('days', date) == [2, 1] && Date.parse(body['from']).sunday?, [web.response.status, web.response.body]
  web.get '/obt/activity_heatmap', params: { scope: 'me' }
  check 'grid: me', (JSON.parse(web.response.body) rescue {}).dig('days', date) == [1, 1], web.response.body
  web.get '/obt/activity_heatmap/day', params: { scope: 'lab', date: date }
  body = JSON.parse(web.response.body) rescue {}
  check 'day: task names and links, no person names', body['tasks']&.map { |t| t['name'] }&.include?('QA heat task 1') &&
                                                     body['tasks'].all? { |t| t.keys == %w(name url) && t['url'].include?('/protocols') } &&
                                                     !web.response.body.include?(mate.full_name), web.response.body
  readable = MyModule.readable_by_user(boss, team).where(id: [tasks[0].id, hidden.id]).distinct.count
  check 'day: tasks not readable are only counted', body['tasks']&.size == readable && body['hidden'] == 2 - readable, [readable, body]
  outside = session.call(viewer)
  outside.get '/obt/activity_heatmap/day', params: { scope: 'lab', date: date }
  body = JSON.parse(outside.response.body) rescue {}
  check 'day: a member without access to the tasks gets the count only', body == { 'tasks' => [], 'hidden' => 2 }, outside.response.body
  outside.get '/obt/activity_heatmap', params: { scope: 'lab' }
  check 'grid: every member sees the lab counts', (JSON.parse(outside.response.body) rescue {}).dig('days', date) == [2, 1], outside.response.body
  Warden.test_reset!
  web = session.call(boss)
  [{ scope: 'all' }, {}, { scope: 'lab', date: '2026-02-30' }, { scope: 'lab', date: "1' OR '1" }, { scope: 'lab' }].each_with_index do |params, i|
    web.get(i < 2 ? '/obt/activity_heatmap' : '/obt/activity_heatmap/day', params: params)
    check "bad parameters refused #{params}", web.response.status == 422, web.response.status
  end
  web.get '/'
  check 'Home renders the widget once', web.response.status == 200 && web.response.body.scan('class="basic-widget obt-heatmap-widget"').size == 1, web.response.status
  Warden.test_reset!
  anonymous = session.call(nil)
  anonymous.get '/obt/activity_heatmap', params: { scope: 'lab' }, headers: { 'Accept' => 'application/json' }
  check 'signed out refused', [401, 302].include?(anonymous.response.status), anonymous.response.status
  lost = session.call(homeless)
  lost.get '/obt/activity_heatmap', params: { scope: 'lab' }
  check 'no team refused', lost.response.status == 403, lost.response.status

  raise ActiveRecord::Rollback
end

failed = RESULTS.reject(&:last)
puts "\n#{RESULTS.size - failed.size}/#{RESULTS.size} passed"
$stdout.flush
exit!(failed.empty? && RESULTS.size > 20 ? 0 : 1)
