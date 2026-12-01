# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Sanitized SVG display (ImagesController#svg, NoteRenderer.image_path; plan: .trial/bugfix/svg-display-plan/plan-v7.md), request level.
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/svg_display_check.rb
# Creates disposable synthetic records (project with two tasks, check users, a copy of the task) in the current database and deletes them
# afterwards. Checks: resolver + renderer paths, response headers, body = sanitizer output, authorization (anonymous, outsider, member
# without task access, removed member, another task's token, unknown token, non-SVG token), bounded reads (byte_size over the cap -> no
# storage read; stored object larger than its metadata -> no sanitizer call; missing file), an unsanitizable SVG -> 404, the original
# download stays an octet-stream attachment, a copied task's SVG resolves through the copy. OBT_KEEP=1 keeps the project for the browser
# check (prints ids; delete later with OBT_CLEANUP=<project id>). Any failed assertion => exit 1.
include Warden::Test::Helpers
Warden.test_mode!
ActionController::Base.allow_forgery_protection = false
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs) if defined?(ActiveRecord::QueryLogs)
Rails.logger.level = Logger::WARN
ActiveRecord::Base.logger = nil
Delayed::Worker.delay_jobs = false

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end
S = OpenbenchTaskLayout::SvgSanitizer
PREFIX = 'OBT QA SVG Display '
CHECK_EMAIL = /\Aobt-svgcheck-.*@example\.invalid\z/

def cleanup(project)
  exp_ids = Experiment.where(project_id: project.id).pluck(:id)
  task_ids = MyModule.where(experiment_id: exp_ids).pluck(:id)
  OpenbenchTaskLayout::NoteDoc.where(my_module_id: task_ids).delete_all
  OpenbenchTaskLayout::NoteVersion.where(my_module_id: task_ids).delete_all
  TinyMceAsset.where(object_type: 'MyModule', object_id: task_ids).find_each(&:destroy)
  Activity.where(project_id: project.id).delete_all
  MyModule.where(id: task_ids).find_each(&:destroy!)
  Experiment.where(id: exp_ids).find_each(&:destroy!)
  project.destroy!
  User.where('email LIKE ?', 'obt-svgcheck-%@example.invalid').find_each do |u|
    next unless u.email.match?(CHECK_EMAIL)

    UserAssignment.where(user_id: u.id).delete_all
    u.destroy
  end
  check 'cleanup: synthetic project, tasks and users removed',
        !Project.exists?(project.id) && !MyModule.exists?(id: task_ids) && !User.where('email LIKE ?', 'obt-svgcheck-%').exists?
end

def finish!
  failed = RESULTS.reject { |_, ok| ok }
  puts "SUMMARY: #{RESULTS.size - failed.size}/#{RESULTS.size} passed" + (failed.empty? ? '' : "  FAILED: #{failed.map(&:first).join(' | ')}")
  $stdout.flush
  exit!(failed.empty? && RESULTS.any? ? 0 : 1)
end

if (pid = ENV['OBT_CLEANUP'].presence)
  project = Project.find_by(id: pid)
  abort 'not a synthetic check project' unless project&.name&.start_with?(PREFIX)
  cleanup(project)
  finish!
end

# spies (this process only)
$chunk_reads = 0
$sanitize_calls = 0
ActiveStorage::Service::DiskService.prepend(Module.new do
  def download_chunk(...)
    $chunk_reads += 1
    super
  end
end)
S.singleton_class.prepend(Module.new do
  def call(...)
    $sanitize_calls += 1
    super
  end
end)

FIGURE = File.binread(File.expand_path('fixtures/matplotlib_flat.svg', __dir__))
BROKEN = %(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9"><script>alert(1)</script></svg>)   # nothing displayable
SMALL = %(<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><rect width="24" height="24" fill="#2a7"/></svg>)
PNG = Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
in_thread = ->(&blk) { t = Thread.new(&blk); ActiveSupport::Dependencies.interlock.permit_concurrent_loads { t.value } }
with_adapter = lambda do |adapter, &blk|
  previous = ActiveJob::Base.queue_adapter
  ActiveJob::Base.queue_adapter = adapter
  blk.call
ensure
  ActiveJob::Base.queue_adapter = previous
end
def mkuser(tag)
  u = User.new(full_name: "OBT svg check #{tag}", initials: 'OS', email: "obt-svgcheck-#{tag}@example.invalid",
               password: (pw = "Aa1!#{SecureRandom.hex(8)}"), password_confirmation: pw)
  u.skip_confirmation! if u.respond_to?(:skip_confirmation!)
  u.confirmed_at ||= Time.current
  u.save!(validate: false)
  u
end
def join(user, team, role, by)
  UserAssignment.create!(user: user, assignable: team, user_role: UserRole.find_by!(name: role), assigned: :manually, assigned_by: by)
  user.update_columns(current_team_id: team.id)
end
url = Rails.application.routes.url_helpers

admin = User.find_by!(email: 'admin@example.org')
team = admin.teams.first
admin.permission_team = team
project = nil
begin
  project = Project.create!(name: "#{PREFIX}#{Time.now.to_i}", team: team, created_by: admin)
  exp = Experiment.create!(name: 'OBT QA svg display', project: project, created_by: admin, last_modified_by: admin)
  task = MyModule.create!(name: 'OBT QA svg display', experiment: exp, created_by: admin, last_modified_by: admin, x: 0, y: 0)
  other = MyModule.create!(name: 'OBT QA svg display other', experiment: exp, created_by: admin, last_modified_by: admin, x: 50, y: 50)
  # broken storage objects live on their own task, so the copy of `task` below is not affected by them
  aux = MyModule.create!(name: 'OBT QA svg display storage', experiment: exp, created_by: admin, last_modified_by: admin, x: 100, y: 100)
  attach = lambda do |owner, bytes, name, type|
    asset = TinyMceAsset.create!(object: owner, team: team, estimated_size: bytes.bytesize, saved: true)
    asset.image.attach(io: StringIO.new(bytes), filename: name, content_type: type)
    asset
  end
  assets = {
    figure: attach.(task, FIGURE, 'qa-plot.svg', 'image/svg+xml'), broken: attach.(task, BROKEN, 'qa-broken.svg', 'image/svg+xml'),
    big_meta: attach.(aux, SMALL, 'qa-bigmeta.svg', 'image/svg+xml'), big_file: attach.(aux, SMALL, 'qa-bigfile.svg', 'image/svg+xml'),
    missing: attach.(aux, SMALL, 'qa-missing.svg', 'image/svg+xml'), png: attach.(task, PNG, 'qa-gel.png', 'image/png'),
    foreign: attach.(other, SMALL, 'qa-other.svg', 'image/svg+xml')
  }
  tok = assets.transform_values { |a| Base62.encode(a.id) }
  check 'fixtures: SVG blobs identified as image/svg+xml', assets.except(:png).values.all? { |a| a.image.blob.content_type == 'image/svg+xml' }
  # metadata says over the cap / stored file larger than its metadata / stored file gone
  assets[:big_meta].image.blob.update_columns(byte_size: S::MAX_BYTES + 1)
  big = assets[:big_file].image.blob
  File.binwrite(big.service.path_for(big.key), SMALL + (' ' * (S::MAX_BYTES + 10)))
  gone = assets[:missing].image.blob
  File.delete(gone.service.path_for(gone.key))
  OpenbenchTaskLayout.with_note_writer do
    task.update!(description: %(<p>QA svg</p><p><img data-mce-token="#{tok[:figure]}" alt="svg figure"></p>) +
                              %(<p><img data-mce-token="#{tok[:broken]}" alt="broken svg"></p><p><img data-mce-token="#{tok[:png]}" alt="png"></p>))
  end
  # a team member WITHOUT access to this project's task, an outsider, and a removed member
  member = mkuser('member'); join(member, team, 'User', admin)
  outsider = mkuser('outsider')
  removed = mkuser('removed'); join(removed, team, 'User', admin)
  UserAssignment.where(user: removed, assignable: team).destroy_all

  get = lambda do |user, path|
    in_thread.call do
      s = ActionDispatch::Integration::Session.new(Rails.application); s.host! 'localhost'
      user ? login_as(user, scope: :user) : logout(:user)
      s.get path
      s.response
    end
  end
  svg_path = ->(t, token) { url.obt_image_svg_path(task_id: t.id, token: token) }

  # resolver + renderer
  resolved = in_thread.call do
    s = ActionDispatch::Integration::Session.new(Rails.application); s.host! 'localhost'
    login_as(admin, scope: :user)
    s.post '/obt/images/resolve', params: { task_id: task.id, tokens: [tok[:figure], tok[:png], tok[:foreign]] }, as: :json
    JSON.parse(s.response.body)['images']
  end
  check 'resolve: SVG -> the task-bound svg route', resolved[tok[:figure]] == svg_path.(task, tok[:figure]), resolved[tok[:figure]].inspect
  check "resolve: PNG unchanged (original blob); another task's SVG -> null", resolved[tok[:png]].to_s.include?('/blobs/') && resolved[tok[:foreign]].nil?
  view = ApplicationController.new.view_context
  rendered = Nokogiri::HTML::DocumentFragment.parse(OpenbenchTaskLayout::NoteRenderer.render(task.description, task, view))
  srcs = rendered.css('img').to_h { |i| [i['alt'], i['src']] }
  check 'NoteRenderer: SVG <img> uses the same svg route', srcs['svg figure'] == svg_path.(task, tok[:figure]) &&
                                                           srcs['broken svg'] == svg_path.(task, tok[:broken]), srcs.inspect

  # the served figure
  expected = S.call(FIGURE)
  $sanitize_calls = 0
  r = get.(admin, svg_path.(task, tok[:figure]))
  h = r.headers
  check 'svg: 200 image/svg+xml; charset=utf-8, inline', r.status == 200 && h['Content-Type'] == 'image/svg+xml; charset=utf-8' &&
                                                          h['Content-Disposition'].to_s.start_with?('inline'), "#{r.status} #{h['Content-Type']} #{h['Content-Disposition']}"
  check 'svg: exact sandboxing CSP (core CSP not applied)', h['Content-Security-Policy'] == OpenbenchTaskLayout::ImagesController::SVG_CSP, h['Content-Security-Policy']
  check 'svg: nosniff, private no-store, CORP same-origin, no-referrer',
        h['X-Content-Type-Options'] == 'nosniff' && h['Cache-Control'] == 'private, no-store' &&
        h['Cross-Origin-Resource-Policy'] == 'same-origin' && h['Referrer-Policy'] == 'no-referrer', h.slice('X-Content-Type-Options', 'Cache-Control').inspect
  check 'svg: body is the sanitizer output (sanitized on serve)', r.body == expected && $sanitize_calls == 1, "calls #{$sanitize_calls}"
  body = Nokogiri::XML(r.body) { |c| c.strict.nonet }
  check 'svg: body re-parsed: SVG namespace only, no script/style/foreignObject/handlers',
        body.xpath('//*').all? { |n| n.namespace&.href == 'http://www.w3.org/2000/svg' } &&
        body.xpath('//*').none? { |n| %w(script style foreignObject a image).include?(n.name) || n.attribute_nodes.any? { |a| a.name.start_with?('on') } }

  # authorization (and no storage read for any refused request)
  $chunk_reads = 0
  check 'anonymous -> not served', ![200].include?(get.(nil, svg_path.(task, tok[:figure])).status), get.(nil, svg_path.(task, tok[:figure])).status.to_s
  { 'outsider (other team)' => outsider, 'member without access to the task' => member, 'removed member' => removed }.each do |label, user|
    st = get.(user, svg_path.(task, tok[:figure])).status
    check "#{label} -> 403", st == 403, st.to_s
  end
  check "another task's SVG token -> 404", get.(admin, svg_path.(task, tok[:foreign])).status == 404
  check 'unknown token -> 404', get.(admin, svg_path.(task, Base62.encode(TinyMceAsset.maximum(:id).to_i + 1000))).status == 404
  check 'non-SVG token (PNG) -> 404', get.(admin, svg_path.(task, tok[:png])).status == 404
  check 'refused requests read no storage', $chunk_reads.zero?, "reads #{$chunk_reads}"
  check 'unsanitizable SVG (nothing displayable) -> 404', get.(admin, svg_path.(task, tok[:broken])).status == 404

  # bounded reads
  $chunk_reads = 0
  st = get.(admin, svg_path.(aux, tok[:big_meta])).status
  check 'byte_size over the cap -> 404 without any storage read', st == 404 && $chunk_reads.zero?, "#{st}, reads #{$chunk_reads}"
  $chunk_reads = 0; $sanitize_calls = 0
  st = get.(admin, svg_path.(aux, tok[:big_file])).status
  check 'stored object larger than its metadata -> 404, one bounded read, sanitizer not called',
        st == 404 && $chunk_reads == 1 && $sanitize_calls.zero?, "#{st}, reads #{$chunk_reads}, sanitize #{$sanitize_calls}"
  check 'missing stored file -> 404', get.(admin, svg_path.(aux, tok[:missing])).status == 404

  # the original download (core): still an octet-stream attachment at the end of the redirect chain
  path = "/tiny_mce_assets/#{tok[:figure]}/download"
  final = in_thread.call do
    s = ActionDispatch::Integration::Session.new(Rails.application); s.host! 'localhost'
    login_as(admin, scope: :user)
    6.times do
      s.get path
      break unless s.response.redirect?

      path = s.response.location
    end
    s.response
  end
  check 'original download: final response is application/octet-stream + attachment',
        final.status == 200 && final.media_type == 'application/octet-stream' && final.headers['Content-Disposition'].to_s.start_with?('attachment'),
        "#{final.status} #{final.media_type} #{final.headers['Content-Disposition'].to_s[0, 40]}"

  # a copied task: its own copy of the image resolves through the copy's task
  dst = Experiment.create!(name: 'OBT QA svg copy dst', project: project, created_by: admin, last_modified_by: admin)
  copy = with_adapter.(:inline) { task.deep_clone_to_experiment(admin, dst) }
  copy = MyModule.find(copy.id)
  copy_token = copy.description.to_s[/data-mce-token="([^"]+)"[^>]*alt="svg figure"/, 1] ||
               copy.description.to_s[/alt="svg figure"[^>]*data-mce-token="([^"]+)"/, 1]
  st = copy_token && get.(admin, svg_path.(copy, copy_token)).status
  check "copied task: its SVG token serves through the copy's route", st == 200 && copy_token != tok[:figure], "token #{copy_token.inspect}, #{st}"
  check "copied task: the source's token is not served through the copy", get.(admin, svg_path.(copy, tok[:figure])).status == 404

  OpenbenchTaskLayout::NoteVersion.create!(my_module: task, kind: 'original_html', content: task.description, created_at: Time.current)
  if ENV['OBT_KEEP'] == '1'
    puts "KEPT: project #{project.id}, task #{task.id}; figure #{tok[:figure]}, broken #{tok[:broken]}, png #{tok[:png]}"
    project = nil
  end
ensure
  cleanup(project) if project
end
finish!
