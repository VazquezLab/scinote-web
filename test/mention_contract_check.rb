# SPDX-License-Identifier: MPL-2.0
# Contract + authorization check for @mentions and the sync add-on's internal API.
# Run ONLY through .trial/bin/contract.sh: it clones the dev DB into a disposable database (scinote_obt_contract) with its own job worker.
# Strict: exact statuses, response shapes, ids and order; any fixture or assertion failure => exit 1.
require 'securerandom'
include Warden::Test::Helpers
Warden.test_mode!
ActionController::Base.allow_forgery_protection = false
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs) if defined?(ActiveRecord::QueryLogs)   # integration requests clear execution context
Rails.logger.level = Logger::WARN
ActiveRecord::Base.logger = nil
DB = ActiveRecord::Base.connection.current_database
abort "refusing to run against #{DB}: use .trial/bin/contract.sh (isolated database)" unless DB == 'scinote_obt_contract'

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end
def finish!
  failed = RESULTS.reject { |_, ok| ok }
  puts "SUMMARY: #{RESULTS.size - failed.size}/#{RESULTS.size} passed" + (failed.empty? ? '' : "  FAILED: #{failed.map(&:first).join(' | ')}")
  $stdout.flush
  exit!(failed.empty? && RESULTS.any? ? 0 : 1)   # exit! : a plain exit inside `rails runner` trips the executor's error reporter
end
def session_for(user)
  s = ActionDispatch::Integration::Session.new(Rails.application); s.host! 'localhost'
  login_as(user, scope: :user) if user
  s
end
def mkuser(tag)
  u = User.new(full_name: "OBT check #{tag}", initials: 'OC', email: "obt-#{tag}@example.invalid", password: (pw = "Aa1!#{SecureRandom.hex(8)}"), password_confirmation: pw)
  u.skip_confirmation! if u.respond_to?(:skip_confirmation!)
  u.confirmed_at ||= Time.current
  u.save!(validate: false)
  u
end
def join(user, team, role, by)
  UserAssignment.create!(user: user, assignable: team, user_role: UserRole.find_by!(name: role), assigned: :manually, assigned_by: by)
  user.update_columns(current_team_id: team.id)
end
def json(body) = (JSON.parse(body) rescue nil)
def shape_search?(j) = j.is_a?(Hash) && j['people'].is_a?(Array) && j['inventory'].is_a?(Array)

team = Team.first; admin = User.first; task = MyModule.find(3)
h = Object.new.extend(Canaid::Helpers::PermissionsHelper)

begin
  # ---------- fixtures created BEFORE any HTTP session (core callbacks need execution context) ----------
  member_before = mkuser('member-before'); join(member_before, team, 'User', admin)
  pp_ = Project.create!(name: 'OBT private project', team: team, created_by: admin)
  ex = Experiment.create!(name: 'OBT exp', project: pp_, created_by: admin, last_modified_by: admin)
  private_task = MyModule.create!(name: 'OBT private task', experiment: ex, created_by: admin, last_modified_by: admin, x: 0, y: 0)
  team2 = Team.create!(name: 'OBT second team', created_by: admin)
  multi = mkuser('multi-team'); join(multi, team, 'User', admin); join(multi, team2, 'Owner', admin)   # selected team = team2
  outsider = mkuser('outsider')
  # crowding premise made explicit: many team-visible tasks that match "p" and will be fresher than any inventory row
  crowd_exp = task.experiment
  25.times { |i| MyModule.create!(name: "p-crowd task #{i}", experiment: crowd_exp, created_by: admin, last_modified_by: admin, x: 100 + i, y: 100) }
  # P1 store-contract tasks (created BEFORE any integration session: sessions clear the execution context)
  mk_task = ->(name, desc) { MyModule.create!(name: name, description: desc, experiment: crowd_exp, created_by: admin, last_modified_by: admin, x: 300 + rand(1000), y: 300) }
  t1 = mk_task.('OBT p1 a', '<p>legacy <strong>note</strong></p>')
  t2 = mk_task.('OBT p1 b', '<p>original <img src="x.png"></p>')
  OpenbenchTaskLayout::TaskNote.create!(my_module: t2, markdown: "# toast\n", revision: 1)
  t3 = mk_task.('OBT p1 c', '<p>seed</p>')
  t4 = mk_task.('OBT p1 d', '<p>arch</p>')
  t4.update_columns(archived: true)
  check 'fixtures: private task + second team + personas + crowding tasks', true
rescue StandardError => e
  check 'fixtures: private task + second team + personas + crowding tasks', false, "#{e.class}: #{e.message.lines.first&.strip}"
  finish!
end

begin
  as_admin = session_for(admin)
  as_admin.post "/teams/#{team.id}/repositories", params: { repository: { name: 'OBT Shared', default_public_user_role_id: UserRole.find_by!(name: 'Viewer').id } }
  check 'create shared inventory via real flow', as_admin.response.status == 200, "HTTP #{as_admin.response.status}"
  as_admin.post "/teams/#{team.id}/repositories", params: { repository: { name: 'OBT Private' } }
  check 'create private inventory via real flow', as_admin.response.status == 200, "HTTP #{as_admin.response.status}"
  shared = Repository.find_by!(name: 'OBT Shared'); priv = Repository.find_by!(name: 'OBT Private')
  shared_rows = (1..30).map { |i| shared.repository_rows.create!(name: "Shared plasmid #{i}", created_by: admin, last_modified_by: admin) }
  private_rows = (1..10).map { |i| priv.repository_rows.create!(name: "PRIVATE-CONFIDENTIAL plasmid #{i}", created_by: admin, last_modified_by: admin) }
  archived_row = shared.repository_rows.create!(name: 'Archived plasmid zeta', created_by: admin, last_modified_by: admin)
  archived_row.update_columns(archived: true, archived_on: Time.current, archived_by_id: admin.id)
  member_after = mkuser('member-after'); join(member_after, team, 'User', admin)
rescue StandardError => e
  check 'inventory fixtures via real flow', false, "#{e.class}: #{e.message.lines.first&.strip}"
  finish!
end

ready = ->(u) { Object.new.extend(Canaid::Helpers::PermissionsHelper).can_read_repository?(User.find(u.id), Repository.find(shared.id)) }
deadline = Time.now + 90
sleep 1 until (ready.(member_before) && ready.(member_after)) || Time.now > deadline
check 'worker propagated inventory access (member joined before / after)', ready.(member_before) && ready.(member_after)
check 'private inventory not readable by members', !h.can_read_repository?(User.find(member_before.id), Repository.find(priv.id))
[Project, Experiment, MyModule].each { |k| k.update_all(updated_at: Time.current + 1.hour) }   # disposable DB: tasks become the freshest rows

search = ->(u, tid, q) { s = session_for(u); s.get '/obt/mentions/search', params: { task_id: tid, q: q }; [s.response.status, json(s.response.body), s.response.body] }
resolve = ->(u, tid, tags) { s = session_for(u); s.post '/obt/mentions/resolve', params: { task_id: tid, tags: tags }, as: :json; [s.response.status, json(s.response.body), s.response.body] }
names_of = ->(j) { j['inventory'].map { |i| i['name'] } }

core_items = SmartAnnotation.new(User.find(member_before.id), team, 'p').global_search[:items]
check "crowding premise: core's own global search for 'p' shows NO inventory rows for a member", core_items.none? { |i| i[:type] == 'rep_item' }, "#{core_items.size} items, types=#{core_items.map { |i| i[:type] }.uniq.join(',')}"

# ---------- search ----------
st, j, = search.(admin, task.id, 'plasmid')
check 'owner search: 200 + shape', st == 200 && shape_search?(j), "HTTP #{st}"
st, j, = search.(admin, task.id, 'PRIVATE')
check 'owner sees private inventory items', st == 200 && shape_search?(j) && names_of.(j).any? && names_of.(j).all? { |n| n.start_with?('PRIVATE-CONFIDENTIAL') }
[member_before, member_after].each_with_index do |m, i|
  st, j, body = search.(m, task.id, 'plasmid')
  invs = st == 200 && shape_search?(j) ? j['inventory'].map { |x| x['inventory'] } : []
  check "member[#{i}] search: 200, shared items present, nothing from private inventories", st == 200 && shape_search?(j) &&
        names_of.(j).any? { |n| n.start_with?('Shared plasmid') } && (invs & ['OBT Private', 'OBT UI Private']).empty?, invs.uniq.join(', ')
  check "member[#{i}] search: no private names/inventory in body", !body.include?('PRIVATE-CONFIDENTIAL') && !body.include?('OBT Private')
  st, j, body = search.(m, task.id, 'PRIVATE')
  check "member[#{i}] search 'PRIVATE': empty, no leak", st == 200 && shape_search?(j) && j['inventory'].empty? && !body.include?('CONFIDENTIAL')
  st, j, = search.(m, task.id, 'p')
  check "member[#{i}] crowding: '@p' lists inventory although tasks are newer", st == 200 && shape_search?(j) && j['inventory'].size.positive?
end
st, j, = search.(admin, task.id, 'p')
check 'caps: <= 8 per section', st == 200 && shape_search?(j) && j['inventory'].size <= 8 && j['people'].size <= 8
st, j, = search.(admin, task.id, 'Archived plasmid zeta')
check 'archived rows are not suggested', st == 200 && shape_search?(j) && j['inventory'].empty?
st, j, = search.(admin, task.id, 'OBT check')
people = st == 200 && shape_search?(j) ? j['people'].map { |p| p['name'] } : []
check 'people: team members found, non-members absent', people.include?('OBT check member-before') && people.include?('OBT check multi-team') && !people.include?('OBT check outsider'), people.join(', ')

# ---------- access control ----------
check 'non-member: search 403', search.(outsider, task.id, 'plasmid').first == 403
check 'non-member: resolve 403', resolve.(outsider, task.id, [{ kind: 'item', id: shared_rows.first.id.base62_encode }]).first == 403
check 'team member w/o task access: search 403', search.(member_before, private_task.id, 'plasmid').first == 403
check 'team member w/o task access: resolve 403', resolve.(member_before, private_task.id, []).first == 403
check 'owner can use the private task', search.(admin, private_task.id, 'plasmid').first == 200
s = session_for(nil); s.get '/obt/mentions/search', params: { task_id: task.id, q: 'p' }
check 'unauthenticated: redirected, no data', [301, 302, 401].include?(s.response.status) && !s.response.body.include?('plasmid'), "HTTP #{s.response.status}"
check 'unknown task: 404', search.(admin, 999_999_999, 'p').first == 404

# ---------- resolve (exact ids, order, length) ----------
srow, prow = shared_rows.first, private_rows.first
tags = [{ kind: 'item', id: srow.id.base62_encode }, { kind: 'item', id: prow.id.base62_encode },
        { kind: 'user', id: member_before.id.base62_encode }, { kind: 'user', id: outsider.id.base62_encode },
        { kind: 'item', id: 'zzzzzz' }, { kind: 'item', id: 'bad id!' }, { kind: 'bogus', id: 'abc' }, { kind: 'item', id: archived_row.id.base62_encode }]
expect_owner = %w(ok ok ok unavailable unavailable unavailable unavailable unavailable)
expect_member = %w(ok unavailable ok unavailable unavailable unavailable unavailable unavailable)
[[admin, expect_owner, 'owner'], [member_before, expect_member, 'member']].each do |u, expect, label|
  st, j, body = resolve.(u, task.id, tags)
  r = j.is_a?(Hash) && j['tags'].is_a?(Array) ? j['tags'] : []
  check "#{label} resolve: 200, same length, states in order", st == 200 && r.size == tags.size && r.map { |t| t['state'] } == expect, r.map { |t| t['state'] }.join(',')
  valid_idx = [0, 1, 2, 3, 4, 7]
  check "#{label} resolve: valid entries echo exact kind+id", valid_idx.all? { |i| r[i] && r[i]['kind'] == tags[i][:kind] && r[i]['id'] == tags[i][:id] }
  check "#{label} resolve: invalid entries are not echoed", [5, 6].all? { |i| r[i] && !r[i].key?('id') && !r[i].key?('kind') }
  check "#{label} resolve: unavailable entries carry no name/code", r.select { |t| t['state'] == 'unavailable' }.none? { |t| t.key?('name') || t.key?('code') }
  next unless label == 'member'

  check 'member resolve: no private name/code/inventory leaked', !body.include?('PRIVATE-CONFIDENTIAL') && !body.include?(prow.code) && !body.include?('OBT Private')
end
st, j, = resolve.(admin, task.id, Array.new(250) { { kind: 'item', id: srow.id.base62_encode } })
check 'resolve caps at 200 tags', st == 200 && j.is_a?(Hash) && j['tags'].size == 200
big = { tags: Array.new(4000) { { kind: 'item', id: 'abcdefghijkl' } } }
s = session_for(admin); s.post '/obt/mentions/resolve', params: { task_id: task.id, tags: big[:tags] }, as: :json
check 'resolve body > 64 KB -> 413 from the Rack middleware (before Rails parses params)', s.response.status == 413 && s.response.headers['x-obt-limit'] == '1', "HTTP #{s.response.status}"
login_as(admin, scope: :user)
env = Rack::MockRequest.env_for("/obt/mentions/resolve?task_id=#{task.id}", method: 'POST', input: big.to_json, 'CONTENT_TYPE' => 'application/json', 'HTTP_HOST' => 'localhost')
env.delete('CONTENT_LENGTH')
st, hdrs, = Rails.application.call(env)
check 'resolve body limit also without Content-Length -> 413 from the middleware', st == 413 && hdrs['x-obt-limit'] == '1'
s = session_for(admin); s.post '/obt/mentions/resolve.json', params: { task_id: task.id, tags: big[:tags] }, as: :json
check 'format suffix is not routable: POST /obt/mentions/resolve.json -> 404 (cannot bypass the body limit)', s.response.status == 404, "HTTP #{s.response.status}"
s = ActionDispatch::Integration::Session.new(Rails.application); s.host! 'localhost'
s.get "/obt/internal/docs/#{task.id}.json", headers: { 'X-OBT-Secret' => ENV.fetch('OBT_INTERNAL_SECRET') }
check 'format suffix is not routable on the internal API either -> 404', s.response.status == 404, "HTTP #{s.response.status}"

# ---------- parity: suggestion == resolve == core-rendered chip, for the SAME viewer ----------
mb = User.find(member_before.id)
st, j, = search.(member_before, task.id, 'Shared plasmid')
items = st == 200 && shape_search?(j) ? j['inventory'] : []
st2, j2, = resolve.(member_before, task.id, items.map { |i| { kind: 'item', id: i['id'] } })
res = j2.is_a?(Hash) ? j2['tags'] : []
check 'parity items: status 200, every suggestion resolves to exactly the same kind+id+name+code', st2 == 200 && items.any? && res.size == items.size &&
      items.each_with_index.all? { |i, k| res[k] && res[k]['state'] == 'ok' && res[k]['kind'] == 'item' && res[k]['id'] == i['id'] && res[k]['name'] == i['name'] && res[k]['code'] == i['code'] }
core_label = lambda do |user, id|   # core renders <a class="sa-link"><span class="sa-type">TYPE</span>NAME </a>: the label is the link text without the type badge
  link = Nokogiri::HTML.fragment(SmartAnnotations::TagToHtml.new(user, team, OpenbenchTaskLayout::MentionAdapter.token('item', id)).html).at_css('a.sa-link')
  link&.css('.sa-type')&.each(&:remove)
  link&.text&.strip
end
check 'parity items: core renders each suggested chip with EXACTLY that name (so "plasmid 1" != "plasmid 10")', items.any? && items.all? { |i| core_label.(mb, i['id']) == i['name'] }
check 'name and code differ (code shown separately)', items.all? { |i| i['code'].present? && i['code'] != i['name'] }
st, j, = search.(member_before, task.id, 'OBT check')
ppl = st == 200 && shape_search?(j) ? j['people'] : []
st2, j2, = resolve.(member_before, task.id, ppl.map { |p| { kind: 'user', id: p['id'] } })
res = j2.is_a?(Hash) ? j2['tags'] : []
check 'parity people: status 200, every suggestion resolves to exactly the same kind+id+name', st2 == 200 && ppl.any? && res.size == ppl.size &&
      ppl.each_with_index.all? { |p, k| res[k] && res[k]['state'] == 'ok' && res[k]['kind'] == 'user' && res[k]['id'] == p['id'] && res[k]['name'] == p['name'] }
st, j, = resolve.(member_before, task.id, [{ kind: 'item', id: archived_row.id.base62_encode }])
check 'archived item: member resolve -> unavailable with no name', st == 200 && j['tags'] == [{ 'kind' => 'item', 'id' => archived_row.id.base62_encode, 'state' => 'unavailable' }], j.inspect

# ---------- token contract against core's renderer ----------
ok_tok = OpenbenchTaskLayout::MentionAdapter.token('item', srow.id.base62_encode)
pr_tok = OpenbenchTaskLayout::MentionAdapter.token('item', prow.id.base62_encode)
check 'token text matches core grammar (items + users)', ok_tok.match?(SmartAnnotations::TagToHtml::ITEMS_REGEX) && OpenbenchTaskLayout::MentionAdapter.token('user', 'abc').match?(SmartAnnotations::TagToHtml::USER_REGEX)
check 'core shows the private item to its owner', SmartAnnotations::TagToHtml.new(admin, team, pr_tok).html.include?(prow.name)
check 'core hides the private item from a member', !SmartAnnotations::TagToHtml.new(mb, team, pr_tok).html.include?('PRIVATE-CONFIDENTIAL')
check 'token text carries no names', !ok_tok.include?('plasmid') && !pr_tok.include?('PRIVATE')
begin
  OpenbenchTaskLayout::MentionAdapter.token('item', '1]~[x'); check 'token rejects malformed ids', false
rescue ArgumentError
  check 'token rejects malformed ids', true
end

# ---------- internal API: credentials and team context ----------
internal = ENV.fetch('OBT_INTERNAL_SECRET'); ticket_secret = ENV.fetch('OBT_TICKET_SECRET')
api = ->(path, secret, method: :get, params: {}) { s = ActionDispatch::Integration::Session.new(Rails.application); s.host! 'localhost'; s.send(method, path, params: params, headers: secret ? { 'X-OBT-Secret' => secret } : {}, as: (method == :post ? :json : nil)); [s.response.status, json(s.response.body)] }
check 'internal docs: no secret -> 403', api.("/obt/internal/docs/#{task.id}", nil).first == 403
check 'internal docs: TICKET secret is rejected (separate credentials)', api.("/obt/internal/docs/#{task.id}", ticket_secret).first == 403
check 'internal docs: internal secret -> 200', api.("/obt/internal/docs/#{task.id}", internal).first == 200
st, j = api.('/obt/internal/authz', internal, method: :post, params: { user_id: multi.id, my_module_id: task.id })
check 'authz in the TASK team context (user selected another team)', st == 200 && j['can_read'] == true, j.inspect
check 'authz did not change the stored selected team', User.find(multi.id).current_team_id == team2.id
st, j = api.('/obt/internal/authz', internal, method: :post, params: { user_id: outsider.id, my_module_id: task.id })
check 'authz: non-member cannot read', st == 200 && j['can_read'] == false && j['can_edit'] == false
st, j = api.('/obt/internal/authz', internal, method: :post, params: { user_id: member_before.id, my_module_id: private_task.id })
check 'authz: team member without task access cannot read', st == 200 && j['can_read'] == false
check 'authz: TICKET secret is rejected', api.('/obt/internal/authz', ticket_secret, method: :post, params: { user_id: admin.id, my_module_id: task.id }).first == 403

# ---------- P1: store contract (paired Yjs + mirror commit, drift, originals, limits) ----------
sha = ->(t) { Digest::SHA256.hexdigest(t.to_s) }
ydoc_b64 = Base64.strict_encode64("\x00\x00".b)   # opaque to Rails
rid = 'a' * 64; rid2 = 'b' * 64   # room identities (opaque hex to Rails)
st, j = api.("/obt/internal/docs/#{t1.id}", internal)
check 'p1 GET no doc -> generation 0 + seed_html = description', st == 200 && j['generation'] == 0 && j['seed_html'] == t1.description && j['approved_digests'] == [] && j['toast_markdown'] == false, j.inspect
seed = sha.(t1.description)
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>hi [@user~abc]</p><script>alert(1)</script>', seed_digest: seed, schema_fp: 'f' * 16 })
t1.reload; doc = OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: t1.id)
check 'p1 first commit -> 200 gen 1', st == 200 && j['generation'] == 1, "#{st} #{j}"
check 'p1 mirror written + sanitized (no script, token kept)', t1.description.include?('[@user~abc]') && !t1.description.include?('script'), t1.description
check 'p1 doc stores seed + mirrored digest + room id + schema fp', doc&.seed_digest == seed && doc&.mirrored_digest == sha.(t1.description) && doc&.room_id == rid && doc&.schema_fp == 'f' * 16
check 'p1 no external version when the description did not drift', OpenbenchTaskLayout::NoteVersion.where(my_module_id: t1.id).none?
st, j = api.("/obt/internal/docs/#{t1.id}", internal)
check 'p1 GET existing doc -> state + seed_digest', st == 200 && j['generation'] == 1 && j['seed_digest'] == seed && j['ydoc'] == ydoc_b64 && j['room_id'] == rid
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid2, base_generation: 1, ydoc: ydoc_b64, html: '<p>other history</p>' })
check 'p1 commit from ANOTHER room identity -> 409 replaced, nothing written', st == 409 && j['error'] == 'replaced' && j['room_id'] == rid && OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: t1.id).generation == 1, "#{st} #{j}"
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: 'nothex', base_generation: 1, ydoc: ydoc_b64, html: '<p>x</p>' })
check 'p1 malformed room_id -> 422', st == 422, st.to_s
external = '<p>edited via the API</p>'
t1.update_column(:description, external)
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid, base_generation: 1, ydoc: ydoc_b64, html: '<p>editor wins</p>' })
v = OpenbenchTaskLayout::NoteVersion.where(my_module_id: t1.id, kind: 'external').last
check 'p1 drift: external description preserved, then mirror written', st == 200 && v&.content == external && t1.reload.description == '<p>editor wins</p>', "#{st} #{v&.content}"
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>x</p>', seed_digest: seed })
check 'p1 second first-commit -> 409 with the winner seed_digest + room id + schema fp', st == 409 && j['generation'] == 2 && j['seed_digest'] == seed && j['room_id'] == rid && j.key?('schema_fp'), "#{st} #{j&.except('ydoc')}"
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid, base_generation: 2, ydoc: ydoc_b64, html: "<p>#{'a' * 1_000_001}</p>" })
check 'p1 mirror over the rich-text limit -> 413, nothing committed', st == 413 && OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: t1.id).generation == 2, st.to_s

seed2 = sha.(t2.description)
st, _ = api.("/obt/internal/docs/#{t2.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: seed2, seed_html: '<p>tampered</p>' })
check 'p1 seed_html not matching seed_digest -> 422, nothing written', st == 422 && OpenbenchTaskLayout::NoteDoc.where(my_module_id: t2.id).none?, st.to_s
st, _ = api.("/obt/internal/docs/#{t2.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: seed2, seed_html: t2.description })
kinds = OpenbenchTaskLayout::NoteVersion.where(my_module_id: t2.id).pluck(:kind).sort
check 'p1 first commit preserves original HTML + Toast UI markdown', st == 200 && kinds == %w(original_html original_markdown), "#{st} #{kinds}"

st, j = api.("/obt/internal/docs/#{t3.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: sha.('<p>other</p>') })
check 'p1 description changed since the seed -> 409 seed_changed, nothing written', st == 409 && j['error'] == 'seed_changed' && j['seed_digest'] == sha.('<p>seed</p>') && OpenbenchTaskLayout::NoteDoc.where(my_module_id: t3.id).none? && OpenbenchTaskLayout::NoteVersion.where(my_module_id: t3.id).none? && t3.reload.description == '<p>seed</p>', "#{st} #{j}"

st, j = api.("/obt/internal/docs/#{t4.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: sha.('<p>arch</p>') })
check 'p1 archived task -> 403 readonly, nothing written', st == 403 && j['error'] == 'readonly' && OpenbenchTaskLayout::NoteDoc.where(my_module_id: t4.id).none?, "#{st} #{j}"
st, _ = api.('/obt/internal/docs/999999999', internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: 'x' })
check 'p1 unknown task -> 404', st == 404, st.to_s
finish!
