# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Production patches: public Notes WebSocket URL (sync_url.rb), clean installs without the example project (no_example_project.rb),
# the internal API's caller check (socket peer + no forwarding header) and the `ydoc` log filter.
# The sync server's RAILS_FORWARDED_PROTO rule is checked separately: sync/test/forwarded_proto_check.mjs.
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

# --- Patch 4: internal API caller check (internal_controller.rb#verify_caller) --------------------------------------------------
# Requests through the full app stack to a task id that cannot exist: 404 = the caller check passed, 403 = refused. Every request carries the
# sync server's X-Forwarded-Proto: https (production runs force_ssl), which must not count as a forwarding header.
INTERNAL_SECRET = OpenbenchTaskLayout::Secrets.internal
def internal_call(remote_addr:, secret: INTERNAL_SECRET, headers: {}, allowed: '127.0.0.1', method: 'GET', body: nil)
  env = Rack::MockRequest.env_for('http://127.0.0.1/obt/internal/docs/0', 'REMOTE_ADDR' => remote_addr, 'HTTP_HOST' => '127.0.0.1',
                                  'HTTP_X_FORWARDED_PROTO' => 'https', method: method, input: body,
                                  'CONTENT_TYPE' => body ? 'application/json' : nil)
  env['HTTP_X_OBT_SECRET'] = secret if secret
  headers.each { |k, v| env[k] = v }
  with_env('OBT_INTERNAL_ALLOWED_IPS' => allowed) do
    status, _h, rbody = Rails.application.call(env)
    rbody.close if rbody.respond_to?(:close)
    status
  end
end
def internal_status(**kw) = internal_call(**kw)
allowed_status = internal_status(remote_addr: '127.0.0.1')
check 'internal: loopback + secret, no forwarding header -> allowed', allowed_status == 404, "status #{allowed_status}"
check 'internal: custom allow-list admits its peer', internal_status(remote_addr: '10.1.2.3', allowed: '10.1.2.3') == 404
check 'internal: custom allow-list without loopback refuses loopback', internal_status(remote_addr: '127.0.0.1', allowed: '10.1.2.3') == 403
check 'internal: allow-list unset defaults to loopback only',
      internal_status(remote_addr: '127.0.0.1', allowed: nil) == 404 && internal_status(remote_addr: '10.1.2.3', allowed: nil) == 403
# remote_addr (socket peer), not remote_ip: Client-IP changes remote_ip but must not change the decision
check 'internal: allowed peer, Client-IP of another host -> still allowed (socket peer decides)',
      internal_status(remote_addr: '127.0.0.1', headers: { 'HTTP_CLIENT_IP' => '10.9.9.9' }) == 404
check 'internal: private non-allowed peer + Client-IP 127.0.0.1 -> 403 (remote_ip would say 127.0.0.1)',
      internal_status(remote_addr: '10.0.0.5', headers: { 'HTTP_CLIENT_IP' => '127.0.0.1' }) == 403
check 'internal: loopback + X-Forwarded-For (proxied) -> 403',
      internal_status(remote_addr: '127.0.0.1', headers: { 'HTTP_X_FORWARDED_FOR' => '100.64.0.7' }) == 403
check 'internal: loopback + forged X-Forwarded-For 127.0.0.1 -> 403',
      internal_status(remote_addr: '127.0.0.1', headers: { 'HTTP_X_FORWARDED_FOR' => '127.0.0.1' }) == 403
check 'internal: loopback + empty X-Forwarded-For -> 403', internal_status(remote_addr: '127.0.0.1', headers: { 'HTTP_X_FORWARDED_FOR' => '' }) == 403
check 'internal: loopback + empty Forwarded -> 403', internal_status(remote_addr: '127.0.0.1', headers: { 'HTTP_FORWARDED' => '' }) == 403
check 'internal: loopback + Forwarded -> 403', internal_status(remote_addr: '127.0.0.1', headers: { 'HTTP_FORWARDED' => 'for=127.0.0.1' }) == 403
check 'internal: tailnet IPv4 peer -> 403', internal_status(remote_addr: '100.64.0.7') == 403
check 'internal: tailnet IPv6 peer (fc00::/7, trusted by remote_ip) -> 403', internal_status(remote_addr: 'fd7a:115c:a1e0::7') == 403
check 'internal: other peer + X-Forwarded-For 127.0.0.1 -> 403',
      internal_status(remote_addr: '10.0.0.5', headers: { 'HTTP_X_FORWARDED_FOR' => '127.0.0.1' }) == 403
check 'internal: loopback, wrong secret -> 403', internal_status(remote_addr: '127.0.0.1', secret: 'f' * 64) == 403
check 'internal: loopback, no secret -> 403', internal_status(remote_addr: '127.0.0.1', secret: nil) == 403

# --- Patch 5: ydoc kept out of the logs ------------------------------------------------------------------------------------------
filtered = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters).filter('ydoc' => 'AAAA', 'room_id' => 'r')
check 'ydoc is filtered by the configured filter', filtered['ydoc'] == '[FILTERED]' && filtered['room_id'] == 'r', filtered.inspect
# runtime wiring: the parameters Rails logs for a real internal store request (start_processing payload)
logged = nil
sub = ActiveSupport::Notifications.subscribe('start_processing.action_controller') { |*, payload| logged ||= payload[:params] }
begin
  internal_call(remote_addr: '127.0.0.1', method: 'POST', body: { ydoc: 'QUJDRA==', room_id: 'a' * 64, base_generation: 0 }.to_json)
ensure
  ActiveSupport::Notifications.unsubscribe(sub)
end
check 'ydoc is filtered in the logged request parameters', logged.is_a?(Hash) && logged['ydoc'] == '[FILTERED]' && logged['room_id'] == 'a' * 64,
      logged.inspect[0, 200]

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
