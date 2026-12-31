# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module Calendar
    # The downloaded .ics snapshot (RFC 5545). Single timed events in UTC; recurring timed bookings in the lab zone (with its
    # VTIMEZONE), so they keep their wall-clock time across daylight saving changes, as on the calendar page.
    module IcsWriter
      module_function

      def call(items, now: Time.now.utc)
        lines = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//SciNote add-on//lab calendar//EN', 'CALSCALE:GREGORIAN']
        zoned = items.select { |i| i[:rrule] && !i[:all_day] }
        if zoned.any?
          # a booking may lie far in the past or the future (a typed year): the zone's years cover both, within reason
          from, to = zoned.map { |i| i[:start] }.push(now).minmax.map(&:year)
          lines.concat(vtimezone(Calendar.zone, from, [to + 5, from + 100].min))
        end
        items.each { |item| lines.concat(event(item, now)) }
        lines << 'END:VCALENDAR'
        "#{lines.map { |l| fold(l) }.join("\r\n")}\r\n"
      end

      def event(item, now)
        lines = ['BEGIN:VEVENT', "UID:#{item[:uid]}@scinote-obt", "DTSTAMP:#{utc(now)}"]
        if item[:all_day]
          lines << "DTSTART;VALUE=DATE:#{day(item[:start])}" << "DTEND;VALUE=DATE:#{day(item[:end] + 1)}"
        elsif item[:rrule]
          zone = Calendar.zone
          lines << "DTSTART;TZID=#{zone.tzinfo.name}:#{local(item[:start].in_time_zone(zone))}"
          lines << "DTEND;TZID=#{zone.tzinfo.name}:#{local(item[:end].in_time_zone(zone))}"
        else
          lines << "DTSTART:#{utc(item[:start])}" << "DTEND:#{utc(item[:end])}"
        end
        lines << "RRULE:#{rrule(item)}" if item[:rrule]
        lines << "SUMMARY:#{escape(item[:title])}" << 'END:VEVENT'
      end

      # UNTIL has the form of DTSTART: a date for all-day events, UTC otherwise.
      def rrule(item)
        rule = item[:rrule]
        parts = ["FREQ=#{rule[:freq]}"]
        parts << "INTERVAL=#{rule[:interval]}" if rule[:interval]
        parts << "COUNT=#{rule[:count]}" if rule[:count]
        parts << "UNTIL=#{item[:all_day] ? day(rule[:until].in_time_zone(Calendar.zone).to_date) : utc(rule[:until])}" if rule[:until]
        parts.join(';')
      end

      # One STANDARD / DAYLIGHT block per real transition of the zone in the years needed.
      def vtimezone(zone, from_year, to_year)
        tz = zone.tzinfo
        first = tz.period_for_utc(Time.utc(from_year - 1, 1, 1)).offset.utc_total_offset
        blocks = [block('STANDARD', Time.utc(from_year - 1, 1, 1), first, first)]
        tz.transitions_up_to(Time.utc(to_year + 1, 1, 1), Time.utc(from_year - 1, 1, 1)).each do |t|
          before = t.previous_offset.utc_total_offset
          blocks << block(t.offset.dst? ? 'DAYLIGHT' : 'STANDARD', t.at.to_time.utc + before, before, t.offset.utc_total_offset)
        end
        ['BEGIN:VTIMEZONE', "TZID:#{tz.name}", *blocks.flatten, 'END:VTIMEZONE']
      end

      def block(kind, start, from, to)
        ["BEGIN:#{kind}", "DTSTART:#{local(start)}", "TZOFFSETFROM:#{offset(from)}", "TZOFFSETTO:#{offset(to)}", "END:#{kind}"]
      end

      def offset(seconds)
        hours, minutes = (seconds.abs / 60).divmod(60)
        format('%s%02d%02d', seconds.negative? ? '-' : '+', hours, minutes)
      end

      def day(date) = date.strftime('%Y%m%d')

      def local(time) = time.strftime('%Y%m%dT%H%M%S')

      def utc(time) = time.utc.strftime('%Y%m%dT%H%M%SZ')

      def escape(text)
        text.to_s.gsub('\\') { '\\\\' }.gsub(';', '\;').gsub(',', '\,').gsub(/\r\n|\r|\n/, '\n').gsub(/[\x00-\x08\x0B-\x1F\x7F]/, '')
      end

      # at most 75 octets per line, continuation lines start with a space, characters are never split
      def fold(line)
        return line if line.bytesize <= 75

        parts = ['']
        line.each_char do |char|
          limit = parts.size == 1 ? 75 : 74
          parts << '' if parts.last.bytesize + char.bytesize > limit
          parts[-1] += char
        end
        parts.join("\r\n ")
      end
    end
  end
end
