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
abort "refusing to run against #{DB}: use .trial/bin/contract.sh or guards.sh (isolated database)" unless %w(scinote_obt_contract scinote_obt_guards).include?(DB)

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
sha = ->(t) { Digest::SHA256.hexdigest(t.to_s) }
ydoc_b64 = Base64.strict_encode64("\x00\x00".b)   # opaque to Rails
rid = 'a' * 64; rid2 = 'b' * 64   # room identities (opaque hex to Rails)
def shape_search?(j) = j.is_a?(Hash) && j['people'].is_a?(Array) && j['inventory'].is_a?(Array)

team = Team.first; admin = User.first; task = MyModule.find_by(id: 3) or abort('needs the example task 3: a clone of the dev database (contract.sh / guards.sh)')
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
  # same-name team members (bugs-codex/notes-mention-picker-indistinguishable-people.md) + a confirmed match who is only in team2
  twins = %w(twin-a twin-b).map { |t| u = mkuser(t); u.update_columns(full_name: 'OBT check twin'); join(u, team, 'User', admin); u }
  twin_other = mkuser('twin-other-team'); twin_other.update_columns(full_name: 'OBT check twin'); join(twin_other, team2, 'User', admin)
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
  t5 = mk_task.('OBT p1 e', '<p>lossy seed</p>')
  t6 = mk_task.('OBT p1 notify', "<p>already mentioned: [@Admin~#{Base62.encode(admin.id)}]</p>")
  # a note committed BEFORE notifications existed (mention set unknown = NULL) that already mentions member_before
  t7 = mk_task.('OBT p1 pre-notify', "<p>old mention: [@M~#{Base62.encode(member_before.id)}]</p>")
  OpenbenchTaskLayout::NoteDoc.create!(my_module_id: t7.id, ydoc: "\x00\x00".b, generation: 1, room_id: 'f' * 64,
                                       mirrored_digest: Digest::SHA256.hexdigest(t7.description), mentioned_user_ids: nil)
  t8 = mk_task.('OBT p1 sweep', '<p>sweep</p>')
  t9 = mk_task.('OBT p1 legacy toast', '<p>toast html</p>')
  OpenbenchTaskLayout::TaskNote.create!(my_module: t9, markdown: "# Toast note\n- [x] done\n", revision: 3)
  # images: one owned by the shared task, one owned by the private task (a "foreign" token for the shared task)
  png = Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
  mkimg = ->(owner) { a = TinyMceAsset.create!(team: team, object: owner, saved: true, estimated_size: png.bytesize); a.image.attach(io: StringIO.new(png), filename: 'obt.png', content_type: 'image/png'); a }
  own_img = mkimg.(task); foreign_img = mkimg.(private_task)
  # restore an earlier version: one task per scenario group (created BEFORE any session)
  tr = mk_task.('OBT restore', '<p>restore seed</p>')
  tr_drift = mk_task.('OBT restore drift', '<p>drift seed</p>')
  # selected-team regression: a non-member of `team` whose selection is team2, and a team-1 task `multi` may edit (task-level Owner)
  other_only = mkuser('other-team'); join(other_only, team2, 'User', admin)
  te = mk_task.('OBT team ctx edit', '<p>team ctx seed</p>')
  UserAssignment.create!(user: multi, assignable: te, user_role: UserRole.find_by!(name: 'Owner'), assigned: :manually, assigned_by: admin)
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
check 'people: every suggestion carries the member\'s email (core\'s @-picker shows it to team readers)',
      st == 200 && j['people'].any? && j['people'].all? { |p| p['email'].is_a?(String) && p['email'] == User.find(p['id'].base62_decode).email }
st, j, body = search.(member_before, task.id, 'OBT check twin')
tw = st == 200 && shape_search?(j) ? j['people'] : []
check 'same-name people: both twins listed, distinguishable by email, in id order', tw.map { |p| p['id'] } == twins.map { |u| u.id.base62_encode } &&
      tw.map { |p| p['name'] }.uniq == ['OBT check twin'] && tw.map { |p| p['email'] } == twins.map(&:email), tw.inspect
check 'same-name people: a user only in another team is absent and their email never sent', !body.to_s.include?(twin_other.email) && !body.to_s.include?(outsider.email)
st, j, = search.(member_before, task.id, twins[1].email.split('@').first)
check 'email fragment finds exactly that twin', st == 200 && j['people'].map { |p| p['id'] } == [twins[1].id.base62_encode], j.inspect
st, j, = resolve.(member_before, task.id, twins.map { |u| { kind: 'user', id: u.id.base62_encode } })
check 'resolve (chips) stays name-only: no email', st == 200 && j['tags'].size == 2 && j['tags'].all? { |t| t['state'] == 'ok' && !t.key?('email') }, j.inspect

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
# last one: an archived item keeps its name and link (as in core's own links), marked archived
expect_owner = %w(ok ok ok unavailable unavailable unavailable unavailable ok)
expect_member = %w(ok unavailable ok unavailable unavailable unavailable unavailable ok)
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
check 'archived item: member resolve -> name and link, marked archived', st == 200 && j['tags'].size == 1 && j['tags'][0].values_at('state', 'name', 'archived') == ['ok', archived_row.name, true], j.inspect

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

# ---------- P1: image tokens resolve ONLY to images owned by the task (task-bound, permission-checked) ----------
img = ->(u, tid, tokens) { s = session_for(u); s.post '/obt/images/resolve', params: { task_id: tid, tokens: tokens }, as: :json; [s.response.status, json(s.response.body)] }
own_t = Base62.encode(own_img.id); foreign_t = Base62.encode(foreign_img.id)
st, j = img.(admin, task.id, [own_t, foreign_t, 'zzzz'])
check 'images: own token resolves to a blob path', st == 200 && j.dig('images', own_t).to_s.include?('/rails/active_storage/blobs/'), "#{st} #{j}"
check 'images: a FOREIGN token (another task) does not resolve', st == 200 && j['images'].key?(foreign_t) && j.dig('images', foreign_t).nil?, j.inspect
check 'images: an unknown token does not resolve', st == 200 && j['images'].key?('zzzz') && j.dig('images', 'zzzz').nil?
st, _ = img.(outsider, task.id, [own_t])
check 'images: a non-member cannot resolve', st == 403, st.to_s
st, _ = img.(member_before, private_task.id, [Base62.encode(foreign_img.id)])
check 'images: a member without access to the task cannot resolve', st == 403, st.to_s
st, _ = img.(admin, task.id, Array.new(201) { |i| "t#{i}" })
check 'images: more than 200 tokens -> 422', st == 422, st.to_s

# ---------- P1: earlier versions (list + view; task-bound; image rule; snapshot cadence + retention) ----------
vers = ->(u, tid, vid = nil) { s = session_for(u); s.get(vid ? "/obt/tasks/#{tid}/notes/versions/#{vid}" : "/obt/tasks/#{tid}/notes/versions"); [s.response.status, json(s.response.body)] }
OpenbenchTaskLayout::NoteVersion.insert_all([
  { my_module_id: task.id, kind: 'original_html', created_at: 2.days.ago,
    content: %(<p>own <img src="" data-mce-token="#{own_t}"> foreign <img src="/rails/active_storage/blobs/redirect/STOLEN" data-mce-token="#{foreign_t}"> plain <img src="https://tracker.example.org/pixel.png"></p>) },
  { my_module_id: task.id, kind: 'external', created_at: 3.days.ago, content: '<p>external revision</p>' },
  { my_module_id: task.id, kind: 'original_markdown', created_at: 1.day.ago, content: "# Title\n<script>alert(1)</script>" }
])
st, j = vers.(outsider, task.id)
check 'versions: a non-member cannot list', st == 403, st.to_s
st, j = vers.(admin, task.id)
kinds = j && j['versions'].map { |v| v['kind'] }
times = j && j['versions'].map { |v| Time.iso8601(v['created_at']) }
check 'versions: newest first, labelled', st == 200 && times == times.sort.reverse && j['versions'].all? { |v| v['label'].present? }, "#{st} #{kinds}"
html_v = { 'id' => OpenbenchTaskLayout::NoteVersion.where(my_module_id: task.id, kind: 'original_html').where('content LIKE ?', '%STOLEN%').pick(:id) }
md_v = { 'id' => OpenbenchTaskLayout::NoteVersion.where(my_module_id: task.id, kind: 'original_markdown').where('content LIKE ?', '%<script>%').pick(:id) }
st, j = vers.(admin, task.id, html_v['id'])
check 'versions: own image resolves, foreign token + stored src + plain URL NEVER emitted', st == 200 && j['html'].include?('/rails/active_storage/blobs/') && !j['html'].include?('STOLEN') && !j['html'].include?('tracker.example.org') && j['html'].include?('obt-img--missing'), "#{st} #{j&.dig('html')}"
ext_v = OpenbenchTaskLayout::NoteVersion.find_by(my_module_id: task.id, kind: 'external', content: '<p>external revision</p>')
st, j = vers.(admin, task.id, ext_v.id)
check 'versions: an external revision carries its digest (decisions bind to the revision on screen)', st == 200 && j['digest'] == sha.('<p>external revision</p>'), j.inspect
st, j = vers.(admin, task.id, md_v['id'])
check 'versions: original Markdown shown as escaped source', st == 200 && j['html'].include?('<pre') && j['html'].include?('&lt;script&gt;') && !j['html'].include?('<script>'), j&.dig('html').to_s
st, _ = vers.(outsider, task.id, html_v['id'])
check 'versions: a non-member cannot view a version', st == 403, st.to_s
st, _ = vers.(admin, private_task.id, html_v['id'])
check 'versions: a version is only reachable through its own task', st == 404, st.to_s
# cadence + retention (direct model call; inserts only)
OpenbenchTaskLayout::NoteVersion.insert_all((1..60).map { |i| { my_module_id: private_task.id, kind: 'checkpoint', content: "<p>#{i}</p>", created_at: (3.days.ago - i.hours) } })
OpenbenchTaskLayout::NoteVersion.checkpoint!(private_task, '<p>now</p>', 99)
cps = OpenbenchTaskLayout::NoteVersion.where(my_module_id: private_task.id, kind: 'checkpoint')
older = cps.order(created_at: :desc).offset(50).to_a
check 'checkpoints: latest 50 kept + one per older day', cps.count > 50 && cps.count < 61 && older.group_by { |v| v.created_at.to_date }.values.all? { |g| g.size == 1 }, "count=#{cps.count}"
before = cps.count; OpenbenchTaskLayout::NoteVersion.checkpoint!(private_task, '<p>again</p>', 100)
check 'checkpoints: none within 10 minutes of the last', OpenbenchTaskLayout::NoteVersion.where(my_module_id: private_task.id, kind: 'checkpoint').count == before

# ---------- P1: mention notifications (intents in the note's transaction; delivered by the worker; access re-checked; once) ----------
b62 = ->(u) { Base62.encode(u.id) }
rid6 = 'e' * 64
st, j = api.("/obt/internal/docs/#{t6.id}", internal, method: :post, params: { room_id: rid6, base_generation: 0, ydoc: ydoc_b64, html: '<p>n</p>', seed_digest: sha.(t6.description), mentioned_users: [b62.(admin), b62.(member_before), b62.(outsider)] })
intents = OpenbenchTaskLayout::NoteNotification.where(my_module_id: t6.id).pluck(:recipient_id).sort
check 'notify: intents only for users NEWLY mentioned (a mention already in the converted description notifies no one)', st == 200 && intents == [member_before.id, outsider.id].sort, "#{st} #{intents}"
st, j = api.("/obt/internal/docs/#{t6.id}", internal, method: :post, params: { room_id: rid6, base_generation: 1, ydoc: ydoc_b64, html: '<p>n2</p>', mentioned_users: [b62.(admin), b62.(member_before), b62.(outsider)] })
check 'notify: re-saving the same mentions creates no new intent', st == 200 && OpenbenchTaskLayout::NoteNotification.where(my_module_id: t6.id).count == 2, st.to_s
t6.update_columns(description: '<p>outside change</p>')
st, j = api.("/obt/internal/docs/#{t6.id}", internal, method: :post, params: { room_id: rid6, base_generation: 2, ydoc: ydoc_b64, html: '<p>n3</p>', mentioned_users: [b62.(multi)] })
check 'notify: a refused save (drift) records no intent', st == 409 && OpenbenchTaskLayout::NoteNotification.where(my_module_id: t6.id, recipient_id: multi.id).none?, st.to_s
deadline = Time.current + 30
sleep 0.5 while OpenbenchTaskLayout::NoteNotification.where(my_module_id: t6.id, status: 'pending').exists? && Time.current < deadline
statuses = OpenbenchTaskLayout::NoteNotification.where(my_module_id: t6.id).to_h { |n| [n.recipient_id, n.status] }
check 'notify: the worker delivers to a reader and skips a user without access', statuses == { member_before.id => 'delivered', outsider.id => 'skipped' }, statuses.inspect
got = (Notification.where(recipient: member_before).where("params->>'subject_id' = ?", t6.id.to_s).count rescue -1)
check 'notify: exactly one core smart_annotation_added notification reached the reader', got == 1, got.to_s
nobody = (Notification.where(recipient: outsider).where("params->>'subject_id' = ?", t6.id.to_s).count rescue -1)
check 'notify: nothing reached the user without access', nobody.zero?, nobody.to_s
st, j = api.("/obt/internal/docs/#{t7.id}", internal, method: :post, params: { room_id: 'f' * 64, base_generation: 1, ydoc: ydoc_b64, html: '<p>edited</p>', mentioned_users: [b62.(member_before)] })
check 'notify: upgrading a note whose mention set is unknown never re-notifies its existing mentions', st == 200 && OpenbenchTaskLayout::NoteNotification.where(my_module_id: t7.id).none? && OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: t7.id).mentioned_user_ids == [member_before.id], "#{st} #{j}"
# independent retry path: a stale pending intent with NO job queued is delivered after a sweep
OpenbenchTaskLayout::NoteNotification.insert_all([{ my_module_id: t8.id, generation: 1, recipient_id: member_before.id, status: 'pending', created_at: 2.minutes.ago }])
st, j = api.('/obt/internal/notifications/sweep', internal, method: :post)
deadline = Time.current + 30
sleep 0.5 while OpenbenchTaskLayout::NoteNotification.where(my_module_id: t8.id, status: 'pending').exists? && Time.current < deadline
check 'notify: the sweep re-enqueues a stale pending intent and it is delivered', st == 200 && j['enqueued'].to_i >= 1 && OpenbenchTaskLayout::NoteNotification.find_by(my_module_id: t8.id).status == 'delivered', "#{st} #{j}"
st, _ = api.('/obt/internal/notifications/sweep', nil, method: :post)
check 'notify: the sweep needs the internal secret', st == 403, st.to_s

# ---------- P1: real-pane cutover ----------
sa = session_for(admin); sa.get "/obt/tasks/#{task.id}/notes"
check 'cutover: the retired Toast UI read endpoint -> 410', sa.response.status == 410, sa.response.status.to_s
sa = session_for(admin); sa.patch "/obt/tasks/#{task.id}/notes", params: { markdown: 'x', base_revision: 0 }, as: :json
check 'cutover: the retired Toast UI write endpoint -> 410 (a stale tab cannot write)', sa.response.status == 410, sa.response.status.to_s
sa = session_for(admin); sa.get "/modules/#{task.id}/protocols"
page_html = sa.response.body.to_s
# core Notes hidden without CSS :has() (bugs-codex/legacy-browser-layout-shows-two-notes-panes.md): the hide rule for the marker class
# + the nonce'd script that marks the .task-section holding core's Notes toggle (the browser behaviour: test/legacy_has_fallback_check.js)
core_notes_hide = lambda do |html|
  marker = html[%r{<script nonce="[^"]+">(?:(?!</script>).)*?obt-core-notes(?:(?!</script>).)*?</script>}m].to_s
  html.include?('.obt-task-side-by-side #myModuleShow .task-section.obt-core-notes { display: none !important; }') &&
    marker.include?(%q{root.querySelectorAll('[data-e2e="e2e-BT-task-notes-visibilityToggle"]')}) &&
    marker.include?(%q{closest('.task-section')}) && marker.include?(%q{classList.add('obt-core-notes')}) &&
    marker.include?('new MutationObserver(mark)')
end
check 'cutover: the task page renders the collaborative pane + the server-rendered fallback, core Notes hidden', sa.response.status == 200 && page_html.include?('id="obt-notes-root"') && page_html.include?('id="obt-fallback"') && core_notes_hide.(page_html), sa.response.status.to_s
sa = session_for(admin); sa.get "/obt/tasks/#{task.id}/notes/ticket"
check 'cutover: the ticket grants edit while the flag is on', sa.response.status == 200 && json(sa.response.body)['can_edit'] == true
ENV['OBT_COLLAB_NOTES'] = 'off'
sa = session_for(admin); sa.get "/obt/tasks/#{task.id}/notes/ticket"
check 'cutover flag off: the ticket grants no edit', sa.response.status == 200 && json(sa.response.body)['can_edit'] == false
sa = session_for(admin); sa.get "/modules/#{task.id}/protocols"
check 'cutover flag off: the task page shows core Notes (no pane, core editor not hidden)', sa.response.status == 200 && sa.response.body.include?('obt-task-side-by-side') && !sa.response.body.include?('id="obt-notes-root"') && !sa.response.body.include?('obt-core-notes') && !sa.response.body.include?('visibilityToggle"]) { display: none')
ENV['OBT_COLLAB_NOTES'] = 'on'
sa = session_for(admin); sa.get "/obt/tasks/#{t9.id}/notes/versions"
lv = json(sa.response.body)&.dig('versions')&.find { |v| v['id'] == 0 }
check 'cutover: a Toast UI note is listed under Versions before any collaborative save', sa.response.status == 200 && lv && lv['kind'] == 'original_markdown', sa.response.body.to_s[0, 200]
sa = session_for(admin); sa.get "/obt/tasks/#{t9.id}/notes/versions/0"
check 'cutover: ... and readable (escaped Markdown source)', sa.response.status == 200 && json(sa.response.body)['html'].include?('# Toast note'), sa.response.status.to_s
so = session_for(outsider); so.get "/obt/tasks/#{t9.id}/notes/versions/0"
check 'cutover: ... but not by a non-member', so.response.status == 403, so.response.status.to_s
sa = session_for(admin); sa.get '/obt/assets/notes.js'
ok_js = sa.response.status == 200
sa = session_for(admin); sa.get '/obt/assets/VENDORED.md'
check 'assets: only the shipped files are served', ok_js && sa.response.status == 404, sa.response.status.to_s

# ---------- P1: store contract (paired Yjs + mirror commit, drift, originals, limits) ----------
st, j = api.("/obt/internal/docs/#{t1.id}", internal)
check 'p1 GET no doc -> generation 0 + seed_html = description', st == 200 && j['generation'] == 0 && j['seed_html'] == t1.description && j['approved_room_ids'] == [] && j['toast_markdown'] == false, j.inspect
seed = sha.(t1.description)
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>hi [@user~abc]</p><script>alert(1)</script>', seed_digest: seed, schema_fp: 'f' * 16 })
t1.reload; doc = OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: t1.id)
check 'p1 first commit -> 200 gen 1', st == 200 && j['generation'] == 1, "#{st} #{j}"
check 'p1 mirror written + sanitized (no script, token kept)', t1.description.include?('[@user~abc]') && !t1.description.include?('script'), t1.description
check 'p1 doc stores seed + mirrored digest + room id + schema fp', doc&.seed_digest == seed && doc&.mirrored_digest == sha.(t1.description) && doc&.room_id == rid && doc&.schema_fp == 'f' * 16
check 'p1 no external version when the description did not drift', OpenbenchTaskLayout::NoteVersion.where(my_module_id: t1.id, kind: 'external').none?
check 'p1 first commit takes a periodic snapshot of the committed note', OpenbenchTaskLayout::NoteVersion.where(my_module_id: t1.id, kind: 'checkpoint').pluck(:content, :generation) == [[t1.description, 1]]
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
check 'p1 drift: store refused (description_changed), note unchanged, revision archived for review', st == 409 && j['error'] == 'description_changed' && j['current_digest'] == sha.(external) && j['version_id'] == v&.id && t1.reload.description == external && v&.content == external, "#{st} #{j}"
api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid, base_generation: 1, ydoc: ydoc_b64, html: '<p>editor wins</p>' })
check 'p1 drift: a repeated refusal does not archive the same revision twice', OpenbenchTaskLayout::NoteVersion.where(my_module_id: t1.id, kind: 'external').count == 1
sa = session_for(admin); sa.post "/obt/tasks/#{t1.id}/notes/acknowledge_external", params: { digest: sha.('<p>some other revision</p>') }, as: :json
check 'p1 drift: acknowledging a revision other than the current one -> 409', sa.response.status == 409, sa.response.status.to_s
sa = session_for(admin); sa.post "/obt/tasks/#{t1.id}/notes/acknowledge_external", params: { digest: sha.(external) }, as: :json
check 'p1 drift: an editor acknowledges the revision shown -> 200', sa.response.status == 200, sa.response.status.to_s
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid, base_generation: 1, ydoc: ydoc_b64, html: '<p>editor wins</p>' })
check 'p1 drift: after acknowledgment the note replaces it', st == 200 && t1.reload.description == '<p>editor wins</p>', "#{st} #{j}"
so = session_for(outsider); so.post "/obt/tasks/#{t1.id}/notes/acknowledge_external", params: { digest: sha.(external) }, as: :json
check 'p1 drift: a non-member cannot acknowledge', so.response.status == 403, so.response.status.to_s

# ---------- P1: ONE writer for descriptions (core paths refused; attachments survive) ----------
sa = session_for(admin); sa.patch "/modules/#{t1.id}/description", params: { my_module: { description: '<p>core write</p>' } }, as: :json
check 'single writer: core update_description refused, description unchanged', sa.response.status != 200 && t1.reload.description == '<p>editor wins</p>', "#{sa.response.status} #{t1.description}"
sa = session_for(admin); sa.patch "/modules/#{task.id}/description", params: { my_module: { description: '<p>core write that would orphan images</p>' } }, as: :json
check 'single writer: refused core save does not delete the task\'s image attachment', TinyMceAsset.exists?(own_img.id) && own_img.reload.image.attached?, sa.response.status.to_s
sa = session_for(admin); sa.patch "/modules/#{t1.id}", params: { my_module: { description: '<p>core generic update</p>' } }, as: :json
check 'single writer: core generic task update with a description refused', t1.reload.description == '<p>editor wins</p>', "#{sa.response.status} #{t1.description}"
check 'single writer: model-level update refused outside the note writer', (m = MyModule.find(t1.id); m.description = '<p>x</p>'; !m.valid? && m.errors[:description].any?)
# cutover flag OFF: core writes resume, the collaborative writer and edit grants stop
ENV['OBT_COLLAB_NOTES'] = 'off'
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid, base_generation: OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: t1.id).generation, ydoc: ydoc_b64, html: '<p>sync after cutover off</p>' })
check 'flag off: the sync store is refused (readonly)', st == 403 && j['error'] == 'readonly' && t1.reload.description == '<p>editor wins</p>', "#{st} #{j}"
st, j = api.('/obt/internal/authz', internal, method: :post, params: { user_id: admin.id, my_module_id: t1.id })
check 'flag off: authz grants no edit', st == 200 && j['can_edit'] == false && j['can_read'] == true, j.inspect
check 'flag off: core description writes are valid again', (m = MyModule.find(t1.id); m.description = '<p>core again</p>'; m.valid?)
ENV['OBT_COLLAB_NOTES'] = 'on'
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>x</p>', seed_digest: seed })
check 'p1 second first-commit -> 409 with the winner seed_digest + room id + schema fp', st == 409 && j['generation'] == 2 && j['seed_digest'] == seed && j['room_id'] == rid && j.key?('schema_fp'), "#{st} #{j&.except('ydoc')}"
st, j = api.("/obt/internal/docs/#{t1.id}", internal, method: :post, params: { room_id: rid, base_generation: 2, ydoc: ydoc_b64, html: "<p>#{'a' * 1_000_001}</p>" })
check 'p1 mirror over the rich-text limit -> 413, nothing committed', st == 413 && OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: t1.id).generation == 2, st.to_s

seed2 = sha.(t2.description)
st, _ = api.("/obt/internal/docs/#{t2.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: seed2, seed_html: '<p>tampered</p>' })
check 'p1 seed_html not matching seed_digest -> 422, nothing written', st == 422 && OpenbenchTaskLayout::NoteDoc.where(my_module_id: t2.id).none?, st.to_s
st, _ = api.("/obt/internal/docs/#{t2.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: seed2, seed_html: t2.description })
kinds = OpenbenchTaskLayout::NoteVersion.where(my_module_id: t2.id).where.not(kind: 'checkpoint').pluck(:kind).sort
check 'p1 first commit preserves original HTML + Toast UI markdown', st == 200 && kinds == %w(original_html original_markdown), "#{st} #{kinds}"

st, j = api.("/obt/internal/docs/#{t3.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: sha.('<p>other</p>') })
check 'p1 description changed since the seed -> 409 seed_changed, nothing written', st == 409 && j['error'] == 'seed_changed' && j['seed_digest'] == sha.('<p>seed</p>') && OpenbenchTaskLayout::NoteDoc.where(my_module_id: t3.id).none? && OpenbenchTaskLayout::NoteVersion.where(my_module_id: t3.id).none? && t3.reload.description == '<p>seed</p>', "#{st} #{j}"

# ---------- P1: lossy conversions need an approval bound to the room identity ----------
rid5 = 'c' * 64
st, j = api.("/obt/internal/docs/#{t5.id}", internal, method: :post, params: { room_id: rid5, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: sha.(t5.description), lossy_seed: true })
check 'approval: a lossy first commit without approval -> 409 approval_required, nothing written', st == 409 && j['error'] == 'approval_required' && OpenbenchTaskLayout::NoteDoc.where(my_module_id: t5.id).none?, "#{st} #{j}"
so = session_for(outsider); so.post "/obt/tasks/#{t5.id}/notes/approve", params: { room_id: rid5 }, as: :json
check 'approval: a non-member cannot approve', so.response.status == 403, so.response.status.to_s
sa = session_for(admin); sa.post "/obt/tasks/#{t5.id}/notes/approve", params: { room_id: 'nothex' }, as: :json
check 'approval: malformed room id -> 422', sa.response.status == 422, sa.response.status.to_s
sa = session_for(admin); sa.post "/obt/tasks/#{t5.id}/notes/approve", params: { room_id: rid5 }, as: :json
st, j = api.("/obt/internal/docs/#{t5.id}", internal)
check 'approval: an editor approves THIS room -> listed', sa.response.status == 200 && j['approved_room_ids'] == [rid5], "#{sa.response.status} #{j}"
st, j = api.("/obt/internal/docs/#{t5.id}", internal, method: :post, params: { room_id: 'd' * 64, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: sha.(t5.description), lossy_seed: true })
check 'approval: does not cover ANOTHER room identity', st == 409 && j['error'] == 'approval_required', "#{st} #{j}"
st, j = api.("/obt/internal/docs/#{t5.id}", internal, method: :post, params: { room_id: rid5, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: sha.(t5.description), lossy_seed: true })
check 'approval: the approved room commits', st == 200 && OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: t5.id)&.room_id == rid5, "#{st} #{j}"

st, j = api.("/obt/internal/docs/#{t4.id}", internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: sha.('<p>arch</p>') })
check 'p1 archived task -> 403 readonly, nothing written', st == 403 && j['error'] == 'readonly' && OpenbenchTaskLayout::NoteDoc.where(my_module_id: t4.id).none?, "#{st} #{j}"
st, _ = api.('/obt/internal/docs/999999999', internal, method: :post, params: { room_id: rid, base_generation: 0, ydoc: ydoc_b64, html: '<p>c</p>', seed_digest: 'x' })
check 'p1 unknown task -> 404', st == 404, st.to_s

# ---------- restore an earlier version (fresh history, one transaction) ----------
NV = OpenbenchTaskLayout::NoteVersion; ND = OpenbenchTaskLayout::NoteDoc; NN = OpenbenchTaskLayout::NoteNotification
s1 = Base64.strict_encode64("S1-state".b); s2 = Base64.strict_encode64("S2-state".b); s3 = Base64.strict_encode64("S3-restored".b)
ridr = '1' * 64; ridn = '2' * 64
h1 = "<p>first   version [@M~#{b62.(member_before)}]</p>"; h2 = '<p>second version</p>'
st, j = api.("/obt/internal/docs/#{tr.id}", internal, method: :post, params: { room_id: ridr, base_generation: 0, ydoc: s1, html: h1, seed_digest: sha.(tr.description), seed_html: tr.description, mentioned_users: [b62.(member_before)] })
st2, j2 = api.("/obt/internal/docs/#{tr.id}", internal, method: :post, params: { room_id: ridr, base_generation: 1, ydoc: s2, html: h2, mentioned_users: [] })
v1 = NV.find_by(my_module_id: tr.id, kind: 'checkpoint')
check 'restore: a checkpoint stores the committed state (restorable)', st == 200 && st2 == 200 && v1&.ydoc == "S1-state".b && v1.restorable? && j['load_token'].to_s.match?(/\A\h{32}\z/), "#{st} #{st2} #{j}"
orig = NV.find_by(my_module_id: tr.id, kind: 'original_html')
check 'restore: originals are not restorable', orig && !orig.restorable?

# load vs read
_, ra = api.("/obt/internal/docs/#{tr.id}", internal); _, rb = api.("/obt/internal/docs/#{tr.id}", internal)
_, la = api.("/obt/internal/docs/#{tr.id}?load=1", internal); _, lb = api.("/obt/internal/docs/#{tr.id}?load=1", internal)
check 'restore: a plain read keeps the token, every LOAD rotates it', ra['load_token'] == rb['load_token'] && la['load_token'] != ra['load_token'] && lb['load_token'] != la['load_token'] && ND.find_by(my_module_id: tr.id).load_token == lb['load_token']
token = lb['load_token']

# source read
st, j = api.("/obt/internal/docs/#{tr.id}/versions/#{v1.id}?actor_id=#{admin.id}", internal)
check 'restore source: editor gets the state + digest of the stored content', st == 200 && Base64.strict_decode64(j['ydoc']) == "S1-state".b && j['digest'] == sha.(v1.content), "#{st}"
st, _ = api.("/obt/internal/docs/#{tr.id}/versions/#{v1.id}?actor_id=#{outsider.id}", internal)
check 'restore source: non-member -> 403', st == 403, st.to_s
st, j = api.("/obt/internal/docs/#{tr.id}/versions/#{orig.id}?actor_id=#{admin.id}", internal)
check 'restore source: original_html -> 422 not_restorable', st == 422 && j['error'] == 'not_restorable', "#{st} #{j}"
st, _ = api.("/obt/internal/docs/#{task.id}/versions/#{v1.id}?actor_id=#{admin.id}", internal)
check 'restore source: a version of ANOTHER task -> 404', st == 404, st.to_s
st, _ = api.("/obt/internal/docs/#{tr.id}/versions/#{v1.id}?actor_id=#{admin.id}", ticket_secret)
check 'restore source: needs the internal secret', st == 403, st.to_s

restore = ->(over = {}, rover = {}) {
  body = { base_generation: 2, room_id: ridn, ydoc: s3, html: h1, schema_fp: 'fp', mentioned_users: [b62.(member_before)],
           restore: { version_id: v1.id.to_s, digest: sha.(v1.content), actor_id: admin.id, load_token: token, old_room_id: ridr }.merge(rover) }.merge(over)
  api.("/obt/internal/docs/#{tr.id}/restore", internal, method: :post, params: body)
}
unchanged = -> { d = ND.find_by(my_module_id: tr.id); d.generation == 2 && d.room_id == ridr && tr.reload.description == MyModule.find(tr.id).description && NV.where(my_module_id: tr.id, kind: 'before_restore').none? }
desc_before = tr.reload.description
st, j = restore.({}, load_token: 'f' * 32)
check 'restore: a stale load token -> 409 restore_fenced, nothing written', st == 409 && j['error'] == 'restore_fenced' && unchanged.() && tr.reload.description == desc_before, "#{st} #{j}"
st, j = restore.({}, old_room_id: '9' * 64)
check 'restore: another history -> 409 restore_fenced', st == 409 && j['error'] == 'restore_fenced' && unchanged.(), "#{st} #{j}"
st, j = restore.(base_generation: 1)
check 'restore: stale base -> 409 conflict', st == 409 && j['error'] == 'conflict' && unchanged.(), "#{st} #{j}"
st, j = restore.({}, digest: 'e' * 64)
check 'restore: wrong digest -> 422, nothing written', st == 422 && j['error'] == 'digest_mismatch' && unchanged.(), "#{st} #{j}"
st, j = restore.({}, actor_id: outsider.id)
check 'restore: actor without edit permission -> 403', st == 403 && j['error'] == 'forbidden' && unchanged.(), "#{st} #{j}"
st, j = restore.({}, version_id: orig.id.to_s, digest: sha.(orig.content))
check 'restore: non-restorable kind -> 422', st == 422 && j['error'] == 'not_restorable' && unchanged.(), "#{st} #{j}"
st, j = restore.({}, version_id: '0012')
check 'restore: non-canonical version id -> 422', st == 422 && unchanged.(), "#{st} #{j}"
st, j = restore.(html: '<p>not the version</p>')
check 'restore: persisted bytes differ from the version -> 422 restore_mismatch, ROLLED BACK (no before_restore, note unchanged)', st == 422 && j['error'] == 'restore_mismatch' && unchanged.() && tr.reload.description == desc_before, "#{st} #{j}"
cps = NV.where(my_module_id: tr.id, kind: 'checkpoint').count
intents_before = NN.where(my_module_id: tr.id).count
st, j = restore.()
d = ND.find_by(my_module_id: tr.id); br = NV.find_by(my_module_id: tr.id, kind: 'before_restore')
check 'restore: commits the version as a fresh history (description == version, new room, gen+1, state)', st == 200 && j['generation'] == 3 && tr.reload.description == v1.content && d.room_id == ridn && d.ydoc == "S3-restored".b && d.generation == 3, "#{st} #{j}"
check 'restore: the replaced note is archived (content + state) as before_restore', br && br.content == desc_before && br.ydoc == "S2-state".b && br.restorable?
check 'restore: no notification intents (restored mention stays quiet), baseline updated, no periodic checkpoint', NN.where(my_module_id: tr.id).count == intents_before && d.mentioned_user_ids == [member_before.id] && NV.where(my_module_id: tr.id, kind: 'checkpoint').count == cps, "#{NN.where(my_module_id: tr.id).count} #{d.mentioned_user_ids} #{cps}"
st, j = api.("/obt/internal/docs/#{tr.id}", internal, method: :post, params: { room_id: ridr, base_generation: 3, ydoc: s2, html: '<p>old room</p>', mentioned_users: [] })
check 'restore: the OLD history can no longer commit (409 replaced)', st == 409 && j['error'] == 'replaced', "#{st} #{j}"
st, j = api.("/obt/internal/docs/#{tr.id}", internal, method: :post, params: { room_id: ridn, base_generation: 3, ydoc: s3, html: "#{v1.content}<p>more</p>", mentioned_users: [b62.(member_before)] })
check 'restore: the first ordinary save afterwards keeps the restored mention quiet', st == 200 && NN.where(my_module_id: tr.id).count == intents_before, "#{st} #{j}"
# undo: restore the before_restore entry (the room reloaded -> new token)
_, l2 = api.("/obt/internal/docs/#{tr.id}?load=1", internal)
st, j = api.("/obt/internal/docs/#{tr.id}/restore", internal, method: :post, params: { base_generation: 4, room_id: '3' * 64, ydoc: s2, html: h2, schema_fp: 'fp', mentioned_users: [],
  restore: { version_id: br.id.to_s, digest: sha.(br.content), actor_id: admin.id, load_token: l2['load_token'], old_room_id: ridn } })
check 'restore: undo (restore the before_restore entry) round trip', st == 200 && tr.reload.description == desc_before && NV.where(my_module_id: tr.id, kind: 'before_restore').count == 2, "#{st} #{j}"

# drift and read-only
st, _ = api.("/obt/internal/docs/#{tr_drift.id}", internal, method: :post, params: { room_id: '4' * 64, base_generation: 0, ydoc: s1, html: h2, seed_digest: sha.(tr_drift.description), mentioned_users: [] })
vd = NV.find_by(my_module_id: tr_drift.id, kind: 'checkpoint'); _, ld = api.("/obt/internal/docs/#{tr_drift.id}?load=1", internal)
MyModule.where(id: tr_drift.id).update_all(description: '<p>changed outside</p>')
st, j = api.("/obt/internal/docs/#{tr_drift.id}/restore", internal, method: :post, params: { base_generation: 1, room_id: '5' * 64, ydoc: s1, html: h2, mentioned_users: [],
  restore: { version_id: vd.id.to_s, digest: sha.(vd.content), actor_id: admin.id, load_token: ld['load_token'], old_room_id: '4' * 64 } })
check 'restore: description changed outside the editor -> 409 description_changed, nothing written', st == 409 && j['error'] == 'description_changed' && MyModule.find(tr_drift.id).description == '<p>changed outside</p>' && NV.where(my_module_id: tr_drift.id, kind: 'before_restore').none?, "#{st} #{j}"
MyModule.where(id: tr_drift.id).update_all(archived: true)
st, j = api.("/obt/internal/docs/#{tr_drift.id}/restore", internal, method: :post, params: { base_generation: 1, room_id: '5' * 64, ydoc: s1, html: h2, mentioned_users: [],
  restore: { version_id: vd.id.to_s, digest: sha.(vd.content), actor_id: admin.id, load_token: ld['load_token'], old_room_id: '4' * 64 } })
check 'restore: archived task -> 403 readonly', st == 403 && j['error'] == 'readonly', "#{st} #{j}"

# user-facing Versions API: restorable flag + digest; canonical ids
sv = session_for(admin); sv.get "/obt/tasks/#{tr.id}/notes/versions"
lst = json(sv.response.body)&.dig('versions') || []
check 'versions list: restorable only for kinds with a stored state', lst.any? { |x| x['kind'] == 'before_restore' && x['restorable'] } && lst.select { |x| x['kind'] == 'original_html' }.all? { |x| !x['restorable'] }, lst.map { |x| [x['kind'], x['restorable']] }.inspect
sv = session_for(admin); sv.get "/obt/tasks/#{tr.id}/notes/versions/#{br.id}"; jj = json(sv.response.body)
check 'version detail: restorable + digest of the stored content', jj && jj['restorable'] == true && jj['digest'] == sha.(br.content)
sv = session_for(admin); sv.get "/obt/tasks/#{tr.id}/notes/versions/00"
check "version detail: non-canonical id ('00') -> 404", sv.response.status == 404, sv.response.status.to_s

# ---------- Notes requests keep an already-saved selection (bug: notes-export-switches-selected-team-in-other-tabs) ----------
# `multi` selected team2 but reads `task` (team 1) as a member; it has no grants on team-1 objects in team2, so any check evaluated
# in the selected team would fail. Before each request the selection is reset; right after it, the STORED value is asserted.
sel = ->(u) { User.find(u.id).current_team_id }
keep = lambda do |u, label, &blk|
  u.update_columns(current_team_id: team2.id)
  res = blk.call
  check "selection kept: #{label}", sel.(u) == team2.id, "stored #{sel.(u)}, expected #{team2.id}"
  res
end
claims = lambda do |t|
  body, sig = t.to_s.split('.', 2)
  ok = sig.present? && ActiveSupport::SecurityUtils.secure_compare(OpenSSL::HMAC.hexdigest('SHA256', OpenbenchTaskLayout::Secrets.ticket, body), sig)
  ok ? JSON.parse(Base64.urlsafe_decode64(body)) : nil
end
tkt = ->(u, tid) { s = session_for(u); s.get "/obt/tasks/#{tid}/notes/ticket"; [s.response.status, json(s.response.body)] }
ticket_ok = lambda do |st, j, u, tid, edit|
  c = j && claims.(j['ticket'])
  st == 200 && c && c['t'] == tid && c['u'] == u.id && c['e'] == edit && j['user_id'] == u.id && j['doc'] == "note:#{tid}" && j['can_edit'] == edit
end
in_task_team = ->(u) { x = User.find(u.id); x.permission_team = team; x }   # evaluate in team 1 without touching the selection
dl = Time.now + 90
sleep 1 until h.can_read_repository?(in_task_team.(multi), Repository.find(shared.id)) || Time.now > dl
check 'team ctx premise: multi reads the shared inventory in team 1, never in its selected team2',
      h.can_read_repository?(in_task_team.(multi), Repository.find(shared.id)) && !h.can_read_repository?(User.find(multi.id), Repository.find(shared.id)) &&
      !h.can_read_my_module?(User.find(multi.id), task) && h.can_read_my_module?(in_task_team.(multi), task)
st, j = keep.(multi, 'ticket (viewer)') { tkt.(multi, task.id) }
check 'team ctx: viewer ticket signed, claims t/u/e=false, wrapper matches', ticket_ok.(st, j, multi, task.id, false), "#{st} #{j&.except('ticket')}"
st, j = keep.(multi, 'versions list') { vers.(multi, task.id) }
check 'team ctx: versions list 200', st == 200 && j['versions'].is_a?(Array), st.to_s
srow, prow = shared_rows.first, private_rows.first
OpenbenchTaskLayout::NoteVersion.insert_all([{ my_module_id: task.id, kind: 'checkpoint', created_at: 4.days.ago,
  content: "<p>shared #{OpenbenchTaskLayout::MentionAdapter.token('item', srow.id.base62_encode)} private #{OpenbenchTaskLayout::MentionAdapter.token('item', prow.id.base62_encode)}</p>" }])
ann_v = OpenbenchTaskLayout::NoteVersion.where(my_module_id: task.id, kind: 'checkpoint').where('created_at < ?', 3.days.ago).order(:id).last
st, j = keep.(multi, 'version detail (annotations)') { vers.(multi, task.id, ann_v.id) }
html = j&.dig('html').to_s
check 'team ctx: version detail links the readable row, private row is a placeholder, no private text',
      st == 200 && html.include?("/repository_rows/#{srow.id}") && !html.include?("/repository_rows/#{prow.id}") &&
      html.include?(I18n.t('smart_annotations.private.repository_row')) && !html.include?('PRIVATE-CONFIDENTIAL'), "#{st} #{html[0, 300]}"
_, jm = vers.(member_before, task.id, ann_v.id)
check 'team ctx: version detail body equals a single-team member (selected team 1)', j == jm
st, j = keep.(multi, 'version detail (images)') { vers.(multi, task.id, html_v['id']) }
check 'team ctx: version detail own image resolves, foreign token does not', st == 200 && j['html'].include?('/rails/active_storage/blobs/') && !j['html'].include?('STOLEN'), st.to_s
st, j = keep.(multi, 'images resolve') { img.(multi, task.id, [own_t, foreign_t]) }
check 'team ctx: images own token resolves, foreign is null', st == 200 && j.dig('images', own_t).to_s.include?('/rails/active_storage/blobs/') && j['images'].key?(foreign_t) && j.dig('images', foreign_t).nil?, "#{st} #{j}"
st, j, = keep.(multi, 'mention search plasmid') { search.(multi, task.id, 'plasmid') }
ids = st == 200 && shape_search?(j) ? j['inventory'].map { |i| i['id'] } : []
check 'team ctx: search lists shared rows, never private ones', ids.any? && (ids & shared_rows.map { |r| r.id.base62_encode }).any? && (ids & private_rows.map { |r| r.id.base62_encode }).empty?, ids.join(',')
check 'team ctx: search body equals a single-team member', j == search.(member_before, task.id, 'plasmid')[1]
st, j, = keep.(multi, 'mention search PRIVATE') { search.(multi, task.id, 'PRIVATE') }
check "team ctx: search 'PRIVATE' returns no inventory", st == 200 && shape_search?(j) && j['inventory'].empty?
rtags = [{ kind: 'item', id: srow.id.base62_encode }, { kind: 'item', id: prow.id.base62_encode }]
st, j, = keep.(multi, 'mention resolve') { resolve.(multi, task.id, rtags) }
check 'team ctx: resolve shared ok with name, private unavailable without metadata',
      st == 200 && j['tags'] == [{ 'kind' => 'item', 'id' => srow.id.base62_encode, 'state' => 'ok', 'name' => srow.name, 'code' => srow.code, 'archived' => false,
                                   'url' => "/repositories/#{srow.repository_id}/repository_rows/#{srow.id}",
                                   'inventory_url' => "/repositories/#{srow.repository_id}?landing_page=true&row_id=#{srow.id}" },
                                 { 'kind' => 'item', 'id' => prow.id.base62_encode, 'state' => 'unavailable' }], j.inspect
check 'team ctx: resolve body equals a single-team member', j == resolve.(member_before, task.id, rtags)[1]
act = ->(u, tid, path, params) { s = session_for(u); s.post "/obt/tasks/#{tid}/notes/#{path}", params: params, as: :json; [s.response.status, json(s.response.body)] }
st, = keep.(multi, 'approve denied (viewer)') { act.(multi, task.id, 'approve', { room_id: 'c' * 64 }) }
check 'team ctx: approve as viewer -> 403', st == 403, st.to_s
st, = keep.(multi, 'acknowledge denied (viewer)') { act.(multi, task.id, 'acknowledge_external', { digest: sha.(task.description) }) }
check 'team ctx: acknowledge as viewer -> 403', st == 403, st.to_s
# editor in the task's team (task-level Owner on `te`), selection still team2: write paths
st, j = keep.(multi, 'ticket (editor)') { tkt.(multi, te.id) }
check 'team ctx: editor ticket signed, claims e=true, wrapper matches', ticket_ok.(st, j, multi, te.id, true), "#{st} #{j&.except('ticket')}"
st, j = keep.(multi, 'approve (editor)') { act.(multi, te.id, 'approve', { room_id: 'c' * 64 }) }
check 'team ctx: approve as editor -> 200 + approval stored', st == 200 && OpenbenchTaskLayout::NoteApproval.exists?(my_module_id: te.id, room_id: 'c' * 64), "#{st} #{j}"
te.reload
OpenbenchTaskLayout::NoteDoc.create!(my_module_id: te.id, ydoc: "\x00\x00".b, generation: 1, room_id: 'e' * 64, mirrored_digest: sha.('<p>stale</p>'))
ext_before = OpenbenchTaskLayout::NoteVersion.where(my_module_id: te.id, kind: 'external').count
st, j = keep.(multi, 'acknowledge_external (editor)') { act.(multi, te.id, 'acknowledge_external', { digest: sha.(te.description) }) }
ext = OpenbenchTaskLayout::NoteVersion.where(my_module_id: te.id, kind: 'external').to_a
check 'team ctx: acknowledge as editor -> 200, digest updated, exactly one external version archived',
      ext_before.zero? && st == 200 && OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: te.id).mirrored_digest == sha.(te.description) &&
      ext.size == 1 && ext.first.content == te.description, "#{st} #{j} before=#{ext_before} after=#{ext.size}"
# a non-member of the task's team, with a saved selection (team2): denied, selection untouched
st, = keep.(other_only, 'non-member ticket') { tkt.(other_only, task.id) }
check 'team ctx: non-member ticket -> 403', st == 403, st.to_s
st, = keep.(other_only, 'non-member versions') { vers.(other_only, task.id) }
check 'team ctx: non-member versions -> 403', st == 403, st.to_s
st, = keep.(other_only, 'non-member images') { img.(other_only, task.id, [own_t]) }
check 'team ctx: non-member images -> 403', st == 403, st.to_s
st, = keep.(other_only, 'non-member mention search') { search.(other_only, task.id, 'plasmid') }
check 'team ctx: non-member search -> 403', st == 403, st.to_s
st, = keep.(other_only, 'non-member approve') { act.(other_only, task.id, 'approve', { room_id: 'c' * 64 }) }
check 'team ctx: non-member approve -> 403', st == 403, st.to_s
finish!
