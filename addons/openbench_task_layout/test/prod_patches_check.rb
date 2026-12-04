# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Production patches: public Notes WebSocket URL (sync_url.rb) and clean installs without the example project (no_example_project.rb).
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/prod_patches_check.rb
# Creates disposable synthetic teams in the current database and deletes them (and any templates jobs it queued) afterwards.
# Any failed assertion => exit 1.
ActiveRecord::Base.logger = nil

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end

def with_env(vars)
  old = vars.keys.to_h { |k| [k, ENV[k]] }
  vars.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  yield
ensure
  old.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
end

def rejects?(url, env = 'production')
  with_env('OBT_SYNC_PUBLIC_URL' => url) { OpenbenchTaskLayout::SyncUrl.validate!(ActiveSupport::StringInquirer.new(env)) }
  false
rescue ArgumentError
  true
end

SU = OpenbenchTaskLayout::SyncUrl
GOOD = 'wss://eln.example.org/notes-sync/ws'

# --- Patch 1: public sync URL -------------------------------------------------------------------------------------------------
with_env('OBT_SYNC_PUBLIC_URL' => nil, 'OBT_SYNC_PORT' => '3100', 'OBT_SYNC_ORIGIN' => 'ws://dev.example.org:3100') do
  check 'unset: dev ws_url fallback', SU.ws_url('dev.example.org') == 'ws://dev.example.org:3100'
  check 'unset: CSP source from OBT_SYNC_ORIGIN', SU.csp_source == 'ws://dev.example.org:3100'
  check 'unset: validation passes', !rejects?(nil)
end
with_env('OBT_SYNC_PUBLIC_URL' => GOOD, 'OBT_SYNC_ORIGIN' => nil) do
  check 'set: ws_url is the public URL', SU.ws_url('ignored.example.org') == GOOD
  check 'set: CSP source is the exact URL', SU.csp_source == GOOD
end
check 'accepts wss URL with path', !rejects?(GOOD)
check 'accepts wss URL with port', !rejects?('wss://eln.example.org:8443/ws')
check 'rejects ws:// in production', rejects?('ws://eln.example.org/ws')
check 'accepts ws:// in development', !rejects?('ws://eln.example.org/ws', 'development')
check 'rejects https scheme', rejects?('https://eln.example.org/ws')
check 'rejects credentials', rejects?('wss://u:p@eln.example.org/ws')
check 'rejects query', rejects?('wss://eln.example.org/ws?x=1')
check 'rejects fragment', rejects?('wss://eln.example.org/ws#x')
check 'rejects port 0', rejects?('wss://eln.example.org:0/ws')
check 'rejects port 70000', rejects?('wss://eln.example.org:70000/ws')
check 'rejects missing host', rejects?('wss:///ws')
check 'rejects trailing slash path', rejects?('wss://eln.example.org/notes-sync/')
check 'rejects garbage', rejects?('wss://exa mple/ws')

# --- Patch 3: no example project --------------------------------------------------------------------------------------------------
NEP = OpenbenchTaskLayout::NoExampleProject
NEP.install!; NEP.install!
check 'install! is idempotent (Team)', Team.ancestors.count(NEP::TeamHook) == 1
check 'install! is idempotent (TemplatesService)', TemplatesService.ancestors.count(NEP::ServiceHook) == 1

user = User.order(:id).first
teams = []
template_jobs = -> { Delayed::Job.where(queue: 'templates') }
before_ids = template_jobs.call.pluck(:id)
new_jobs = -> { template_jobs.call.where.not(id: before_ids) }
make_team = lambda do |label|
  Team.create!(name: "obt-prod-check #{label} #{SecureRandom.hex(3)}", created_by: user).tap { |t| teams << t }
end

begin
  # a job serialized BEFORE the patch is enabled (flag unset = upstream behaviour) ...
  old_team = nil
  with_env('OBT_EXAMPLE_PROJECT' => nil) { old_team = make_team.call('pre-patch') }
  old_job = new_jobs.call.order(:id).last
  check 'flag unset: team creation queues a templates job (upstream)', old_job.present?

  with_env('OBT_EXAMPLE_PROJECT' => 'false') do
    jobs_before = new_jobs.call.count
    team = make_team.call('patched')
    check 'flag false: team creation queues no templates job', new_jobs.call.count == jobs_before
    check 'flag false: new team has no project', team.projects.count.zero?
    TemplatesService.new.schedule_creation_for_user(user)
    check 'flag false: sign-in hook queues nothing', new_jobs.call.count == jobs_before
    check 'flag false: update_team is a no-op', TemplatesService.new.update_team(team) == false && team.projects.count.zero?
    updated, = TemplatesService.new.update_all_templates
    check 'flag false: update_all_templates updates nothing', updated.zero?
    # ... runs through a real worker without creating a project or being retried
    if old_job
      ok = Delayed::Worker.new.run(old_job)
      check 'flag false: pre-patch job completes', ok && !Delayed::Job.exists?(old_job.id)
      check 'flag false: pre-patch job created no project', old_team.projects.count.zero?
    end
  end
rescue StandardError => e
  check "no exception (#{e.class}: #{e.message})", false
  puts e.backtrace.first(8)
ensure
  new_jobs.call.delete_all
  teams.each { |t| Team.find_by(id: t.id)&.destroy! }
  check 'cleanup removed the synthetic teams', teams.none? { |t| Team.exists?(t.id) }
end

failed = RESULTS.reject(&:last)
puts "SUMMARY: #{RESULTS.size - failed.size}/#{RESULTS.size} passed#{failed.empty? ? '' : "  FAILED: #{failed.map(&:first).join(' | ')}"}"
$stdout.flush
exit!(failed.empty? ? 0 : 1)
