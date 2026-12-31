# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# "Report a bug" server side: in-process requests, a temporary report folder, GitHub replaced by a local stub (nothing leaves the machine).
# Everything written to the database is rolled back. Run on a development copy:
#   .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/bug_reports_check.rb
require 'socket'
require 'tmpdir'
require 'rack/test'
abort 'development copy only' unless Rails.env.development?

B = OpenbenchTaskLayout::BugReports
GH = OpenbenchTaskLayout::BugReportGithub
ActiveRecord::Base.logger = nil
Rails.logger.level = :fatal
# in-process requests clear the runner's execution context, which the query log tags need at rollback
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs)

# ---- the stub -------------------------------------------------------------------------------------------------------------------------
STUB = { mode: :ok, requests: [], issues: [] }
server = TCPServer.new('127.0.0.1', 0)
Thread.new do
  loop do
    sock = server.accept
    Thread.new(sock) do |c|
      verb, path = c.gets.to_s.split
      headers = {}
      while (line = c.gets) && line != "\r\n"
        k, v = line.split(':', 2)
        headers[k.downcase] = v.strip
      end
      body = c.read(headers['content-length'].to_i)
      STUB[:requests] << [verb, path, headers, body.to_s.dup.force_encoding('UTF-8')]
      sleep 5 if STUB[:mode] == :slow
      code, payload =
        if STUB[:mode] == :down then [500, {}]
        elsif STUB[:mode] == :redirect then [301, {}]
        elsif verb == 'GET' then [200, STUB[:issues]]
        else [201, { number: 7, html_url: 'https://github.com/example/stub/issues/7' }]
        end
      json = JSON.generate(payload)
      extra = code == 301 ? "Location: http://127.0.0.1:1/elsewhere\r\n" : ''
      c.write("HTTP/1.1 #{code} X\r\n#{extra}Content-Type: application/json\r\nContent-Length: #{json.bytesize}\r\nConnection: close\r\n\r\n#{json}")
      c.close
    rescue IOError, SystemCallError
      nil
    end
  end
end
STUB_URI = URI("http://127.0.0.1:#{server.addr[1]}")
GH.define_singleton_method(:endpoint) { STUB_URI }

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << (ok ? true : false)
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail && !ok ? "  (#{detail.to_s[0, 300]})" : ''}"
end

include Warden::Test::Helpers
Warden.test_mode!

def session_for(user)
  s = ActionDispatch::Integration::Session.new(Rails.application)
  s.host! 'localhost'
  if user
    login_as(user, scope: :user)
    s.get('/users/sign_in')
  end
  s
end

def json(s) = (JSON.parse(s.response.body) rescue {})

PNG = "\x89PNG\r\n\x1a\n\0\0\0\rIHDR".b + ("\0".b * 40)
JPEG = "\xFF\xD8\xFF\xE0\0\x10JFIF\0".b + ("\0".b * 40)
WEBP = "RIFF\x24\0\0\0WEBPVP8 ".b + ("\0".b * 40)
# the EBML header Chrome's MediaRecorder writes, DocType "webm"
WEBM = ['1a45dfa39f4286810142f7810142f2810442f381084282847765626d42878104428581021853806701ffffffffffffff'].pack('H*')
MKV = WEBM.sub('webm', 'mkv!').b
MP4 = "\0\0\0\x18ftypmp42\0\0\0\0mp42isom".b

def upload(bytes, name = 'x.bin', type = 'application/octet-stream')
  @tmp_files ||= []
  f = Tempfile.new('obt-bug-check', binmode: true)
  f.write(bytes)
  f.flush
  @tmp_files << f
  Rack::Test::UploadedFile.new(f.path, type, true, original_filename: name)
end

def preview(s, title: 'Buttons overlap', expected: 'side by side', saw: 'stacked')
  s.post('/obt/bug_reports/preview', params: { title: title, expected: expected, saw: saw }, as: :json)
  json(s)
end

def submit(s, id, post: false, title: 'Buttons overlap', expected: 'side by side', saw: 'stacked', **extra)
  Rails.cache.clear
  s.post('/obt/bug_reports', params: { id: id, title: title, expected: expected, saw: saw, post: post.to_s, **extra })
  json(s)
end

def mode_of(path) = File.stat(path).mode & 0o777

saved_env = ENV.to_h.slice('OBT_BUG_REPORT_DIR', 'OBT_BUG_REPORT_TOKEN', 'OBT_BUG_REPORT_REPO')
forgery = ActionController::Base.allow_forgery_protection
ActionController::Base.allow_forgery_protection = false

Dir.mktmpdir('obt-bugs') do |root|
  ActiveRecord::Base.transaction do
    ENV['OBT_BUG_REPORT_DIR'] = root
    ENV.delete('OBT_BUG_REPORT_TOKEN')
    ENV['OBT_BUG_REPORT_REPO'] = 'example/stub'
    admin = User.find_by!(email: 'admin@example.org')
    other = User.create!(full_name: 'QA Other', initials: 'QA', email: "qa-#{SecureRandom.hex(5)}@example.org",
                         password: "#{SecureRandom.alphanumeric(20)}aA1!", confirmed_at: Time.current, current_team_id: admin.current_team_id)
    me = session_for(admin)
    them = session_for(other)

    puts '## access'
    anon = session_for(nil)
    anon.post('/obt/bug_reports/preview', params: { title: 't', saw: 's' }, as: :json)
    check 'signed out: preview refused', anon.response.status == 401, anon.response.status
    anon.post('/obt/bug_reports', params: { title: 't' }, as: :json)
    check 'signed out: create refused', anon.response.status == 401, anon.response.status
    ActionController::Base.allow_forgery_protection = true
    me.post('/obt/bug_reports/preview', params: { title: 't', saw: 's' }, as: :json)
    check 'no CSRF token: refused with JSON', me.response.status == 422 && json(me)['error'].present?, me.response.status
    ActionController::Base.allow_forgery_protection = false

    puts '## page wiring'
    me.get('/navigations/top_menu', as: :json)
    check 'gear menu has the item', json(me)['settings_menu'].to_a.any? { |l| l['url'] == '#obt-bug' }, json(me)['settings_menu']
    me.get('/dashboard')
    check 'signed-in page loads bug.js', me.response.body.include?('/obt/assets/bug.js')
    check 'CSP allows blob: media', me.response.headers['Content-Security-Policy'].to_s[/media-src[^;]*/].to_s.include?('blob:'),
          me.response.headers['Content-Security-Policy']
    me.get('/obt/assets/bug.js')
    check 'bug.js is served', me.response.status == 200 && me.response.body.include?('__obtBug')
    anon.get('/users/sign_in')
    check 'sign-in page removes the draft, with a nonce', anon.response.body =~ /<script nonce="[^"]+">indexedDB\.deleteDatabase\('obt-bug'\)/
    check 'sign-in page does not load the panel', !anon.response.body.include?('/obt/assets/bug.js')

    puts '## preview and issue text'
    nasty = "```\n````\n@someone <img src=x> #1\r\nsecond"
    p1 = preview(me, title: "  Line\none @team \u202E ", expected: nasty, saw: 'seen')
    id = p1['id']
    check 'preview: id format', id.to_s.match?(B::ID), p1
    check 'preview: title is one line, mention neutralized', p1['title'] == "[#{id}] Line one @\u200Bteam", p1['title'].inspect
    check 'preview: posting off without a token', p1['posting'] == false
    check 'preview: fence longer than the backticks inside', p1['body'].include?("`````text\n```\n````\n@someone <img src=x> #1\nsecond\n`````"), p1['body']
    check 'preview: body has only id, expected, observed',
          p1['body'] == "Bug ID: #{id}\n\n## Expected\n\n`````text\n```\n````\n@someone <img src=x> #1\nsecond\n`````\n\n## What happened\n\n```text\nseen\n```\n", p1['body']
    preview(me, title: '')
    check 'preview: title required', me.response.status == 422
    preview(me, saw: ' ')
    check 'preview: observed required', me.response.status == 422
    preview(me, title: 'x' * 151)
    check 'preview: title limit', me.response.status == 422
    preview(me, saw: 'x' * 4001)
    check 'preview: text limit', me.response.status == 422
    preview(me, saw: "#{'x' * 2000}\r\n#{'y' * 1999}")
    check 'preview: CRLF counts once', me.response.status == 200, me.response.body

    puts '## saving'
    id = preview(me)['id']
    out = submit(me, id, screenshots: [upload(PNG, '../../evil.sh'), upload(JPEG, 'b.png'), upload(WEBP)], recording: upload(WEBM, 'r.exe'),
                         page_path: "/modules/1/protocols`\n## x", viewport: '800x600', surface: 'browser')
    dir = File.join(root, id)
    check 'saved as local_only', me.response.status == 200 && out['state'] == 'local_only', me.response.body
    names = Dir.children(dir).sort
    check 'server-assigned file names', names == %w(recording.webm report.md screenshot-01.png screenshot-02.jpg screenshot-03.webp status.json), names
    check 'folder 0700, files 0600', mode_of(dir) == 0o700 && names.all? { |n| mode_of(File.join(dir, n)) == 0o600 }, [mode_of(dir), names.map { |n| mode_of(File.join(dir, n)) }]
    check 'content kept', File.binread(File.join(dir, 'screenshot-01.png')) == PNG
    md = File.read(File.join(dir, 'report.md'), encoding: 'UTF-8')
    check 'report.md: media, diagnostics, reporter', md.include?('![screenshot 1](screenshot-01.png)') && md.include?('[recording](recording.webm)') &&
                                                    md.include?('by ' + admin.full_name) && md.include?('- Page: `/modules/1/protocols ## x`') &&
                                                    md.include?('not posted (saved on lab server only)'), md
    check 'no temporary folder left', Dir.children(root).grep(/\A\.tmp/).empty?
    out2 = submit(me, id, title: 'changed')
    check 'same id, same user: stored status, nothing new', me.response.status == 200 && out2['title'] == out['title'] && Dir.children(root).grep(B::ID).size == 1, out2
    submit(them, id)
    check 'same id, other user: conflict', them.response.status == 409, them.response.status
    ['../x', 'BUG-20260101-000000-zzzzzz', "#{id}/..", ''].each do |bad|
      submit(me, bad)
      check "bad id #{bad.inspect} refused", me.response.status == 422, me.response.status
    end
    id2 = preview(me)['id']
    submit(me, id2, recording: upload(MP4))
    check 'mp4 accepted', me.response.status == 200 && File.exist?(File.join(root, id2, 'recording.mp4')), me.response.body

    puts '## refused uploads'
    refuse = lambda do |label, code, **parts|
      bad = preview(me)['id']
      res = submit(me, bad, **parts)
      check label, me.response.status == code && !File.exist?(File.join(root, bad)) && res['error'].present?, [me.response.status, res]
    end
    refuse.call('text as screenshot', 422, screenshots: [upload('<svg/>', 'a.png', 'image/png')])
    refuse.call('gif as screenshot', 422, screenshots: [upload('GIF89a'.b + ("\0" * 30))])
    refuse.call('image as recording', 422, recording: upload(PNG))
    refuse.call('matroska that is not webm', 422, recording: upload(MKV))
    refuse.call('truncated EBML', 422, recording: upload(WEBM[0, 6]))
    refuse.call('empty file', 422, screenshots: [upload('')])
    refuse.call('plain string as file', 422, screenshots: ['x'])
    refuse.call('11 screenshots', 422, screenshots: Array.new(11) { upload(PNG) })
    refuse.call('one file over 10 MB', 413, screenshots: [upload(PNG + ("\0".b * B::MAX_FILE))])
    refuse.call('report over 30 MB', 413, screenshots: Array.new(4) { upload(PNG + ("\0".b * (8 * 1024 * 1024))) })
    big = File.join(root, 'filler')
    File.open(big, 'wb') { |f| f.truncate(B::MAX_FOLDER - 1000) }
    refuse.call('report folder full', 507, screenshots: [upload(PNG)])
    File.delete(big)

    old = File.join(root, '.tmp-old')
    new = File.join(root, '.tmp-new')
    [old, new].each { |d| Dir.mkdir(d) }
    File.utime(Time.now - 7200, Time.now - 7200, old)
    submit(me, preview(me)['id'])
    check 'only old temporary folders removed', !File.exist?(old) && File.exist?(new)

    puts '## missing folder'
    gone = File.join(root, 'absent')
    ENV['OBT_BUG_REPORT_DIR'] = gone
    preview(me)
    check 'preview says not set up', me.response.status == 503
    submit(me, B.new_id)
    check 'create refused, folder not created', me.response.status == 503 && !File.exist?(gone)
    ENV['OBT_BUG_REPORT_DIR'] = root

    puts '## rate limit'
    Rails.cache.clear
    codes = 6.times.map do
      me.post('/obt/bug_reports', params: { id: 'x', title: 't', saw: 's' })
      me.response.status
    end
    check 'sixth create in 10 minutes refused', codes.first(5).none?(429) && codes.last == 429, codes
    Rails.cache.clear

    puts '## GitHub'
    check 'no request without consent or token so far', STUB[:requests].empty?, STUB[:requests].map { |r| r.first(2) }
    local_no_token = preview(me)['id']
    submit(me, local_no_token, post: true)
    ENV['OBT_BUG_REPORT_TOKEN'] = 'stub-token-not-real'
    check 'preview: posting on with a token', preview(me)['posting'] == true
    no_consent = preview(me)['id']
    check 'no consent: local_only', submit(me, no_consent, post: false)['state'] == 'local_only'
    [no_consent, local_no_token].each do |lid|
      Rails.cache.clear
      me.post("/obt/bug_reports/#{lid}/retry")
      check 'local_only can never be posted', me.response.status == 422, me.response.status
      GH.send_report(File.join(root, lid))
    end
    check 'no request for local_only reports', STUB[:requests].empty?

    pid = preview(me, title: 'Posted one')
    sent = submit(me, pid['id'], post: true, title: 'Posted one', screenshots: [upload(PNG)])
    check 'consent + token: sent', sent['state'] == 'sent' && sent['issue_url'].end_with?('/issues/7'), sent
    verb, path, headers, body = STUB[:requests].last
    check 'one POST to the configured repository', STUB[:requests].size == 1 && verb == 'POST' && path == '/repos/example/stub/issues', [verb, path]
    check 'posted = previewed title and body, nothing else', JSON.parse(body) == { 'title' => pid['title'], 'body' => pid['body'] }, body
    check 'token only in the Authorization header', headers['authorization'] == 'Bearer stub-token-not-real' && !body.include?('stub-token')
    check 'report.md links the issue', File.read(File.join(root, pid['id'], 'report.md')).include?('/issues/7')
    submit(me, pid['id'], post: true)
    Rails.cache.clear
    me.post("/obt/bug_reports/#{pid['id']}/retry")
    check 'sent is never sent again', STUB[:requests].size == 1 && json(me)['state'] == 'sent', STUB[:requests].size

    STUB[:mode] = :down
    fid = preview(me)['id']
    failed = submit(me, fid, post: true)
    check 'GitHub error: saved, failed', failed['state'] == 'failed' && failed['error'] == 'GitHub answered HTTP 500' && File.exist?(File.join(root, fid, 'report.md')), failed
    STUB[:mode] = :redirect
    Rails.cache.clear
    me.post("/obt/bug_reports/#{fid}/retry")
    check 'redirect not followed', json(me)['error'] == 'GitHub answered HTTP 301', me.response.body
    STUB[:mode] = :slow
    started = Time.now
    slow = submit(me, preview(me)['id'], post: true)
    check 'slow GitHub: gives up after the read timeout', slow['state'] == 'failed' && Time.now - started < 4.8, [slow, Time.now - started]
    STUB[:mode] = :ok

    me.get('/obt/bug_reports/unsent', as: :json)
    check 'unsent: own failed reports only', json(me)['reports'].map { |r| r['id'] }.sort == [fid, slow['id']].sort, json(me)
    them.get('/obt/bug_reports/unsent', as: :json)
    check 'unsent: nothing for another user', json(them)['reports'] == []
    before = STUB[:requests].size
    them.post("/obt/bug_reports/#{fid}/retry")
    check 'retry: only the reporter', them.response.status == 404 && STUB[:requests].size == before, them.response.status
    me.post('/obt/bug_reports/BUG-20260101-000000-abcdef/retry')
    check 'retry: unknown id', me.response.status == 404

    File.open(File.join(root, fid, '.lock'), File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      Rails.cache.clear
      me.post("/obt/bug_reports/#{fid}/retry")
      check 'retry while another send holds the lock: conflict, nothing sent', me.response.status == 409 && STUB[:requests].size == before, me.response.status
    end

    STUB[:issues] = [{ number: 3, html_url: 'https://github.com/example/stub/pull/3', title: "[#{fid}] a pull request", pull_request: {} },
                     { number: 5, html_url: 'https://github.com/example/stub/issues/5', title: "[#{fid}] Buttons overlap" }]
    Rails.cache.clear
    me.post("/obt/bug_reports/#{fid}/retry")
    check 'retry adopts the issue a lost response left (skips pull requests)', json(me)['state'] == 'sent' && json(me)['issue_url'].end_with?('/issues/5'), me.response.body
    check 'adopting posts nothing', STUB[:requests].drop(before).map(&:first) == ['GET']
    STUB[:issues] = []
    before = STUB[:requests].size
    Rails.cache.clear
    me.post("/obt/bug_reports/#{slow['id']}/retry")
    check 'retry with no existing issue: GET then POST', STUB[:requests].drop(before).map(&:first) == %w(GET POST) && json(me)['state'] == 'sent', me.response.body

    ENV.delete('OBT_BUG_REPORT_TOKEN')
    Rails.cache.clear
    sid = B.new_id
    B.save(id: sid, reporter: admin, fields: B.fields('t', '', 's'), post: false, shots: [], recording: nil, meta: {})
    status = B.read_status(File.join(root, sid)).merge('state' => 'failed')
    B.write_status(File.join(root, sid), status)
    me.post("/obt/bug_reports/#{sid}/retry")
    check 'retry refused while posting is switched off', me.response.status == 422, me.response.status

    raise ActiveRecord::Rollback
  end
ensure
  ActionController::Base.allow_forgery_protection = forgery
  %w(OBT_BUG_REPORT_DIR OBT_BUG_REPORT_TOKEN OBT_BUG_REPORT_REPO).each { |k| ENV[k] = saved_env[k] }
  Warden.test_reset!
end

puts "\n#{RESULTS.count(true)} passed, #{RESULTS.count(false)} failed"
$stdout.flush
exit!(RESULTS.all? ? 0 : 1) # a plain exit would pass through the runner's reporter, without the context cleared above
