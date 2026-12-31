# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic data for calendar_browser_check.js (March 2027: the US clocks change on the 14th). Disposable copy only:
# KEEP=1 .trial/bin/guards.sh addons/openbench_task_layout/test/calendar_browser_fixtures.rb
load File.expand_path('inventory_helpers.rb', __dir__)
require 'fileutils'

CAL = OpenbenchTaskLayout::Calendar
ZONE = CAL.zone
zone_block = ['BEGIN:VTIMEZONE', 'TZID:Eastern Standard Time',
              'BEGIN:STANDARD', 'DTSTART:16011104T020000', 'RRULE:FREQ=YEARLY;BYDAY=1SU;BYMONTH=11', 'TZOFFSETFROM:-0400', 'TZOFFSETTO:-0500', 'END:STANDARD',
              'BEGIN:DAYLIGHT', 'DTSTART:16010311T020000', 'RRULE:FREQ=YEARLY;BYDAY=2SU;BYMONTH=3', 'TZOFFSETFROM:-0500', 'TZOFFSETTO:-0400', 'END:DAYLIGHT',
              'END:VTIMEZONE']
est = 'TZID="Eastern Standard Time"'
ev = ->(*lines) { ['BEGIN:VEVENT', *lines, 'END:VEVENT'] }
ics = ->(*parts) { "#{['BEGIN:VCALENDAR', 'VERSION:2.0', *parts.flatten, 'END:VCALENDAR'].join("\r\n")}\r\n" }
lab = ics.call(zone_block,
  ev.call('UID:w', "DTSTART;#{est}:20270303T100000", "DTEND;#{est}:20270303T110000", 'RRULE:FREQ=WEEKLY;COUNT=6', "EXDATE;#{est}:20270324T100000", 'SUMMARY:Synthetic meeting', 'LOCATION:Room 1'),
  ev.call('UID:w', "RECURRENCE-ID;#{est}:20270317T100000", "DTSTART;#{est}:20270318T140000", "DTEND;#{est}:20270318T150000", 'SUMMARY:Moved meeting'),
  ev.call('UID:w', "RECURRENCE-ID;#{est}:20270331T100000", "DTSTART;#{est}:20270331T100000", "DTEND;#{est}:20270331T110000", 'STATUS:CANCELLED', 'SUMMARY:Synthetic meeting'),
  ev.call('UID:r', "DTSTART;#{est}:20270305T090000", "DTEND;#{est}:20270305T093000", 'RRULE:FREQ=WEEKLY;COUNT=4', 'SUMMARY:Friday standup'),
  ev.call('UID:r', "RECURRENCE-ID;RANGE=THISANDFUTURE;#{est}:20270319T090000", "DTSTART;#{est}:20270319T150000", "DTEND;#{est}:20270319T153000", 'SUMMARY:Friday standup later'),
  ev.call('UID:c', 'DTSTART;VALUE=DATE:20270309', 'DTEND;VALUE=DATE:20270312', 'SUMMARY:Synthetic conference'),
  ev.call('UID:p', 'DTSTART:20270306T150000Z', 'DTEND:20270306T160000Z', 'SUMMARY:Hidden name', 'CLASS:PRIVATE'),
  ev.call('UID:x', 'DTSTART;VALUE=DATE:20270302', 'SUMMARY:<img src=x onerror="window.__xss=1">'))
terms = ics.call(ev.call('UID:1', 'DTSTART;VALUE=DATE:20270315', 'DTEND;VALUE=DATE:20270320', 'SUMMARY:Spring Break - No Classes'),
                 ev.call('UID:2', 'DTSTART;VALUE=DATE:20270322', 'SUMMARY:Registration deadline'))
[['Synthetic lab', '#0e7490', nil, nil, lab], ['Synthetic term', '#9d174d', 'no classes|classes begin', 'no classes', terms]].each do |name, color, title, holiday, text|
  OpenbenchTaskLayout::CalendarFeed.create!(team: TEAM, name: name, color: color, title_filter: title, holiday_filter: holiday,
                                            ics_text: CAL::IcsSanitizer.call(text), last_success_at: Time.current)
end
tsk = task
tsk.update!(name: 'Synthetic harvest', due_date: ZONE.local(2027, 3, 12, 17))
inv = inventory
row = item(inv, nil, name: 'Synthetic scope')
CalendarEvent.create!(name: 'Imaging slot', subject: row, team: TEAM, created_by: U, event_type: :equipment_booking, frequency: 'WEEKLY',
                      start_datetime: ZONE.local(2027, 2, 1, 9), end_datetime: ZONE.local(2027, 2, 1, 10))
member = member('Calendar viewer', exact: false)
FileUtils.mkdir_p('tmp')
File.write('tmp/obt-calendar.json', { email: U.email, password: PASSWORD, member: member.email }.to_json)
puts 'calendar fixtures ready'
