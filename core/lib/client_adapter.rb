require 'json'

module UG
  module ClientAdapter
    FORMAT = 1
    PROGRAM = 'ug-client'
    PUBLIC_LOG_SUCCESS = 'sync finished'
    DELIVERED_COMMIT_FACT = 'delivered commit'

    def self.status_view(status, program: PROGRAM)
      raise ArgumentError, 'status must be a Hash' unless status.is_a?(Hash)

      {
        'format' => FORMAT,
        'program' => program,
        'view' => 'status',
        'scope' => 'public',
        'state' => status['state'],
        'last_run' => status['last_run'],
        'stale_after' => status['stale_after'],
        'age_seconds' => status['age_seconds'],
        'stale' => status['stale'],
        'event_cursor' => status['event_cursor'],
        'stream_id' => status['stream_id'],
        'last_verified_success' => last_verified_success(status),
        'facts' => facts_view(status['facts']),
        'messages' => messages_view(status['messages']),
        'run' => status.key?('run') ? status['run'] : nil,
        'log' => status.key?('log') ? status['log'] : nil,
        'events' => status.key?('events') ? status['events'] : nil
      }
    end

    def self.log_view(rows, program: PROGRAM)
      raise ArgumentError, 'log rows must be an Array' unless rows.is_a?(Array)

      {
        'format' => FORMAT,
        'program' => program,
        'view' => 'log',
        'scope' => 'public',
        'count' => rows.length,
        'log' => rows
      }
    end

    def self.events_view(rows, program: PROGRAM)
      raise ArgumentError, 'event rows must be an Array' unless rows.is_a?(Array)

      last = nil
      rows.reverse_each do |row|
        next unless row.is_a?(Hash) && row['cursor'].is_a?(Integer)
        last = row['cursor']
        break
      end
      {
        'format' => FORMAT,
        'program' => program,
        'view' => 'events',
        'scope' => 'public',
        'count' => rows.length,
        'last_cursor' => last,
        'events' => rows
      }
    end

    def self.services_view(result)
      raise ArgumentError, 'service view must be a Hash' unless result.is_a?(Hash)

      {
        'format' => FORMAT,
        'program' => PROGRAM,
        'view' => 'services',
        'scope' => 'agent',
        'enabled' => result['enabled'],
        'result' => result['result']
      }
    end

    def self.facts_view(facts)
      return [] unless facts.is_a?(Array)

      facts.map do |fact|
        next nil unless fact.is_a?(Hash)
        { 'name' => fact['name'], 'text' => fact['text'] }
      end.compact
    end

    def self.messages_view(messages)
      return [] unless messages.is_a?(Array)

      messages.map do |msg|
        next nil unless msg.is_a?(Hash)
        item = {
          'id' => msg['id'],
          'text' => msg['text'],
          'do' => msg['do'],
          'since' => msg['since']
        }
        item['occurrence_id'] = msg['occurrence_id'] if msg['occurrence_id'].is_a?(String)
        item
      end.compact
    end

    def self.last_verified_success(status)
      log = status['log']
      return nil unless log.is_a?(Array)
      row = log.find do |entry|
        entry.is_a?(Hash) && entry['level'] == 'info' && entry['text'] == PUBLIC_LOG_SUCCESS
      end
      return nil unless row
      delivered = nil
      if status['facts'].is_a?(Array)
        fact = status['facts'].find do |entry|
          entry.is_a?(Hash) && entry['name'] == DELIVERED_COMMIT_FACT
        end
        value = fact && fact['text']
        delivered = value if value.is_a?(String) && !value.empty? && value != 'none'
      end
      {
        'run' => row['run'],
        'time' => row['time'],
        'delivered_commit' => delivered
      }
    end
  end
end
