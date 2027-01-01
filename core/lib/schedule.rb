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
    CLEAR_FIELDS = %w[crash_loop unready cause restart_after rapid_exits failures
                      schedule next_run missed missed_total missed_policy].freeze

    module_function

    def parse_when(value, where)
      bad = "#{where}: when must be always, every <N>s, at HH:MM or on call"
      Services.invalid!(bad) unless Services.text?(value)
      return { 'kind' => 'always', 'interval' => nil, 'calendar' => nil } if value == 'always'
      return { 'kind' => 'on_call', 'interval' => nil, 'calendar' => nil } if value == 'on call'
      m = /\A(?:every ([1-9][0-9]{0,5})s|at ([01][0-9]|2[0-3]):([0-5][0-9]))\z/.match(value)
      Services.invalid!(bad) unless m
      if m[1]
        n = m[1].to_i
        Services.invalid!("#{where}: every must be between 1 and 86400 seconds") unless n.between?(1, 86_400)
        return { 'kind' => 'every', 'interval' => n, 'calendar' => nil }
      end
      { 'kind' => 'at', 'interval' => nil, 'calendar' => [m[2].to_i, m[3].to_i] }
    end

    def parse_limit(value, where)
      bad = "#{where}: limit must be none or a time such as 30m"
      Services.invalid!(bad) unless value.is_a?(String)
      return nil if value == 'none'
      m = /\A([1-9][0-9]{0,5})([smh])\z/.match(value)
      Services.invalid!(bad) unless m
      seconds = m[1].to_i * { 's' => 1, 'm' => 60, 'h' => 3600 }[m[2]]
      Services.invalid!("#{where}: limit is too large") if seconds > MAX_LIMIT
      seconds
    end

    def parse_iso_time(value)
      Time.iso8601(value).utc
    rescue StandardError
      nil
    end

    def clear_fields!(doc)
      changed = CLEAR_FIELDS.any? { |key| doc.key?(key) }
      CLEAR_FIELDS.each { |key| doc.delete(key) }
      changed
    end

    def crash_guard(entry, state, digest, now = Time.now.utc)
      return state unless entry['when_kind'] == 'always'
      if state['crash_loop'] == true
        if state['definition'].is_a?(String) && state['definition'] != digest
          return state.reject { |key, _| CRASH_FIELDS.include?(key) }
        end
        raise UG::Error.new(77, 'crash-loop', CRASH_MESSAGE, CRASH_ACTION)
      end
      at = parse_iso_time(state['restart_after'])
      if at && now < at
        raise UG::Error.new(75, 'service-backoff', "service #{entry['name']} is waiting to retry",
                            'wait for the retry backoff before starting it again')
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
      failures = state['failures'] = 0 if code == 0 && rapid >= CRASH_LIMIT
      if code != 0 || rapid >= CRASH_LIMIT
        if failures >= CRASH_LIMIT || rapid >= CRASH_LIMIT
          state['crash_loop'] = true
          state['unready'] = true
          state['cause'] = "service exited immediately after each start (exit #{code})"
          state.delete('restart_after')
        else
          level = [failures, rapid].max
          index = [level - 1, 0].max
          index = CRASH_BACKOFF.length - 1 if index >= CRASH_BACKOFF.length
          state['restart_after'] = Services.iso(now + CRASH_BACKOFF[index])
          %w[crash_loop unready cause].each { |key| state.delete(key) }
        end
      else
        %w[crash_loop unready cause restart_after].each { |key| state.delete(key) }
      end
      state
    end

    def calendar_occurrence(calendar, from, previous: false)
      date = from.getlocal.to_date
      loop do
        candidate = Time.new(date.year, date.month, date.day, *calendar)
        return candidate.utc if (candidate <= from) == previous
        date += previous ? -1 : 1
      end
    end

    def next_schedule_time(entry, now)
      return Time.at(now.to_f.floor + entry['interval'].to_i).utc if entry['when_kind'] == 'every'
      calendar_occurrence(entry['calendar'], now)
    end

    def decision(entry, state, now)
      kind = entry['when_kind']
      return nil unless %w[every at].include?(kind)
      if kind == 'every'
        step = entry['interval']
        return nil unless step.is_a?(Integer) && Services::INTERVAL_SPEC[:pattern].call(step)
        step = step.to_f
        now = Time.at(now.to_f.floor).utc
      else
        calendar = entry['calendar']
        return nil unless calendar.is_a?(Array) && Services::CALENDAR_SPEC[:pattern].call(calendar)
      end
      policy = %w[skip coalesce].include?(entry['missed']) ? entry['missed'] : 'skip'
      total = state['missed_total'].is_a?(Integer) ? state['missed_total'] : 0
      grace = kind == 'every' ? [30.0, step * 0.25].min : 60.0
      schedule = kind == 'every' ? "every:#{entry['interval']}" : "at:#{calendar[0]}:#{calendar[1]}"
      base = { 'missed_policy' => policy, 'schedule' => schedule }
      pack = lambda do |run, missed, missed_total, next_at, quiet: false|
        out = { 'run' => run }
        out['quiet'] = true if quiet
        out['updates'] = base.merge('missed' => missed, 'missed_total' => missed_total,
                                    'next_run' => next_at.is_a?(String) ? next_at : Services.iso(next_at))
        out
      end
      prev = state['schedule'] == schedule ? parse_iso_time(state['next_run']) : nil
      prev = Time.at(prev.to_f.floor).utc if prev && kind == 'every'
      if prev.nil?
        if kind == 'at'
          previous = calendar_occurrence(calendar, now, previous: true)
          if previous && (now - previous) < 60.0
            return pack.call(true, 0, total, calendar_occurrence(calendar, previous))
          end
          return pack.call(false, 0, total, next_schedule_time(entry, now), quiet: true)
        end
        return pack.call(true, 0, total, next_schedule_time(entry, now))
      end
      if now < prev
        return pack.call(false, state['missed'].to_i, total, state['next_run'], quiet: true) if state['missed'].to_i > 0
        if kind == 'every' && prev - now <= grace
          return pack.call(true, 0, total, Time.at(prev.to_f + step).utc)
        end
        return pack.call(false, 0, total, state['next_run'], quiet: true)
      end
      if kind == 'every'
        due = ((now - prev) / step).floor + 1
        latest = prev + (due - 1) * step
      else
        due = guard = 0
        latest = cur = prev
        while cur <= now && guard < 10_000
          due += 1
          latest = cur
          cur = calendar_occurrence(calendar, cur)
          guard += 1
        end
      end
      near = kind == 'at' ? (now - latest) < grace : (now - latest) <= grace
      missed = near ? due - 1 : due
      missed = 0 if missed < 0
      if missed > 0
        new_total = total + missed
        if near
          next_at = kind == 'every' ? Time.at(latest.to_f + step).utc : calendar_occurrence(calendar, latest)
          return pack.call(true, missed, new_total, next_at)
        end
        next_at = next_schedule_time(entry, now)
        return pack.call(policy != 'skip', missed, new_total, next_at)
      end
      next_at = kind == 'every' ? Time.at(latest.to_f + step).utc : calendar_occurrence(calendar, latest)
      pack.call(true, 0, total, next_at)
    end
  end
end
