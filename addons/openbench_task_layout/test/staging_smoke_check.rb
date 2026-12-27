# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Production-parity smoke (bug-test plan v2, Tier 2): run INSIDE a deployed instance (production env, precompiled views, no code
# reloading), e.g. a rehearsal root:  SCINOTE_ROOT=<root> <root>/current/deploy/bin/scinote-run.sh exec bin/rails runner "$(cat this file)"
# Requests go through the real Rails stack in this process with the instance's public HTTPS host (as Tailscale Serve forwards them), so
# host / URL / CSP mistakes show (the trial's dev-only upload bug). Synthetic records only (prefix below), removed at the end.
require 'base64'
include Warden::Test::Helpers
Warden.test_mode!
ActionController::Base.allow_forgery_protection = false   # this process only (as mention_contract_check.rb)
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs) if defined?(ActiveRecord::QueryLogs)
ActiveRecord::Base.logger = nil
$stdout.sync = true   # exit! at the end skips flushing
Rails.logger.level = Logger::WARN
PREFIX = 'OBT QA Staging smoke '
RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail && !ok ? "  (#{detail.to_s[0, 300]})" : ''}"
end
def section(name)
  puts "## #{name}"
  yield
rescue StandardError, SystemStackError => e
  check "#{name}: no exception", false, "#{e.class}: #{e.message} @ #{e.backtrace&.first(3)&.join(' < ')}"
end

url = URI(ENV.fetch('WEB_SERVER_URL'))
admin = User.joins(:user_assignments).where(user_assignments: { assignable_type: 'Team', user_role_id: UserRole.find_predefined_owner_role.id }).order(:id).first
team = admin.teams.first
admin.update_columns(current_team_id: team.id)
S = ActionDispatch::Integration::Session.new(Rails.application)
S.host! url.host
S.https!(url.scheme == 'https')
login_as(admin, scope: :user)
# Each request on its own thread: a request resets the thread's execution state (CurrentAttributes), which would break model calls here
def req(verb, path, **opts) = Thread.new { S.public_send(verb, path, **opts); S.response }.value
s = Object.new.tap { |o| o.define_singleton_method(:response) { @r }; %i(get post).each { |v| o.define_singleton_method(v) { |path, **opts| @r = req(v, path, **opts) } } }
h = Rails.application.routes.url_helpers
stamp = Time.now.to_i
project = Project.create!(name: "#{PREFIX}#{stamp}", team: team, created_by: admin, visibility: :hidden)
exp = Experiment.create!(name: 'staging smoke', project: project, created_by: admin, last_modified_by: admin)
task = MyModule.create!(name: 'staging smoke', experiment: exp, created_by: admin, last_modified_by: admin, x: 0, y: 0, description: '')
repo = Repository.create!(name: "#{PREFIX}#{stamp}", team: team, created_by: admin)
item = RepositoryRow.create!(repository: repo, name: 'staging smoke item', created_by: admin, last_modified_by: admin)

section 'environment' do
  check 'production environment, no code reloading', Rails.env.production? && !Rails.application.config.reloading_enabled?
  check 'Deface off at runtime, views precompiled', ENV['DEFACE_ENABLED'] == 'false' && Rails.root.join('app/compiled_views').directory?
  check 'WEB_SERVER_URL is https on the public host', url.scheme == 'https' && url.host.present?, ENV['WEB_SERVER_URL']
end

section 'pages through the real stack' do
  s.get h.protocols_my_module_path(task)
  check 'task page 200', s.response.status == 200, s.response.status
  body = s.response.body
  check 'Notes pane rendered exactly once (overrides applied once)', body.scan('id="obt-notes-root"').size == 1, body.scan('id="obt-notes-root"').size
  check 'Notes sync URL is the public wss path', ENV['OBT_SYNC_PUBLIC_URL'].to_s.start_with?("wss://#{url.host}/"), ENV['OBT_SYNC_PUBLIC_URL']
  s.get h.repository_path(repo)
  check 'inventory page 200', s.response.status == 200, s.response.status
  check 'item panel script included once', s.response.body.scan('function monitor(id, m)').size == 1, s.response.body.scan('function monitor(id, m)').size
  s.get "/obt/items/#{item.id}/where_used", headers: { 'Accept' => 'application/json' }
  check 'item panel data 200', s.response.status == 200, s.response.status
end

section 'uploads' do
  s.post '/rails/active_storage/direct_uploads', params: { blob: { filename: 'smoke.csv', byte_size: 6, checksum: Base64.strict_encode64(Digest::MD5.digest("a,b\n1\n")), content_type: 'text/csv' } }.to_json,
                                                 headers: { 'Content-Type' => 'application/json', 'Accept' => 'application/json' }
  du = (JSON.parse(s.response.body) rescue {})
  target = du.dig('direct_upload', 'url').to_s
  check 'direct upload answered', s.response.status == 200 && target.present?, [s.response.status, s.response.body[0, 200]]
  check 'direct upload URL is same-origin (https public host or relative)', target.start_with?('/') || URI(target).host == url.host, target
  result = task.results.create!(name: "#{PREFIX}result", user: admin, last_modified_by: admin)
  blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("wavelength,abs\n260,0.5\n"), filename: 'smoke-result.csv', content_type: 'text/csv')
  s.post h.upload_attachment_my_module_result_path(task, result), params: { signed_blob_id: blob.signed_id }, headers: { 'Accept' => 'application/json' }
  check 'file attached to a Result', s.response.status == 200 && result.reload.assets.any?, [s.response.status, s.response.body[0, 200]]
  png = Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
  img = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(png), filename: 'smoke.png', content_type: 'image/png')
  img.analyze
  check 'image analysed (no recursion after load)', img.reload.analyzed?
  check 'image variant processed (libvips)', img.variant(resize_to_limit: [10, 10]).processed.present?
end

section 'PDF report' do
  report = Report.create!(name: "#{PREFIX}report", project: project, user: admin, team: team, last_modified_by: admin, settings: Report::DEFAULT_SETTINGS)
  Reports::PdfJob.perform_now(report.id, user_id: admin.id)
  report.reload
  check 'PDF report generated', report.pdf_ready? && report.pdf_file.attached?, report.pdf_file_status
end

section 'daily jobs' do
  check '-80 check runs', OpenbenchTaskLayout::Minus80.run.is_a?(Integer)
  check 'in-use check runs', OpenbenchTaskLayout::InUse.run.is_a?(Integer)
  check 'scheduler only in the worker', ENV['SCINOTE_SCHEDULER_ENABLED'].blank?, ENV['SCINOTE_SCHEDULER_ENABLED']
end

section 'cleanup' do
  Report.where('name LIKE ?', "#{PREFIX}%").find_each(&:destroy!)
  Project.where('name LIKE ?', "#{PREFIX}%").find_each do |pr|          # also leftovers of an interrupted run
    task_ids = MyModule.joins(:experiment).where(experiments: { project_id: pr.id }).pluck(:id)
    Result.where(my_module_id: task_ids).find_each(&:destroy!)
    Activity.where(project_id: pr.id).delete_all
    MyModule.where(id: task_ids).find_each(&:destroy!); Experiment.where(project_id: pr.id).find_each(&:destroy!); pr.destroy!
  end
  Repository.where('name LIKE ?', "#{PREFIX}%").find_each { |r| r.repository_rows.each { |x| x.repository_cells.destroy_all }; r.destroy! }
  # the files this run uploaded (the direct-upload blob is never attached; the image and its variant are not attached either)
  ActiveStorage::Blob.where(filename: %w(smoke.csv smoke.png smoke-result.csv)).where('created_at > ?', 1.hour.ago).find_each { |b| b.attachments.none? && b.purge }
  check 'synthetic records removed', !Project.exists?(project.id) && !Repository.exists?(repo.id)
end

failed = RESULTS.reject(&:last)
puts "\n#{RESULTS.size - failed.size}/#{RESULTS.size} passed"
failed.each { |label, _| puts "FAILED: #{label}" }
exit!(failed.empty? ? 0 : 1)
