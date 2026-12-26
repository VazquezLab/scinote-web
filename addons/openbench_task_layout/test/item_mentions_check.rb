# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Item mentions and the "Where used" panel's data (item_mentions.rb, where_used.rb, items_controller.rb, internal_controller.rb).
# Run only through .trial/bin/guards.sh (disposable database, files, app and worker).
load File.expand_path('inventory_helpers.rb', __dir__)
M = OpenbenchTaskLayout::ItemMentions
L = OpenbenchTaskLayout::ItemMention
C = ActiveRecord::Base

def tok(row, label = 'item') = "[##{label}~rep_item~#{row.id.base62_encode}]"
def html(*rows) = "<p>used #{rows.map { |r| tok(r) }.join(' and ')}</p>"
def note!(tsk, text) = OpenbenchTaskLayout.with_note_writer { MyModule.find(tsk.id).update!(description: text) }
def step(tsk, name = uniq('Step')) = tsk.protocol.steps.create!(name: name, position: tsk.protocol.steps.count, completed: false, user: U, last_modified_by: U)
def step_text(stp, text, name = nil)
  t = stp.step_texts.create!(text: text, name: name)
  stp.step_orderable_elements.create!(position: stp.step_orderable_elements.count, orderable: t)
  t
end
def result(tsk, name = uniq('Result')) = tsk.results.create!(name: name, user: U, last_modified_by: U)
def result_text(res, text, name = nil)
  t = res.result_texts.create!(text: text, name: name)
  res.result_orderable_elements.create!(position: res.result_orderable_elements.count, orderable: t)
  t
end
def lines(row) = L.where(item_id: row.id).order(:id).to_a
def open_places(row) = L.open.where(item_id: row.id).pluck(:place).sort
def panel(row, client = WEB, all: false) = json(client.call(:get, "/obt/items/#{row.id}/where_used#{'?all=1' if all}"))
def shown(row, client = WEB) = panel(row, client)['mentioned']['lines']
def only(row) = shown(row).then { |l| l.size == 1 ? l.first : { 'count' => l.size } }
def person(name, team = TEAM)
  u = User.create!(full_name: name, initials: 'QA', email: "qa#{SEQ.next}-#{SecureRandom.hex(3)}@example.org", password: PASSWORD, confirmed_at: Time.current, current_team_id: team.id)
  UserAssignment.create!(assignable: team, user: u, user_role: UserRole.find_predefined_normal_user_role, assigned: :manually, assigned_by: U)
  u
end
def pair(*blocks)
  gate = Concurrent::CyclicBarrier.new(blocks.size)
  blocks.map { |b| Thread.new { C.connection_pool.with_connection { gate.wait; b.call; nil } rescue $! } }.map(&:value)
end
# the worker gives the creator access to a new task; pages need it
def ready(tsk) = tsk.tap { wait_for { UserAssignment.exists?(assignable: tsk, user: U) } }
def deadlocks(list) = list.flatten.compact.count { |e| e.is_a?(ActiveRecord::Deadlocked) }
MEMBER = person('QA Member')
OTHER = Client.new.sign_in(MEMBER.email, PASSWORD)
def fresh = item(INV)
INV = inventory

section 'Recording: Notes, steps, results' do
  row = fresh; t = task
  note!(t, html(row)); st = step_text(step(t), html(row), 'Thaw'); rt = result_text(result(t), html(row))
  check 'three places, three lines', open_places(row) == %w(note result step)
  mine = shown(row); theirs = shown(row, OTHER)
  check 'a member without any project role sees the same three lines', theirs.size == 3 && theirs == mine, theirs
  check 'the text name is shown', mine.any? { |l| l['place'].start_with?('Step: ') && l['place'].end_with?('(Thaw)') }, mine
  st.update!(text: '<p>nothing</p>')
  check 'mention taken out: leaves the panel, the line is kept', shown(row).size == 2 && lines(row).size == 3
  st.update!(text: html(row))
  check 'put back: shown again, same line', shown(row).size == 3 && lines(row).size == 3
  rt.update!(text: html(row, fresh))
  check 'several items in one text', shown(row).size == 3
  before = lines(row).map(&:attributes)
  t.update!(due_date: 1.day.from_now); st.touch
  check 'other changes of the task or text write nothing', lines(row).map(&:attributes) == before
  tmpl = Protocol.create!(name: uniq('Template'), team: TEAM, added_by: U, protocol_type: :in_repository_draft)
  step_text(tmpl.steps.create!(name: 'x', position: 0, completed: false, user: U, last_modified_by: U), html(row))
  check 'a protocol template is not listed', lines(row).size == 3
  ghost = "[#x~rep_item~#{(RepositoryRow.maximum(:id) + 9999).base62_encode}] [#x~rep_item~zzzzzzzzzzzz] [#x~rep_item~zzzzzzzzzzzzzzzz] [#x~rep~1]"
  n = L.count; note!(task, "<p>#{ghost}</p>")
  check 'ids that are no item are ignored', L.count == n
end

section 'Archived and restored' do
  row = fresh; e = experiment(PROJECT); t = task(e)
  s = step(t); st = step_text(s, html(row)); r = result(t); rt = result_text(r, html(row)); note!(t, html(row))
  word = ->(place) { shown(row).find { |l| l['place'].start_with?(place) }.then { |l| [l['state'], l['what'], WEB.call(:get, l['url'], form: true).code] } }
  check 'all active, links open', %w(Notes Step Result).all? { |p| word.(p) == ['ok', nil, '200'] }, %w(Notes Step Result).map(&word)
  { st => ['Step', 'text'], rt => ['Result', 'text'], s => ['Step', 'step'], r => ['Result', 'result'], t => ['Notes', 'task'],
    e => ['Notes', 'experiment'] }.each do |rec, (place, what)|
    rec.class.unscoped.where(id: rec.id).update_all(archived: true)
    got = word.(place)
    rec.class.unscoped.where(id: rec.id).update_all(archived: false)
    check "#{what} of #{place} archived: named, link opens; restored: normal", got == ['archived', what, '200'] && word.(place) == ['ok', nil, '200'], got
  end
  Project.where(id: PROJECT.id).update_all(archived: true); got = word.('Notes'); Project.where(id: PROJECT.id).update_all(archived: false)
  check 'project archived', got == %w(archived project 200), got
  st.archive!(U); url = shown(row).find { |l| l['what'] == 'text' }&.dig('url').to_s
  check 'archived text links to the archive page with the text id', url.include?('/archive?') && url.include?('mode=steps') && url.include?("obt_text=#{st.id}"), url
  check 'archiving through SciNote itself keeps the line', open_places(row).include?('step')
end

section 'Deleted' do
  row = fresh; t = ready(task); s = step(t, 'Old step'); st = step_text(s, html(row), 'Old text')
  s.update!(name: 'New step'); t.update!(name: 'QA renamed task'); st.update!(name: 'New text')
  st.archive!(U) # SciNote deletes archived texts and results only
  res = WEB.call(:delete, "/steps/#{s.id}/texts/#{st.id}"); l = only(row)
  check 'step text deleted on the page: red, last names, person, task link',
        res.code == '200' && l.values_at('state', 'what', 'task', 'place', 'deleted_by') == ['deleted', 'text', 'QA renamed task', 'Step: New step (New text)', U.full_name] &&
        l['url'].nil? && l['task_url'].present? && l['deleted_at'].present?, [res.code, l]
  row = fresh; s = step(t); step_text(s, html(row)); s.reload.destroy!
  check 'step deleted: name kept', only(row).values_at('state', 'place') == ['deleted', "Step: #{s.name}"], only(row)
  row = fresh; r = result(t); rt = result_text(r, html(row)); r.archive!(U); WEB.call(:delete, "/modules/#{t.id}/results/#{r.id}"); l = only(row)
  check 'result deleted on the page (discarded): red, person', l.values_at('state', 'what', 'deleted_by') == ['deleted', 'result', U.full_name], l
  Result.with_discarded.find(r.id).undiscard
  Result.find(r.id).restore!(U)
  check 'result brought back: normal', only(row)['state'] == 'ok', only(row)
  rt.reload.destroy!
  check 'result text deleted: red', only(row)['state'] == 'deleted'
  row = fresh; note!(t, html(row)); note!(t, '<p> </p>')
  check 'Notes emptied: red, task link', only(row).values_at('state', 'what') == %w(deleted notes) && only(row)['task_url'].present?, only(row)
  row = fresh; note!(t, html(row)); note!(t, '<p>other text</p>')
  check 'Notes with other text left: line leaves the panel', shown(row).empty?
  row = fresh; plain = fresh; t = task; note!(t, html(row)); step_text(step(t), html(row)); r = result(t); result_text(r, html(row)); assign(t, row); assign(t, plain)
  r.discard; link(t, plain).destroy!; MyModule.find(t.id).destroy!
  got = shown(row)
  check 'task deleted (with a discarded result): all three red with its name', got.size == 3 && got.all? { |x| x['state'] == 'deleted' && x['task'] == t.name && x['task_url'].nil? }, got
  a = panel(row)['assigned']
  check 'its assignment is red too', a['total'] == 1 && a['lines'][0].values_at('state', 'task') == ['deleted', t.name], a
  check 'an ordinary unassignment is not', panel(plain)['assigned']['total'].zero?
  row = fresh; t = task; step_text(step(t), html(row)); src = task; step_text(step(src), '<p>new</p>')
  kept = Protocol.new(name: uniq('Tpl'), team: TEAM, added_by: U, protocol_type: :in_repository_published_original, published_on: Time.current, published_by: U)
  Protocol.transaction { src.protocol.copy_to_repository(kept, U) }
  kept.update!(protocol_type: :in_repository_published_original, published_by: U, published_on: Time.current)
  Protocol.transaction { t.protocol.reload.load_from_repository(kept, U, 'replace') }
  check 'protocol replaced: red', only(row)['state'] == 'deleted', only(row)
  errors = []
  30.times do
    x = step_text(step(t), html(row)); x.archive!(U)
    errors << pair(-> { StepText.find_by(id: x.id)&.destroy! }, -> { StepText.find_by(id: x.id)&.restore!(U) })
  end
  check 'archived text deleted and restored at once: no deadlock', deadlocks(errors).zero?, deadlocks(errors)
  row = fresh; t = task; r = result(t); result_text(r, html(row)); first = person('QA First')
  OpenbenchTaskLayout::StockGate.as_job(first.id) { Result.find(r.id).discard }; seen = only(row)
  OpenbenchTaskLayout::StockGate.as_job(U.id) { MyModule.find(t.id).destroy! }
  check 'task deleted later: the result keeps its own deletion', only(row).values_at('what', 'deleted_by', 'deleted_at') == ['result', 'QA First', seen['deleted_at']], only(row)
  a, b = %w(Ann Ben).map { |n| person("QA #{n}") }; t = task; row = fresh
  two = [a, b].map { |u| r = result(t, 'Same name'); result_text(r, html(row)); OpenbenchTaskLayout::StockGate.as_job(u.id) { Result.find(r.id).discard }; r }
  check 'two results of the same name: each with its own person', shown(row).map { |x| x['deleted_by'] }.sort == ['QA Ann', 'QA Ben'], shown(row)
  stale = Result.with_discarded.find(two[0].id); stale.discarded_at = nil; stale.send(:clear_changes_information)
  OpenbenchTaskLayout::StockGate.as_job(b.id) { stale.discard }
  check 'a second, late delete changes nothing', shown(row).map { |x| x['deleted_by'] }.sort == ['QA Ann', 'QA Ben']
end

section 'Every way of writing' do
  row = fresh; t = ready(task); s = step(t); st = step_text(s, '<p>a</p>')
  r1 = WEB.call(:put, "/steps/#{s.id}/texts/#{st.id}", { text_component: { text: html(row) } })
  check 'web edit of a step text', r1.code == '200' && only(row).values_at('state', 'by') == ['ok', U.full_name], [r1.code, only(row)]
  base = "/api/v1/teams/#{TEAM.id}/projects/#{PROJECT.id}/experiments/#{t.experiment_id}/tasks"
  row = fresh; r2 = API.call(:post, "#{base}/#{t.id}/protocols/#{t.protocol.id}/steps/#{s.id}/step_texts", { data: { type: 'step_texts', attributes: { text: html(row) } } })
  check 'REST step text', r2.code == '201' && only(row)['by'] == U.full_name, [r2.code, r2.body]
  row = fresh; r3 = API.call(:post, base, { data: { type: 'tasks', attributes: { name: uniq('Task'), description: html(row), x: 900, y: 900 } } })
  check 'REST task created with a description', r3.code == '201' && only(row)['place'] == 'Notes', [r3.code, r3.body]
  row = fresh; r4 = API.call(:patch, "#{base}/#{t.id}", { data: { id: t.id.to_s, type: 'tasks', attributes: { description: html(row) } } })
  check 'REST change of existing Notes is refused as before and leaves no line', r4.code.to_i >= 400 && lines(row).empty?, r4.code
  row = fresh; st.update_columns(text: html(row)); check 'a write around the callbacks is missed at first', lines(row).empty?
  M.repair!; check '... and found by the repair', only(row)['state'] == 'ok'
  row = fresh; src = task; note!(src, html(row)); s = step(src); step_text(s, html(row)); r = result(src); result_text(r, html(row))
  s.duplicate(src.protocol, U) rescue check('step duplicate', false, $!)
  r.duplicate(src, U)
  check 'step and result duplicated', open_places(row) == %w(note result result step step), open_places(row)
  copy = src.reload.deep_clone(U); wait_for { copy.reload.provisioning_status.to_s != 'in_progress' }
  check 'task copied: the copy has its own Notes and step lines', L.open.where(item_id: row.id, task_id: copy.id).pluck(:place).uniq.sort == %w(note step), L.where(item_id: row.id, task_id: copy.id).pluck(:place)
  s2 = step(src); moved = src.protocol.steps.find(s.id).step_texts.first; moved.update!(step: s2)
  check 'text moved to another step: new step name', shown(row).any? { |x| x['place'] == "Step: #{s2.name}" }
end

section 'Notes from the sync server' do
  secret = ENV.fetch('OBT_INTERNAL_SECRET'); editor = person('QA Typist')
  store = lambda do |tsk, base, text, extra = {}|
    req = Net::HTTP::Post.new("/obt/internal/docs/#{tsk.id}", 'Content-Type' => 'application/json', 'X-OBT-Secret' => secret)
    req.body = { base_generation: base, room_id: 'c' * 64, ydoc: Base64.strict_encode64("\x00\x00".b), html: text, mentioned_users: [],
                 seed_digest: Digest::SHA256.hexdigest(tsk.description.to_s) }.merge(extra).to_json
    Net::HTTP.start(BASE.host, BASE.port) { |h| h.request(req) }
  end
  row = fresh; t = task; code = store.(t, 0, html(row), { last_editor_id: editor.id })
  check 'the last person who typed is named', code.code == '200' && only(row).values_at('state', 'by') == ['ok', 'QA Typist'], [code.code, code.body, only(row)]
  other = fresh; code = store.(t, 1, html(row, other))
  check 'an older sync server names nobody: unknown, not the task\'s last changer', code.code == '200' && only(other)['by'].nil?, [code.body, only(other)]
  third = fresh; store.(t, 2, html(third), { last_editor_id: 'x1' })
  check 'a malformed id is ignored', only(third)['by'].nil? && lines(row)[0].removed_at.present?
end

section 'Together or not at all; at the same time' do
  row = fresh; t = task; s = step(t)
  C.transaction { step_text(s, html(row)); raise ActiveRecord::Rollback }
  check 'rolled back text leaves no line', lines(row).empty?
  st = step_text(s, '<p>a</p>'); other = fresh; errors = []; wrong = 0
  30.times do |i|
    errors << pair(-> { StepText.find(st.id).update!(text: html(row) + i.to_s) }, -> { StepText.find(st.id).update!(text: html(other) + i.to_s) })
    now = M.item_ids(StepText.find(st.id).text)
    wrong += 1 unless L.open.where(place: 'step', place_id: st.id).pluck(:item_id) == now
  end
  check 'two saves of one text: the lines match the text that won', wrong.zero? && errors.flatten.compact.empty?, [wrong, errors.flatten.compact.first]
  errors = []; wrong = 0
  30.times do |i|
    x = step_text(s, '<p>a</p>'); row = fresh
    errors << pair(-> { StepText.find_by(id: x.id)&.update!(text: html(row)) }, -> { StepText.find(x.id).destroy! })
    wrong += 1 if L.open.where(place: 'step', place_id: x.id).exists? && !StepText.exists?(x.id)
  end
  check 'save against delete: never an open line of a deleted text', wrong.zero?, [wrong, errors.flatten.compact.map(&:class).tally]
  check 'save against delete: no deadlock', deadlocks(errors).zero?, deadlocks(errors)
  errors = []; wrong = []
  30.times do
    g = step(t); x = step_text(g, html(row)); r = result(t); y = result_text(r, html(row))
    editor = -> { StepText.find_by(id: x.id)&.then { |z| z.with_lock { z.update!(text: html(row) + '2') } } }
    errors << pair(-> { Step.find(g.id).destroy! }, -> { StepText.find_by(id: x.id)&.destroy! }, editor)
    errors << pair(-> { ResultText.find_by(id: y.id)&.destroy! }, -> { ResultText.find_by(id: y.id)&.then { |z| z.with_lock { z.update!(text: html(row) + '2') } } }, -> { Result.find(r.id).discard })
    wrong << :step if StepText.exists?(x.id) || L.open.exists?(place: 'step', place_id: x.id)
    wrong << :result if L.open.exists?(place: 'result', place_id: y.id) && !ResultText.exists?(y.id) # core cannot delete a text once its result is discarded
  end
  check 'step deleted, text deleted and text edited at once: no deadlock, no open line', deadlocks(errors).zero? && wrong.empty?, [wrong.tally, errors.flatten.compact.map { |e| [e.class, e.message[0, 80]] }.tally]
  wrong = 0
  errors = []
  30.times do
    r = result(t); x = result_text(r, '<p>a</p>'); row = fresh
    errors << pair(-> { ResultText.find(x.id).update!(text: html(row)) }, -> { Result.find(r.id).discard })
    wrong += 1 unless only(row)['state'] == 'deleted' || lines(row).empty?
  end
  check 'result text edited while the result is discarded', wrong.zero? && errors.flatten.compact.reject { |e| e.is_a?(ActiveRecord::RecordNotFound) || e.is_a?(NoMethodError) }.empty?, [wrong, errors.flatten.compact.map(&:message).tally]
  errors = []
  30.times do
    x = step_text(s, '<p>a</p>'); row = fresh; x.update_columns(text: html(row))
    errors << pair(-> { M.repair_text('step', x.id) }, -> { StepText.find(x.id).update!(text: '<p>gone</p>') })
    wrong += 1 if L.open.exists?(place: 'step', place_id: x.id)
    y = step_text(s, '<p>a</p>'); y.update_columns(text: html(row))
    errors << pair(-> { M.repair_text('step', y.id) }, -> { StepText.find(y.id).destroy! })
    wrong += 1 if L.open.exists?(place: 'step', place_id: y.id)
  end
  check 'repair against save and delete', wrong.zero? && errors.flatten.compact.empty?, [wrong, errors.flatten.compact.first]
  errors = []
  10.times do
    x = task; row = fresh; note!(x, html(row))
    errors << pair(-> { MyModule.find(x.id).destroy! }, -> { MyModuleRepositoryRow.create!(my_module_id: x.id, repository_row: row, assigned_by: U) })
  end
  check 'task deleted while an item is assigned: no deadlock', deadlocks(errors).zero?, errors.flatten.compact.map(&:class).tally
end

section 'Read-only record' do
  row = fresh; who = person('QA Leaver'); t = task; s = step(t)
  OpenbenchTaskLayout::StockGate.as_job(who.id) { step_text(s, html(row)) }
  UserAssignment.where(user: who).delete_all; StepText.where(last_modified_by_id: who.id).update_all(last_modified_by_id: nil)
  C.lease_connection.execute("SET session_replication_role = replica; DELETE FROM users WHERE id = #{who.id}; SET session_replication_role = DEFAULT")
  check 'account gone: the name stays', only(row)['by'] == 'QA Leaver', only(row)
  l = lines(row).first
  tries = [-> { l.update!(task_name: 'x') }, -> { l.destroy! }, -> { l.delete }, -> { L.create!(l.attributes.except('id')) }]
  check 'saving, deleting and creating lines raise', tries.all? { |f| (f.call; false) rescue $!.is_a?(ActiveRecord::ReadOnlyRecord) }
  check 'no write route', %i(post put patch delete).all? { |v| %w(404 405).include?(WEB.call(v, "/obt/items/#{row.id}/where_used", {}).code) }
  check 'signed out: no data', Client.new.call(:get, "/obt/items/#{row.id}/where_used").code.to_i.between?(300, 499)
end

section 'Repair and first fill' do
  check 'the worker\'s scheduler has the nightly entry', begin
    require 'rufus-scheduler'
    sch = Rufus::Scheduler.new; M.schedule(sch); job = sch.jobs(tag: 'obt_item_mentions').first
    row = fresh; st = step_text(step(task), html(row)); L.where(place: 'step', place_id: st.id).delete_all
    job.call; sch.shutdown
    job.original.start_with?('30 3 * * * ') && only(row)['state'] == 'ok'
  end
  M.repair!
  check 'second repair writes nothing', M.repair!.zero?
  a = fresh; b = fresh; t = task; s = step(t); st = step_text(s, html(a)); gone = step_text(s, html(b))
  L.where(place: 'step', place_id: st.id).update_all(task_name: 'wrong', saved_by_name: 'Keep me'); StepText.where(id: gone.id).delete_all
  StepOrderableElement.where(orderable: gone).delete_all
  extra = fresh; L.insert_all([lines(a)[0].attributes.except('id').merge('item_id' => extra.id)])
  n = M.repair!
  check 'wrong name, extra line and vanished text repaired', n == 3 && lines(a)[0].task_name == t.name && lines(a)[0].saved_by_name == 'Keep me' &&
                                                            lines(extra)[0].removed_at && lines(b)[0].deleted_at && lines(b)[0].deleted_by_name.nil?, n
  r = result(t); row = fresh; result_text(r, html(row)); r.discard
  C.transaction do
    before = L.open.order(:place, :place_id, :item_id).pluck(:place, :place_id, :item_id)
    L.delete_all; OpenbenchTaskLayout::LinkHistory.where(kind: 'result_discarded').delete_all
    M.repair!
    check 'filling an empty table gives the same open lines', L.open.order(:place, :place_id, :item_id).pluck(:place, :place_id, :item_id) == before
    l = OpenbenchTaskLayout::WhereUsed.new(row, U).as_json[:mentioned][:lines]
    check 'a result discarded earlier is red, person unknown', l.size == 1 && l[0][:state] == 'deleted' && l[0][:deleted_at] && l[0][:deleted_by].nil?, l
    raise ActiveRecord::Rollback
  end
end

section 'Used, assigned, limits, teams' do
  row = item(INV, 10); t = task; assign(t, row); idle = task; assign(idle, row); consume!(t, row, 2)
  pnl = panel(row)
  check 'used with amount and unit; assigned apart', pnl['used']['total'] == 1 && pnl['used']['lines'][0].values_at('task', 'text', 'by', 'at', 'assigned_by') == [t.name, 'used 2 vials', nil, nil, nil] &&
                                                     pnl['assigned']['lines'].map { |l| l['task'] } == [idle.name], pnl
  big = item(INV, 100); assign(t, big); consume!(t, big, 10); check 'amount 10 is not shown as 1', panel(big)['used']['lines'][0]['text'] == 'used 10 vials', panel(big)
  row = fresh; s = step(t); queries = lambda do
    n = 0; sub = ActiveSupport::Notifications.subscribe('sql.active_record') { |*, p| n += 1 unless p[:name] == 'SCHEMA' || p[:cached] }
    OpenbenchTaskLayout::WhereUsed.new(row, U).as_json; ActiveSupport::Notifications.unsubscribe(sub); n
  end
  2.times { step_text(s, html(row)) }; queries.call; few = queries.call
  199.times { s.step_texts.create!(text: html(row)) }; many = queries.call
  pnl = panel(row)['mentioned']
  check '201 lines: 200 shown, total 201, all on request', pnl['total'] == 201 && pnl['lines'].size == 200 && panel(row, all: true)['mentioned']['lines'].size == 201
  check 'the number of queries does not grow', few == many, [few, many]
  team = Team.create!(name: uniq('Team'), created_by: U); UserAssignment.find_or_create_by!(assignable: team, user: U) { |a| a.user_role = UserRole.find_predefined_owner_role; a.assigned = :manually; a.assigned_by = U }
  guest = person('QA Guest', team); gc = Client.new.sign_in(guest.email, PASSWORD)
  shared = item(inventory); inv = shared.repository
  mine = task; note!(mine, html(shared)); theirs = task(experiment(project(team))); note!(theirs, html(shared)); assign(theirs, shared)
  check 'other team, not shared: no access', gc.call(:get, "/obt/items/#{shared.id}/where_used").code == '404'
  TeamSharedObject.create!(team: team, shared_object: Repository.find(inv.id), permission_level: :shared_read)
  inv.team_assignments.create!(team: team, user_role: UserRole.find_predefined_viewer_role, assigned_by: U, assigned: :manually)
  check 'shared inventory: each team sees the lines of its own tasks', shown(shared, gc).map { |l| l['task'] } == [theirs.name] && shown(shared, OTHER).map { |l| l['task'] } == [mine.name], [shown(shared, gc), shown(shared, OTHER)]
  TeamSharedObject.where(team: team).delete_all; TeamAssignment.where(team: team, assignable: inv).delete_all
  check 'share taken back: the lab still sees only its own', shown(shared, OTHER).map { |l| l['task'] } == [mine.name] && panel(shared, OTHER)['assigned']['total'].zero?
end

section 'Import of another team' do
  team = Team.create!(name: uniq('Exported'), created_by: U)
  UserAssignment.find_or_create_by!(assignable: team, user: U) { |a| a.user_role = UserRole.find_predefined_owner_role; a.assigned = :manually; a.assigned_by = U }
  inv = inventory(team: team); row = item(inv); outside = fresh
  t = task(experiment(project(team))); note!(t, "<p>#{tok(row, 'In')} #{tok(outside, 'Outside')}</p>")
  st = step_text(step(t), "<p>#{tok(row, 'In').sub(']', '~3]').sub('[#', "[#x~rep_item~#{row.id.base62_encode} ")} #{tok(outside, 'Outside')}</p>"); rt = result_text(result(t), html(row))
  [st, rt].each { |x| x.update_columns(last_modified_by_id: U.id) }
  before = lines(row).map(&:attributes) + lines(outside).map(&:attributes)
  exporter = ModelExporters::TeamExporter.new(team.id); exporter.export_to_dir
  dir = exporter.instance_variables.map { |v| exporter.instance_variable_get(v) }.grep(String).find { |x| File.exist?("#{x}/team_export.json") }
  file = "#{dir}/team_export.json"; File.write(file, File.read(file).gsub(U.email, 'imported@example.org')) # as on another server
  $stdout = File.open(File::NULL, 'w'); begin; TeamImporter.new.import_from_dir(dir); ensure; $stdout = STDOUT; end
  FileUtils.rm_rf(dir)
  neu = Team.order(:id).last; nrow = RepositoryRow.joins(:repository).find_by(repositories: { team_id: neu.id }, name: row.name)
  nt = MyModule.joins(experiment: :project).find_by(projects: { team_id: neu.id })
  texts = [nt.description, nt.protocol.steps.first.step_texts.first.text, nt.results.first.result_texts.first.text]
  check 'imported Notes, step and result point to the imported item in the database', neu.id != team.id && texts.all? { |x| M.item_ids(x) == [nrow.id] }, texts
  check 'an item outside the export became plain text', texts.first(2).all? { |x| x.include?('Outside') && !x.include?('#Outside') }, texts
  check 'three lines for the imported item, none added elsewhere', open_places(nrow) == %w(note result step) && lines(row).map(&:attributes) + lines(outside).map(&:attributes) == before
  check 'nobody is wrongly credited', lines(nrow).all? { |l| l.saved_by_id.nil? || neu.users.exists?(l.saved_by_id) }, lines(nrow).map(&:saved_by_name)
  host = project; keep = task(experiment(host)); note!(keep, html(row) + "<p>[#t~tsk~1] [#e~exp~1]</p>"); old = keep.reload.description
  tpl = Dir.glob(Rails.root.join('app/assets/templates/experiment_*')).first
  if tpl
    $stdout = File.open(File::NULL, 'w'); begin; e = TeamImporter.new.import_experiment_template_from_dir(tpl, host.id, U.id); ensure; $stdout = STDOUT; end
    check 'experiment template import works and leaves existing Notes alone', e.my_modules.any? && keep.reload.description == old
  end
  check 'recording is on again afterwards', (r = fresh; step_text(step(task), html(r)); only(r)['state'] == 'ok')
end

section 'Links in Notes' do
  row = fresh; tags = [{ kind: 'item', id: row.id.base62_encode }]; t = task
  ask = -> { json(WEB.call(:post, '/obt/mentions/resolve', { task_id: t.id, tags: tags }))['tags'][0] }
  a = ask.call; check 'an item chip gets its links', a['url'] == "/repositories/#{INV.repo.id}/repository_rows/#{row.id}" && a['archived'] == false && WEB.call(:get, a['inventory_url'], form: true).code == '200', a
  row.archive!(U); a = ask.call; check 'archived item: still named and linked, marked archived', a['state'] == 'ok' && a['archived'] == true, a
  check 'the picker offers active items only', json(WEB.call(:get, "/obt/mentions/search?task_id=#{t.id}&q=#{ERB::Util.url_encode(row.name)}"))['inventory'].empty?
end

finish!
