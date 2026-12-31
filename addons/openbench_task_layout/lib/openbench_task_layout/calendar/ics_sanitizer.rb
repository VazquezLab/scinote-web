# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module Calendar
    # Reduces a downloaded or uploaded calendar to what the page needs, before it is stored: VTIMEZONE and, per VEVENT, times,
    # recurrence, title and location. Descriptions, attendees, organizer, attachments and alarms are dropped. Private or
    # confidential events become "Busy". Output lines are unfolded.
    module IcsSanitizer
      class NotCalendar < StandardError; end

      EVENT_PROPS = %w(UID DTSTART DTEND DURATION SUMMARY LOCATION RRULE RDATE EXDATE RECURRENCE-ID STATUS CLASS SEQUENCE).freeze
      ZONE_PROPS = %w(TZID DTSTART TZOFFSETFROM TZOFFSETTO TZNAME RRULE RDATE).freeze
      PARAMS = %w(TZID VALUE RANGE).freeze
      MAX_EVENTS = 20_000
      MAX_BYTES = 10 * 1024 * 1024
      PARAM_VALUE = /(?:"[^"]*"|[^";:,]*)/
      LINE = /\A([A-Za-z0-9-]+)((?:;[A-Za-z0-9-]+=#{PARAM_VALUE}(?:,#{PARAM_VALUE})*)*):(.*)\z/

      module_function

      def call(body)
        raise NotCalendar, 'too large' if body.to_s.bytesize > MAX_BYTES

        lines = unfold(body)
        raise NotCalendar, 'no VCALENDAR' unless lines.first&.upcase == 'BEGIN:VCALENDAR' && lines.last&.upcase == 'END:VCALENDAR'

        zones = []
        events = []
        stack = []
        event = nil
        lines.each do |line|
          name, params, value = parse(line)
          next unless name

          if name == 'BEGIN'
            stack.push(value.strip.upcase)
            event = [] if stack == %w(VCALENDAR VEVENT)
            zones << "BEGIN:#{stack.last}" if zone?(stack)
          elsif name == 'END'
            raise NotCalendar, 'unbalanced' unless stack.last == value.strip.upcase

            zones << "END:#{stack.last}" if zone?(stack)
            if stack == %w(VCALENDAR VEVENT)
              events << event
              raise NotCalendar, 'too many events' if events.size > MAX_EVENTS

              event = nil
            end
            stack.pop
          elsif stack == %w(VCALENDAR VEVENT)
            event << [name, params, value] if EVENT_PROPS.include?(name)
          elsif zone?(stack) && ZONE_PROPS.include?(name)
            zones << "#{name}#{kept(params)}:#{value}"
          end
          # everything else, including whatever is nested inside an event (VALARM has its own SUMMARY), is dropped
        end
        raise NotCalendar, 'unbalanced' unless stack.empty?

        output(zones, events)
      end

      def unfold(body)
        text = body.to_s.dup.force_encoding(Encoding::UTF_8).scrub('?').delete_prefix("\uFEFF").delete("\0")
        text.gsub(/(?:\r\n|\n|\r)[ \t]/, '').split(/\r\n|\n|\r/).reject(&:empty?)
      end

      def parse(line)
        match = LINE.match(line)
        match && [match[1].upcase, match[2], match[3]]
      end

      def zone?(stack) = stack[0, 2] == %w(VCALENDAR VTIMEZONE) && (stack.size == 2 || (stack.size == 3 && %w(STANDARD DAYLIGHT).include?(stack[2])))

      def kept(params)
        params.scan(/;([A-Za-z0-9-]+)=(#{PARAM_VALUE}(?:,#{PARAM_VALUE})*)/o)
              .filter_map { |name, value| ";#{name.upcase}=#{value}" if PARAMS.include?(name.upcase) }.join
      end

      def output(zones, events)
        # CLASS may come after SUMMARY, and an override of a private series may lack it: decided per UID after reading all.
        uid = ->(event) { event.find { |name, _, _| name == 'UID' }&.last }
        hidden = events.select { |e| e.any? { |name, _, value| name == 'CLASS' && %w(PRIVATE CONFIDENTIAL).include?(value.strip.upcase) } }
        hidden_uids = hidden.filter_map(&uid).to_set
        hidden = Set.new.compare_by_identity.merge(hidden) # thousands of events: no array search per event
        out = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//SciNote add-on//sanitized feed//EN', *zones]
        events.each do |event|
          next unless event.any? { |name, _, _| name == 'DTSTART' }

          private_event = hidden.include?(event) || hidden_uids.include?(uid.call(event))
          out << 'BEGIN:VEVENT'
          event.each do |name, params, value|
            next if private_event && %w(SUMMARY LOCATION).include?(name)
            # a rule finer than a day could make the browser loop for a very long time
            next if name == 'RRULE' && value.match?(/FREQ=(SECONDLY|MINUTELY|HOURLY)/i)

            text = %w(SUMMARY LOCATION UID STATUS CLASS SEQUENCE).include?(name)
            out << "#{name}#{kept(params) unless text}:#{value}"
          end
          out << 'SUMMARY:Busy' if private_event
          out << 'END:VEVENT'
        end
        out << 'END:VCALENDAR'
        result = "#{out.join("\r\n")}\r\n"
        raise NotCalendar, 'too large' if result.bytesize > MAX_BYTES

        result
      end

      def unescape(value) = value.to_s.gsub(/\\([\\;,nN])/) { Regexp.last_match(1).casecmp?('n') ? "\n" : Regexp.last_match(1) }

      # [{title:, start: Date, end: Date (inclusive)}] of the single (not recurring) all-day events of a SANITIZED calendar.
      def all_day_events(ics)
        events = []
        current = nil
        ics.to_s.each_line(chomp: true) do |line|
          case line
          when 'BEGIN:VEVENT' then current = {}
          when 'END:VEVENT'
            events << current
            current = nil
          else
            name, params, value = current && parse(line)
            current[name] = [params, value] if name
          end
        end
        events.filter_map do |e|
          next if e['RRULE'] || e['RDATE'] || e['RECURRENCE-ID'] || e['STATUS']&.last.to_s.casecmp?('CANCELLED')

          first = date_value(e['DTSTART'])
          next unless first

          last = date_value(e['DTEND'])
          { title: unescape(e['SUMMARY']&.last), start: first, end: last && last > first ? last - 1 : first }
        end
      end

      def date_value(prop)
        value = prop&.last.to_s.strip
        Date.strptime(value, '%Y%m%d') if value.match?(/\A\d{8}\z/)
      rescue Date::Error
        nil
      end
    end
  end
end
