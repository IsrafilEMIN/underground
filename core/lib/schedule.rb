require 'date'
require 'time'
require_relative 'files'

module UG
  module Schedule
    MAX_LIMIT = 7 * 24 * 60 * 60
    CRASH_LIMIT = 3
    CRASH_BACKOFF = [5, 10].freeze
    RAPID_EXIT_SECONDS = 10
    CRASH_MESSAGE = 'crash loop: restarts stopped'.freeze
    CRASH_ACTION = 'stop restarting, inspect the crash cause and repair before retrying'.freeze
    CRASH_FIELDS = %w[crash_loop unready cause restart_after rapid_exits failures].freeze

    module_function

    def parse_when(value, where)
      unless value.is_a?(String) && Services::PRINTABLE_RE =~ value
        Services.invalid!("#{where}: when must be always, every <N>s, at HH:MM or on call")
      end
      return { 'kind' => 'always', 'interval' => nil, 'calendar' => nil } if value == 'always'
      return { 'kind' => 'on_call', 'interval' => nil, 'calendar' => nil } if value == 'on call'
      if (m = /\Aevery ([1-9][0-9]{0,5})s\z/.match(value))
        n = m[1].to_i
        Services.invalid!("#{where}: every must be between 1 and 86400 seconds") unless n.between?(1, 86_400)
        return { 'kind' => 'every', 'interval' => n, 'calendar' => nil }
      end
      if (m = /\Aat ([01][0-9]|2[0-3]):([0-5][0-9])\z/.match(value))
        return { 'kind' => 'at', 'interval' => nil, 'calendar' => [m[1].to_i, m[2].to_i] }
      end
      Services.invalid!("#{where}: when must be always, every <N>s, at HH:MM or on call")
    end

    def parse_limit(value, where)
      Services.invalid!("#{where}: limit must be none or a time such as 30m") unless value.is_a?(String)
      return nil if value == 'none'
      match = /\A([1-9][0-9]{0,5})([smh])\z/.match(value)
      Services.invalid!("#{where}: limit must be none or a time such as 30m") unless match
      seconds = match[1].to_i * { 's' => 1, 'm' => 60, 'h' => 3600 }[match[2]]
      Services.invalid!("#{where}: limit is too large") if seconds > MAX_LIMIT
      seconds
    end

    def parse_iso_time(value)
      return nil unless value.is_a?(String) && !value.empty?
      Time.iso8601(value).utc
    rescue StandardError
      nil
    end

    def clear_fields!(doc)
      changed = false
      %w[crash_loop unready cause restart_after rapid_exits failures
         schedule next_run missed missed_total missed_policy].each do |key|
        changed = true if doc.key?(key)
        doc.delete(key)
      end
      changed
    end

    def crash_guard(entry, state, digest, now = Time.now.utc)
      return state unless entry['when_kind'] == 'always'
      if state['crash_loop'] == true
        if state['definition'].is_a?(String) && state['definition'] != digest
          cleared = state.dup
          CRASH_FIELDS.each { |key| cleared.delete(key) }
          return cleared
        end
        raise UG::Error.new(77, 'crash-loop', CRASH_MESSAGE, CRASH_ACTION)
      end
      at = parse_iso_time(state['restart_after'])
      if at && now < at
        raise UG::Error.new(75, 'service-backoff', "service #{entry['name']} is waiting to retry", 'wait for the retry backoff before starting it again')
      end
      state
    end

    def crash_update(state, prev, code, started, now)
      started_at = parse_iso_time(started)
      elapsed = started_at ? now - started_at : 0.0
      rapid = prev['rapid_exits'].is_a?(Integer) ? prev['rapid_exits'] : 0
      rapid = elapsed <= RAPID_EXIT_SECONDS ? rapid + 1 : 0
      state['rapid_exits'] = rapid
      failures = state['failures']
      if code == 0 && rapid >= CRASH_LIMIT
        failures = 0
        state['failures'] = 0
      end
      if code != 0 || rapid >= CRASH_LIMIT
        if failures >= CRASH_LIMIT || rapid >= CRASH_LIMIT
          state['crash_loop'] = true
          state['unready'] = true
          state['cause'] = "service exited immediately after each start (exit #{code})"
          state.delete('restart_after')
        else
          level = [failures, rapid].max
          index = level - 1
          index = 0 if index < 0
          index = CRASH_BACKOFF.length - 1 if index >= CRASH_BACKOFF.length
          delay = CRASH_BACKOFF[index]
          state['restart_after'] = Services.iso(now + delay)
          state.delete('crash_loop')
          state.delete('unready')
          state.delete('cause')
        end
      else
        state.delete('crash_loop')
        state.delete('unready')
        state.delete('cause')
        state.delete('restart_after')
      end
      state
    end

    def next_calendar_occurrence(calendar, from)
      hour, minute = calendar
      local = from.getlocal
      date = Date.new(local.year, local.month, local.day)
      candidate = Time.local(date.year, date.month, date.day, hour, minute, 0)
      while candidate <= from
        date += 1
        candidate = Time.local(date.year, date.month, date.day, hour, minute, 0)
      end
      candidate.utc
    end

    def previous_calendar_occurrence(calendar, from)
      hour, minute = calendar
      local = from.getlocal
      date = Date.new(local.year, local.month, local.day)
      candidate = Time.local(date.year, date.month, date.day, hour, minute, 0)
      while candidate > from
        date -= 1
        candidate = Time.local(date.year, date.month, date.day, hour, minute, 0)
      end
      candidate.utc
    end

    def next_schedule_time(entry, now)
      if entry['when_kind'] == 'every'
        Time.at(now.to_f.floor + entry['interval'].to_i).utc
      else
        next_calendar_occurrence(entry['calendar'], now)
      end
    end

    def schedule_signature(entry)
      if entry['when_kind'] == 'every'
        "every:#{entry['interval']}"
      else
        calendar = entry['calendar']
        "at:#{calendar[0]}:#{calendar[1]}"
      end
    end

    def decision(entry, state, now)
      kind = entry['when_kind']
      return nil unless %w[every at].include?(kind)
      if kind == 'every'
        interval = entry['interval']
        return nil unless interval.is_a?(Integer) && interval.between?(1, 86_400)
        step = interval.to_f
      else
        calendar = entry['calendar']
        return nil unless calendar.is_a?(Array) && calendar.length == 2 &&
                          calendar[0].is_a?(Integer) && calendar[0].between?(0, 23) &&
                          calendar[1].is_a?(Integer) && calendar[1].between?(0, 59)
      end
      now = Time.at(now.to_f.floor).utc if kind == 'every'
      policy = %w[skip coalesce].include?(entry['missed']) ? entry['missed'] : 'skip'
      total = state['missed_total'].is_a?(Integer) ? state['missed_total'] : 0
      schedule = schedule_signature(entry)
      base = { 'missed_policy' => policy, 'schedule' => schedule }
      prev = state['schedule'] == schedule ? parse_iso_time(state['next_run']) : nil
      prev = Time.at(prev.to_f.floor).utc if prev && kind == 'every'
      if prev.nil?
        if kind == 'at'
          previous = previous_calendar_occurrence(entry['calendar'], now)
          if previous && (now - previous) < 60.0
            next_at = next_calendar_occurrence(entry['calendar'], previous)
            return { 'run' => true, 'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => Services.iso(next_at)) }
          end
          next_at = next_schedule_time(entry, now)
          return { 'run' => false, 'quiet' => true,
                   'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => Services.iso(next_at)) }
        end
        next_at = next_schedule_time(entry, now)
        return { 'run' => true, 'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => Services.iso(next_at)) }
      end
      if now < prev
        if state['missed'].to_i > 0
          return { 'run' => false, 'quiet' => true, 'updates' => base.merge('missed' => state['missed'].to_i, 'missed_total' => total, 'next_run' => state['next_run']) }
        end
        if kind == 'every'
          early_grace = [30.0, step * 0.25].min
          if prev - now <= early_grace
            next_at = Time.at(prev.to_f + step).utc
            return { 'run' => true, 'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => Services.iso(next_at)) }
          end
        end
        return { 'run' => false, 'quiet' => true, 'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => state['next_run']) }
      end
      if kind == 'every'
        due = ((now - prev) / step).floor + 1
        latest = prev + (due - 1) * step
        grace = [30.0, step * 0.25].min
      else
        due = 0
        latest = prev
        cur = prev
        guard = 0
        while cur <= now && guard < 10_000
          due += 1
          latest = cur
          cur = next_calendar_occurrence(entry['calendar'], cur)
          guard += 1
        end
        grace = 60.0
      end
      near = kind == 'at' ? (now - latest) < grace : (now - latest) <= grace
      missed = near ? due - 1 : due
      missed = 0 if missed < 0
      if missed > 0
        new_total = total + missed
        if near
          next_at = if kind == 'every'
                      Time.at(latest.to_f + step).utc
                    else
                      next_calendar_occurrence(entry['calendar'], latest)
                    end
          return { 'run' => true, 'updates' => base.merge('missed' => missed, 'missed_total' => new_total, 'next_run' => Services.iso(next_at)) }
        end
        if policy == 'skip'
          next_at = next_schedule_time(entry, now)
          return { 'run' => false, 'updates' => base.merge('missed' => missed, 'missed_total' => new_total, 'next_run' => Services.iso(next_at)) }
        end
        next_at = next_schedule_time(entry, now)
        return { 'run' => true, 'updates' => base.merge('missed' => missed, 'missed_total' => new_total, 'next_run' => Services.iso(next_at)) }
      end
      next_at = if kind == 'every'
                  Time.at(latest.to_f + step).utc
                else
                  next_calendar_occurrence(entry['calendar'], latest)
                end
      { 'run' => true, 'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => Services.iso(next_at)) }
    end
  end
end
