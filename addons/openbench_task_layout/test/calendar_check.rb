# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The lab calendar (lib/openbench_task_layout/calendar.rb): US holidays, the feed sanitizer, safe downloads, what each user sees,
# lab-zone day boundaries, recurring bookings, days and feed management by role, the feed URL's secrecy, the .ics download.
# Synthetic data only; no request leaves the machine (feed URLs use feed.invalid). Run only through .trial/bin/guards.sh with
# OBT_CALENDAR_HOSTS=feed.invalid and OBT_CALENDAR_KEY set for the app, the worker and this script.
load File.expand_path('inventory_helpers.rb', __dir__)

CAL = OpenbenchTaskLayout::Calendar
SF = OpenbenchTaskLayout::SafeFetch
DAY = OpenbenchTaskLayout::CalendarDay
FEED = OpenbenchTaskLayout::CalendarFeed
ZONE = CAL.zone

def fixture(*events) = (['BEGIN:VCALENDAR', 'VERSION:2.0', *events, 'END:VCALENDAR'].join("\r\n") + "\r\n")
def vevent(*lines) = ['BEGIN:VEVENT', *lines, 'END:VEVENT']

section '1. US federal holidays' do
  days = CAL::Holidays.between(Date.new(2027, 1, 1), Date.new(2027, 12, 31)).to_h
  expected = %w(2027-01-01 2027-01-18 2027-02-15 2027-05-31 2027-06-18 2027-07-05 2027-09-06 2027-10-11 2027-11-11 2027-11-25 2027-12-24 2027-12-31)
  check '2027, with observed days (Jun 18, Jul 5, Dec 24, Dec 31 for New Year 2028)', days.keys.map(&:iso8601) == expected, days.keys.map(&:iso8601)
  check 'observed days say so', days[Date.new(2027, 7, 5)] == 'Independence Day (observed)' && days[Date.new(2027, 11, 25)] == 'Thanksgiving Day'
end

section '2. Sanitizer' do
  out = CAL::IcsSanitizer.call(fixture(
    'BEGIN:VTIMEZONE', 'TZID:Eastern Standard Time', 'X-JUNK:no', 'BEGIN:STANDARD', 'DTSTART:16011104T020000', 'TZOFFSETFROM:-0400', 'TZOFFSETTO:-0500', 'END:STANDARD', 'END:VTIMEZONE',
    *vevent('UID:a', 'DTSTART;TZID="Eastern Standard Time":20270105T100000', 'SUMMARY;LANGUAGE=en-us;ALTREP="data:x":Lab meet', ' ing', 'DESCRIPTION:secret agenda',
            'X-ALT-DESC;FMTTYPE=text/html:<b>x</b>', 'ATTENDEE;CN=Someone:mailto:someone@example.org', 'ORGANIZER:mailto:boss@example.org', 'ATTACH:https://example.org/a',
            'BEGIN:VALARM', 'SUMMARY:alarm title', 'DURATION:-PT15M', 'END:VALARM'),
    *vevent('UID:p', 'DTSTART:20270106T100000Z', 'SUMMARY:Very private', 'LOCATION:Somewhere', 'CLASS:PRIVATE', 'RRULE:FREQ=WEEKLY'),
    *vevent('UID:p', 'RECURRENCE-ID:20270113T100000Z', 'DTSTART:20270114T100000Z', 'SUMMARY:Moved private'),
    *vevent('UID:s', 'DTSTART:20270106T100000Z', 'RRULE:FREQ=SECONDLY', 'SUMMARY:Fast'),
    'BEGIN:VTODO', 'SUMMARY:todo', 'END:VTODO'))
  check 'folded lines joined, parameters of titles dropped', out.include?("\r\nSUMMARY:Lab meeting\r\n"), out
  check 'TZID and the VTIMEZONE kept', out.include?('DTSTART;TZID="Eastern Standard Time":20270105T100000') && out.include?('BEGIN:STANDARD') && !out.include?('X-JUNK')
  check 'descriptions, people, attachments, alarms and other components dropped',
        %w(secret X-ALT ATTENDEE ORGANIZER ATTACH VALARM alarm DURATION VTODO todo).none? { |w| out.include?(w) }, out
  check 'CLASS after SUMMARY: Busy, no location; the override of that series too',
        out.scan('SUMMARY:Busy').size == 2 && !out.include?('private') && !out.include?('Somewhere'), out
  check 'a rule finer than a day is dropped', !out.include?('SECONDLY')
  ['<html>login</html>', '', "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\n", "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nEND:VCALENDAR\r\n"].each do |body|
    refused = begin
      CAL::IcsSanitizer.call(body)
      false
    rescue CAL::IcsSanitizer::NotCalendar
      true
    end
    check "not a calendar (or cut off): refused #{body[0, 20].inspect}", refused
  end
  days = CAL::IcsSanitizer.all_day_events(CAL::IcsSanitizer.call(fixture(
    *vevent('UID:1', 'DTSTART;VALUE=DATE:20270315', 'DTEND;VALUE=DATE:20270320', 'SUMMARY:Spring Break - No Classes'),
    *vevent('UID:2', 'DTSTART;VALUE=DATE:20270101', 'RRULE:FREQ=YEARLY', 'SUMMARY:recurring'),
    *vevent('UID:3', 'DTSTART:20270101T100000Z', 'SUMMARY:timed'))))
  check 'all-day single events, exclusive end made inclusive', days == [{ title: 'Spring Break - No Classes', start: Date.new(2027, 3, 15), end: Date.new(2027, 3, 19) }], days
  check 'filters are plain substrings, any case', CAL.matches?('no classes|(holiday', 'Labor Day - NO CLASSES') && !CAL.matches?('.*', 'anything') && !CAL.matches?('', 'x')
end

section '3. Safe downloads' do
  refusal = lambda do |&block|
    block.call
    nil
  rescue SF::Refused => e
    e.message
  end
  get = ->(url, max = 100, hosts = %w(ok.example private.example)) { refusal.call { SF.get(url, hosts: hosts, max_bytes: max) } }
  check 'private addresses are not public', %w(127.0.0.1 10.1.2.3 100.73.224.36 192.168.1.1 169.254.169.254 ::1 fd00::1 ::ffff:8.8.8.8).none? { |a| SF.public_ip?(a) } && SF.public_ip?('93.184.216.34')
  check 'http, other port, userinfo, other host', [get.call('http://ok.example/a'), get.call('https://ok.example:8443/a'), get.call('https://u:p@ok.example/a'),
                                                 get.call('https://evil.example/a')] == ['not https', 'port', 'userinfo', 'host not allowed']
  real = Addrinfo.method(:getaddrinfo)
  Addrinfo.define_singleton_method(:getaddrinfo) { |host, *| [Addrinfo.tcp(host == 'private.example' ? '10.0.0.5' : '93.184.216.34', 443)] }
  connect = SF.method(:connection)
  script = []
  asked = []
  SF.define_singleton_method(:connection) do |host, _address, **|
    code, headers, chunks = script.shift
    response = Object.new
    response.define_singleton_method(:code) { code.to_s }
    response.define_singleton_method(:[]) { |k| headers[k] }
    response.define_singleton_method(:read_body) { |&b| chunks.each(&b) }
    conn = Object.new
    conn.define_singleton_method(:request) { |req, &b| asked << [host, req['If-None-Match']]; b.call(response) }
    http = Object.new
    http.define_singleton_method(:start) { |&b| b.call(conn) }
    http
  end
  begin
    check 'a host that resolves to a private address', get.call('https://private.example/a') == 'non-public address'
    script.replace([[302, { 'location' => 'https://private.example/x' }, []]])
    check 'redirect to a private address', get.call('https://ok.example/a') == 'non-public address'
    script.replace([[302, { 'location' => 'https://evil.example/x' }, []]])
    check 'redirect to another host', get.call('https://ok.example/a') == 'host not allowed'
    script.replace([[301, { 'location' => 'http://ok.example/x' }, []]])
    check 'redirect to http', get.call('https://ok.example/a') == 'not https'
    script.replace(Array.new(5) { [302, { 'location' => '/again' }, []] })
    check 'no more than 3 redirects', get.call('https://ok.example/a') == 'too many redirects'
    script.replace([[200, {}, %w(aaaaaa bbbbbb)]])
    check 'oversize body', get.call('https://ok.example/a', 10) == 'too large'
    script.replace([[302, { 'location' => '/b' }, []], [200, { 'etag' => 'E1' }, %w(ab cd)]])
    result = SF.get('https://ok.example/a', hosts: %w(ok.example), max_bytes: 10)
    check 'a relative redirect followed, body and ETag returned', result.status == 200 && result.body == 'abcd' && result.etag == 'E1'

    feed = FEED.create!(team: TEAM, name: 'cond', color: '#000000', url_ciphertext: CAL::Feeds.encrypt('https://feed.invalid/c.ics'))
    script.replace([[200, { 'etag' => 'E2' }, [fixture(*vevent('UID:c', 'DTSTART:20270101T100000Z', 'SUMMARY:kept'))]]])
    CAL::Feeds.refresh!(feed)
    check 'refresh stores the sanitized copy', feed.reload.ics_text.include?('SUMMARY:kept') && feed.etag == 'E2' && !feed.stale?
    asked.clear
    script.replace([[304, {}, []]])
    CAL::Feeds.refresh!(feed)
    check '304: asked with the ETag, copy kept', asked.first&.last == 'E2' && feed.reload.ics_text.include?('SUMMARY:kept') && !feed.stale?
    script.replace([[200, {}, ['<html>sign in</html>']]])
    CAL::Feeds.refresh!(feed)
    check 'not a calendar: previous copy kept, marked stale', feed.reload.ics_text.include?('SUMMARY:kept') && feed.last_error_class.end_with?('NotCalendar'), feed.last_error_class
    feed.destroy!
  ensure
    Addrinfo.define_singleton_method(:getaddrinfo, real)
    SF.define_singleton_method(:connection, connect)
  end
end

# ---- what a member sees --------------------------------------------------------------------------------------------------------------
M = member('Calendar member')
MEMBER = Client.new.sign_in(M.email, PASSWORD)
M.update!(settings: M.settings.merge('time_zone' => 'UTC'))
def events(client, from, to) = json(client.call(:get, "/obt/calendar/events?from=#{from}&to=#{to}"))['items'] || []
def titles(client, from, to) = events(client, from, to).map { |i| i['title'] }

section '4. Tasks, experiments, permissions, archived parents, lab time zone' do
  shared = project
  shared.team_assignments.find_or_create_by!(team: TEAM) { |a| a.user_role = UserRole.find_predefined_normal_user_role; a.assigned_by = U; a.assigned = :manually }
  exp = experiment(shared)
  exp.update!(start_date: Date.new(2027, 3, 2), due_date: Date.new(2027, 3, 30))
  seen = task(exp)
  # 23:30 on March 9 in the lab zone is already March 10 in UTC
  seen.update!(due_date: ZONE.local(2027, 3, 9, 23, 30), started_on: ZONE.local(2027, 3, 8, 0, 15))
  hidden = task(experiment(project)) # a project the member cannot read
  hidden.update!(due_date: ZONE.local(2027, 3, 9, 12))
  gone = task(exp)
  gone.update!(due_date: ZONE.local(2027, 3, 9, 12))
  gone.update_columns(archived: true, archived_on: Time.current)
  old_exp = experiment(shared)
  old_exp.update!(due_date: Date.new(2027, 3, 12))
  inside = task(old_exp)
  inside.update!(due_date: ZONE.local(2027, 3, 12, 12))
  old_exp.update_columns(archived: true, archived_on: Time.current)
  # access to what is inside a shared project is handed down by a background job
  check 'the member can read the shared tasks', wait_for { MyModule.readable_by_user(M, TEAM).where(id: [seen.id, gone.id, inside.id]).count == 3 }
  items = events(MEMBER, '2027-02-28', '2027-04-03')
  mine = items.find { |i| i['uid'] == "obt-task-#{seen.id}-due" }
  check 'the due date is the lab zone day (profile is UTC)', mine && mine['start'] == '2027-03-09' && mine['all_day'], mine
  check 'start date and the experiment dates', items.any? { |i| i['uid'] == "obt-task-#{seen.id}-start" && i['start'] == '2027-03-08' } &&
        items.count { |i| i['uid'].start_with?("obt-experiment-#{exp.id}-") } == 2, items.map { |i| i['uid'] }
  check 'not the unreadable task, the archived task, or what sits in an archived experiment',
        items.none? { |i| [hidden.id, gone.id, inside.id].any? { |id| i['uid'].start_with?("obt-task-#{id}-") } || i['uid'].start_with?("obt-experiment-#{old_exp.id}-") }
  check 'the admin does see the other task', events(WEB, '2027-03-01', '2027-03-31').any? { |i| i['uid'] == "obt-task-#{hidden.id}-due" }
  check 'federal holidays are items', events(MEMBER, '2027-07-01', '2027-07-31').any? { |i| i['kind'] == 'federal' && i['start'] == '2027-07-05' }
  check 'a range over 62 days, or nonsense, is refused', MEMBER.call(:get, '/obt/calendar/events?from=2027-01-01&to=2027-06-01').code == '400' &&
        MEMBER.call(:get, '/obt/calendar/events?from=x&to=y').code == '400' && MEMBER.call(:get, '/obt/calendar/holidays').code == '400'
  seen.user_my_modules.create!(user: M, assigned_by: U)
  body = MEMBER.call(:get, '/obt/calendar/download?scope=mine').body.force_encoding('UTF-8')
  check 'download "mine": my task and its experiment, nothing unreadable', body.include?("UID:obt-task-#{seen.id}-due@") &&
        body.include?("UID:obt-experiment-#{exp.id}-start@") && !body.include?("obt-task-#{hidden.id}-"), body[0, 600]
  all = MEMBER.call(:get, '/obt/calendar/download?scope=team').body
  check 'download "team": what I can read only', all.include?("obt-task-#{seen.id}-due") && !all.include?("obt-task-#{hidden.id}-") && !all.include?("obt-task-#{gone.id}-")
end

section '5. Equipment bookings' do
  readable = inventory
  secret = inventory
  secret.repo.team_assignments.destroy_all
  book = lambda do |row, name, **attrs|
    CalendarEvent.create!({ name: name, subject: row, team: TEAM, created_by: U, event_type: :equipment_booking }.merge(attrs))
  end
  at = ->(d, h) { ZONE.local(d.year, d.month, d.day, h) }
  row = item(readable, nil)
  weekly = book.call(row, 'weekly', start_datetime: at.call(Date.new(2027, 3, 3), 10), end_datetime: at.call(Date.new(2027, 3, 3), 11), frequency: 'WEEKLY')
  ended = book.call(row, 'ended', start_datetime: at.call(Date.new(2027, 1, 5), 10), end_datetime: at.call(Date.new(2027, 1, 5), 11), frequency: 'CUSTOM',
                                  interval: 1, interval_unit: 'WEEKLY', repeat_until: at.call(Date.new(2027, 2, 1), 10))
  once = book.call(row, 'all day', start_date: Date.new(2027, 6, 7), end_date: Date.new(2027, 6, 8), frequency: 'ONCE')
  unseen = book.call(item(secret, nil), 'unseen', start_datetime: at.call(Date.new(2027, 6, 8), 10), end_datetime: at.call(Date.new(2027, 6, 8), 11))
  june = events(MEMBER, '2027-05-30', '2027-07-03')
  series = june.find { |i| i['uid'] == "obt-booking-#{weekly.id}" }
  check 'a series that began before the window is there, with the lab wall-clock time and its rule',
        series && series['start'] == '2027-03-03T10:00:00' && series['rrule'] == 'FREQ=WEEKLY', series || june.map { |i| i['uid'] }
  check 'a series that ended before the window is not', june.none? { |i| i['uid'] == "obt-booking-#{ended.id}" }
  day = june.find { |i| i['uid'] == "obt-booking-#{once.id}" }
  check 'all-day booking, inclusive end', day && day['start'] == '2027-06-07' && day['end'] == '2027-06-08', day
  check 'bookings of an inventory I cannot read are absent', june.none? { |i| i['uid'] == "obt-booking-#{unseen.id}" }
  check '...and present for someone who can', events(WEB, '2027-05-30', '2027-07-03').any? { |i| i['uid'] == "obt-booking-#{unseen.id}" }
  ics = MEMBER.call(:get, '/obt/calendar/download?scope=team').body
  check '.ics: recurring booking in the lab zone with VTIMEZONE and RRULE', ics.include?("DTSTART;TZID=#{ZONE.tzinfo.name}:20270303T100000") &&
        ics.include?('BEGIN:VTIMEZONE') && ics.include?('BEGIN:DAYLIGHT') && ics.include?('RRULE:FREQ=WEEKLY'), ics[0, 900]
  check '.ics: all-day booking with an exclusive end', ics.include?("DTSTART;VALUE=DATE:20270607\r\nDTEND;VALUE=DATE:20270609")
  far = book.call(row, 'far', start_datetime: at.call(Date.new(2045, 3, 3), 10), end_datetime: at.call(Date.new(2045, 3, 3), 11), frequency: 'WEEKLY')
  res = MEMBER.call(:get, '/obt/calendar/download?scope=team')
  check '.ics with a recurring booking decades ahead', res.code == '200' && res.body.include?("obt-booking-#{far.id}@"), res.code
  far.destroy!
  row.update_columns(archived: true, archived_on: Time.current)
  check 'bookings of an archived item are absent', events(MEMBER, '2027-05-30', '2027-07-03').none? { |i| i['uid'] == "obt-booking-#{once.id}" }
  text = CAL::IcsWriter.call([{ uid: 'x', kind: 'task', title: "a;b,c\\d\ne #{'é' * 80}", all_day: true, start: Date.new(2027, 1, 1), end: Date.new(2027, 1, 1) }])
  check '.ics writer: escaping and 75-octet folding of whole characters', text.include?('SUMMARY:a\;b\,c\\\\d\ne ') &&
        text.split("\r\n").all? { |l| l.bytesize <= 75 && l.dup.force_encoding('UTF-8').valid_encoding? } && text.gsub("\r\n ", '').include?('é' * 80), text
end

section '6. Lab days by role' do
  create = ->(client, kind, title) { client.call(:post, '/obt/calendar/days', { 'day[title]' => title, 'day[kind]' => kind, 'day[start_date]' => '2027-04-05', 'day[end_date]' => '' }, form: true) }
  redirected = create.call(MEMBER, 'field_trip', 'QA trip')
  check 'saving redirects back to the page', redirected.code == '303' && redirected['location'].end_with?('/obt/calendar#obt-days'), redirected.code
  trip = DAY.find_by(title: 'QA trip')
  check 'a member adds a field trip (one day when no end)', trip && trip.end_date == trip.start_date && trip.team_id == TEAM.id
  check 'a member may not add a closure', create.call(MEMBER, 'closure', 'QA closure').code == '403' && !DAY.exists?(title: 'QA closure')
  create.call(WEB, 'closure', 'QA winter closure')
  closure = DAY.find_by(title: 'QA winter closure')
  check 'a team admin may', closure.present?
  check 'a member may not edit, retype or delete it',
        MEMBER.call(:patch, "/obt/calendar/days/#{closure.id}", { day: { title: 'x', kind: 'lab', start_date: '2027-04-05' } }).code == '403' &&
        MEMBER.call(:delete, "/obt/calendar/days/#{closure.id}").code == '403' &&
        MEMBER.call(:patch, "/obt/calendar/days/#{trip.id}", { day: { title: 'QA trip', kind: 'closure', start_date: '2027-04-05' } }).code == '403' &&
        closure.reload.title == 'QA winter closure' && trip.reload.kind == 'field_trip'
  MEMBER.call(:patch, "/obt/calendar/days/#{trip.id}", { day: { title: 'QA trip 2', kind: 'conference', start_date: '2027-04-06', end_date: '2027-04-07' } })
  check 'a member edits a conference', trip.reload.title == 'QA trip 2' && trip.end_date == Date.new(2027, 4, 7)
  MEMBER.call(:patch, "/obt/calendar/days/#{trip.id}", { day: { title: 'QA trip 2', kind: 'conference', start_date: '2027-04-06', end_date: '2027-04-01' } })
  check 'an end before the start is refused', trip.reload.end_date == Date.new(2027, 4, 7)
  check 'a missing day is a 404 page, not a crash', MEMBER.call(:delete, '/obt/calendar/days/999999999', form: true).code == '404' &&
        WEB.call(:delete, '/obt/calendar/feeds/999999999', form: true).code == '404'
  forged = Client.new.sign_in(M.email, PASSWORD)
  forged.instance_variable_set(:@token, 'wrong')
  res = forged.call(:post, '/obt/calendar/days', { 'day[title]' => 'forged', 'day[kind]' => 'lab', 'day[start_date]' => '2027-04-05' }, form: true)
  check 'a wrong CSRF token is refused without a crash', res.code.to_i < 500 && !DAY.exists?(title: 'forged'), res.code
  other = Team.create!(name: uniq('Other team')[0, 50], created_by: U)
  foreign = DAY.create!(team: other, title: 'foreign', kind: 'lab', start_date: '2027-04-05', end_date: '2027-04-05', created_by_id: U.id)
  check "another team's day is neither listed nor reachable", MEMBER.call(:delete, "/obt/calendar/days/#{foreign.id}").code == '404' && !titles(WEB, '2027-04-01', '2027-04-30').include?('foreign')
  holidays = json(MEMBER.call(:get, '/obt/calendar/holidays?from=2027-04-01&to=2027-04-30'))
  check 'the holidays endpoint: closures, not lab days', holidays.any? { |h| h['label'] == 'QA winter closure' && h['kind'] == 'closure' } && holidays.none? { |h| h['label'] == 'QA trip 2' }, holidays
  MEMBER.call(:delete, "/obt/calendar/days/#{trip.id}")
  check 'a member deletes a lab day', !DAY.exists?(trip.id)
end

section '7. Feeds: admins only, the URL never comes out' do
  canary = "CANARY#{SecureRandom.hex(8)}"
  url = "webcal://feed.invalid/owa/calendar/#{canary}/calendar.ics"
  fields = { 'feed[name]' => 'QA lab feed', 'feed[color]' => '#123456', 'feed[title_filter]' => '', 'feed[holiday_filter]' => 'holiday' }
  res = MEMBER.call(:post, '/obt/calendar/feeds', fields.merge('ics_url' => url), form: true)
  check 'a member may not add a feed', res.code == '403' && !FEED.exists?(name: 'QA lab feed')
  WEB.call(:post, '/obt/calendar/feeds', fields.merge('ics_url' => "https://evil.example/#{canary}"), form: true)
  check 'a host outside the allowlist is refused', !FEED.exists?(name: 'QA lab feed')
  added = WEB.call(:post, '/obt/calendar/feeds', fields.merge('ics_url' => url), form: true)
  check 'adding redirects back to the page', added.code == '303', added.code
  feed = FEED.find_by(name: 'QA lab feed')
  check 'an admin adds it; stored encrypted, webcal read as https', feed && !feed.url_ciphertext.include?(canary) && feed.url_host == 'feed.invalid' &&
        CAL::Feeds.decrypt(feed.url_ciphertext) == url.sub('webcal', 'https'), feed&.url_host
  check 'the refresh job ran and recorded the error class only', wait_for { feed.reload.last_error_class.present? } &&
        feed.last_error_class.match?(/\A[A-Za-z:]+\z/), feed.last_error_class
  jobs = ActiveRecord::Base.lease_connection.select_rows('SELECT handler, last_error FROM delayed_jobs').flatten.compact.join
  check 'no job row holds the URL, no failed refresh job is kept', !jobs.include?(canary) && !jobs.include?('CalendarFeedRefreshJob'), jobs[0, 300]
  %w(/obt/calendar /obt/calendar/feed_data /obt/calendar/events?from=2027-01-01&to=2027-01-31).each do |path|
    check "not in #{path}", !WEB.call(:get, path, form: !path.include?('?') && path == '/obt/calendar').body.include?(canary)
  end
  logs = Dir['.trial/logs/guards-{web,worker}.log'].map { |f| File.read(f, encoding: 'UTF-8').scrub }.join
  check 'not in the web or worker log (the request was logged)', logs.include?('CalendarFeedsController') && !logs.include?(canary)
  member_tries = [MEMBER.call(:patch, "/obt/calendar/feeds/#{feed.id}", { feed: { name: 'x' } }), MEMBER.call(:delete, "/obt/calendar/feeds/#{feed.id}"),
                  MEMBER.call(:post, "/obt/calendar/feeds/#{feed.id}/refresh", {})]
  check 'a member may not edit, delete or refresh it', member_tries.map(&:code) == %w(403 403 403) && feed.reload.name == 'QA lab feed', member_tries.map(&:code)

  ics = fixture(*vevent('UID:h', 'DTSTART;VALUE=DATE:20270401', 'DTEND;VALUE=DATE:20270402', 'SUMMARY:QA feed holiday', 'DESCRIPTION:drop me'))
  upload = lambda do |client, path, text, extra = {}|
    token = client.instance_variable_get(:@token)
    uri = URI.join(BASE.to_s, path)
    req = Net::HTTP::Post.new(uri)
    req['Cookie'] = client.instance_variable_get(:@cookies).map { |k, v| "#{k}=#{v}" }.join('; ')
    req['X-CSRF-Token'] = token
    req.set_form(extra.to_a + [['ics_file', StringIO.new(text), { filename: 'a.ics', content_type: 'text/calendar' }]], 'multipart/form-data')
    Net::HTTP.start(uri.host, uri.port) { |h| h.request(req) }
  end
  upload.call(WEB, '/obt/calendar/feeds', ics, fields.merge('feed[name]' => 'QA file'))
  file = FEED.find_by(name: 'QA file')
  check 'an uploaded file is sanitized and stored', file && !file.url? && file.ics_text.include?('QA feed holiday') && !file.ics_text.include?('drop me')
  upload.call(WEB, "/obt/calendar/feeds/#{file.id}/file", '<html></html>')
  check 'a bad replacement keeps the previous copy', file.reload.ics_text.include?('QA feed holiday')
  check 'an upload over the limit is refused (413)', upload.call(WEB, "/obt/calendar/feeds/#{file.id}/file", 'a' * (11 * 1024 * 1024)).code == '413'
  data = json(MEMBER.call(:get, '/obt/calendar/feed_data'))['feeds']
  check 'members get the calendar text and stale state', data.any? { |f| f['name'] == 'QA file' && f['ics'].include?('QA feed holiday') } &&
        data.find { |f| f['name'] == 'QA lab feed' }['stale_since'].present?, data.map { |f| f.except('ics') }
  holidays = json(MEMBER.call(:get, '/obt/calendar/holidays?from=2027-04-01&to=2027-04-02'))
  check 'a feed day matching the holiday filter is a holiday', holidays.map { |h| h['label'] } == ['QA feed holiday'], holidays
  page = MEMBER.call(:get, '/obt/calendar', form: true)
  check 'the member page: no feed forms, menu entry present', page.code == '200' && !page.body.include?('ics_url') && page.body.include?('href="/obt/calendar"'), page.code
  check 'deleting redirects', WEB.call(:delete, "/obt/calendar/feeds/#{feed.id}").code == '303'
  check 'an admin deletes a feed with its stored copy', !FEED.exists?(feed.id)
end

finish!
