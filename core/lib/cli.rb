require_relative 'result'

module UG
  module CLI
    USAGE_SECRET = 'usage: ug-secret check --config PATH [--json] | broker --config PATH --grant NAME --operation OP [--json] | grant --config PATH NAME [--json] | revoke --config PATH NAME [--json]'.freeze

    JSON_FLAG = [%w[--json], :json, :flag].freeze
    CONFIG_ARG = [%w[--config], :config, :any, { missing_usage: true }].freeze
    SECRET = { usage: USAGE_SECRET, unknown: :usage, options: [CONFIG_ARG, JSON_FLAG] }.freeze
    SECRET_NAME = SECRET.merge(positional_limit: 1).freeze

    SWITCH_OPTIONS = [
      JSON_FLAG,
      [%w[--config], :config, :path, { inline_empty: true }],
      [%w[--receipt], :receipt, :value, { inline: false, no_dash: true }],
      [%w[--move-id], :move_id, :value, { inline: false, no_dash: true }],
      [%w[--wait], :wait, :positive, { inline: false, message: '--wait needs a positive number of seconds' }]
    ].freeze

    EVENT_OPTIONS = [
      JSON_FLAG,
      [%w[--last], :last, :positive],
      [%w[--cursor], :cursor, :nonneg],
      [%w[--all], :all, :flag],
      [%w[--stream --stream-id], :stream, :stream]
    ].freeze
    PUBLISHED = [%w[--published], :published, :path].freeze
    PUBLIC_OPTIONS = (EVENT_OPTIONS + [PUBLISHED, [%w[--run], :run, :run]]).freeze
    PUBLIC_VIEWS = {
      unknown: 'unknown option %s', choices: %w[status log events],
      choice_multiple: 'only one view is allowed',
      choice_unknown: 'unknown view or argument %s',
      options: PUBLIC_OPTIONS
    }.freeze

    SPECS = {
      'ug-status' => {
        usage: 'usage: ug-status [--json] [--published PATH]',
        unknown: :usage,
        positional: :none,
        options: [
          JSON_FLAG, [%w[--published], :published, :any, { missing_usage: true }]
        ]
      },
      'ug-log' => {
        usage: 'usage: ug-log --config PATH [NAME] [--last N] [--run ID] [--follow] [--json]',
        unknown: 'unknown option %s',
        options: EVENT_OPTIONS + [
          CONFIG_ARG, [%w[--events], :events, :flag], [%w[--follow], :follow, :flag],
          [%w[--published], :published, :path, { inline_empty: true }],
          [%w[--run], :run, :run, { inline_empty: true }]
        ],
        positional_limit: 1,
        positional_error: 'only one block or service name is allowed'
      },
      'ug-client' => PUBLIC_VIEWS.merge(
        usage: 'usage: ug-client status [--published PATH] | log --published PATH | events --published PATH [--cursor N | --all] [--stream ID] [--run ID] [--last N] | services --root PATH',
        choices: PUBLIC_VIEWS[:choices] + ['services'],
        options: PUBLIC_OPTIONS + [[%w[--root], :root, :path]]
      ),
      'ug-api' => PUBLIC_VIEWS.merge(
        usage: 'usage: ug-api status [--published PATH] | log --published PATH | events --published PATH [--cursor N | --all] [--stream ID] [--run ID] [--last N]'
      ),
      'ug-mcp' => {
        usage: 'usage: ug-mcp [--published PATH] [--json]',
        unknown: 'unknown option or argument %s',
        positional: :none,
        options: [PUBLISHED, JSON_FLAG]
      },
      'ug-secret' => {
        command_error: USAGE_SECRET,
        commands: {
          'check' => SECRET.merge(positional: :none),
          'broker' => SECRET.merge(collect_unknown: true, options: SECRET[:options] + [
            [%w[--grant], :grant, :any, { missing_usage: true }],
            [%w[--operation], :operation, :any, { missing_usage: true }]
          ]),
          'grant' => SECRET_NAME,
          'revoke' => SECRET_NAME
        }
      },
      'ug-sync' => { sync: true },
      'ug-run' => {
        usage: 'usage: ug-run [--json] [--root PATH] --reconcile NAME',
        unknown: 'unknown option %s',
        dash: '--',
        stop_options: true,
        options: [
          JSON_FLAG, [%w[--runner-code], :runner_code, :flag],
          [%w[--root], :root, :path, { inline: false }],
          [%w[--config], :config, :path, { inline: false }],
          [%w[--job], :job, :name, { inline: false }],
          [%w[--reconcile], :reconcile, :name, { inline: false }]
        ]
      },
      'ug-switch' => {
        usage: 'usage: ug-switch --config PATH [--json] [--receipt PATH --move-id ID] [--wait N] on|off NAME | status',
        status: true, dash: '--', options: SWITCH_OPTIONS + [[%w[--root], :root, :path, { message: '--root needs a path' }]]
      }
    }.freeze

    module_function

    def parse(program, argv, spec = SPECS.fetch(program))
      result = { values: {}, positional: [], command: nil, error: nil, error_data: nil }
      return parse_sync(argv, result) if spec[:sync]
      args = argv
      if spec[:commands]
        command = argv[0]
        unless command.is_a?(String) && spec[:commands].key?(command)
          result[:error] = spec[:command_error]
          return result
        end
        result[:command] = command
        spec = spec[:commands][command]
        args = argv[1..] || []
      end
      result[:error] = parse_options(args, spec, result)
      result
    end

    def parse_options(argv, spec, result)
      values = result[:values]
      positional = result[:positional]
      dash = spec.fetch(:dash, '-')
      index = 0
      while index < argv.length
        arg = argv[index]
        index += 1
        if arg.start_with?(dash)
          name, inline = arg.split('=', 2)
          row = spec[:options].find { |option| option.first.include?(name) }
          _, key, kind, opts = row
          opts ||= {}
          if !row || (inline && (kind == :flag || !opts.fetch(:inline, true)))
            return unknown_error(spec, arg) unless spec[:collect_unknown]
            positional << arg
            next
          end
          if kind == :flag
            values[key] = true
            next
          end
          raw = inline || argv[index]
          return opts[:missing_usage] ? spec[:usage] : missing_error(arg, kind, opts) unless raw
          index += 1 unless inline
          if kind == :positive || kind == :nonneg
            return missing_error(arg, kind, opts) unless raw.match?(/\A[0-9]+\z/)
            raw = raw.to_i
            return missing_error(arg, kind, opts) if kind == :positive && raw.zero?
          elsif kind != :any && !(inline && opts[:inline_empty])
            return missing_error(arg, kind, opts) if raw.empty? || (opts[:no_dash] && raw.start_with?('--'))
          end
          values[key] = raw
          next
        end
        if spec[:stop_options]
          positional.concat(argv[(index - 1)..-1])
          break
        end
        if spec[:choices]
          return format(spec[:choice_unknown], arg) unless spec[:choices].include?(arg)
          return spec[:choice_multiple] unless positional.empty?
        end
        return unknown_error(spec, arg) if spec[:positional] == :none
        positional << arg
        if spec[:positional_limit] && positional.size > spec[:positional_limit]
          return spec[:positional_error] || spec[:usage]
        end
      end
      nil
    end

    def missing_error(flag, kind, opts)
      return opts[:message] if opts && opts[:message]
      case kind
      when :path then "#{flag} needs a path"
      when :run then "#{flag} needs a run id"
      when :positive then "#{flag} needs a positive number"
      when :nonneg then "#{flag} needs a non-negative number"
      when :stream then '--stream needs a stream id'
      when :name then "#{flag} needs a service name"
      else "#{flag} needs a value"
      end
    end

    def unknown_error(spec, arg)
      unknown = spec[:unknown]
      return spec[:usage] if unknown == :usage
      unknown ||= 'unknown option %s'
      unknown.include?('%s') ? format(unknown, arg) : unknown
    end

    def parse_sync(argv, result)
      args = argv.dup
      result[:values][:json] = !args.delete('--json').nil?
      result[:values][:check] = !args.delete('--check').nil?
      unless args.include?('--config') && args.length >= 2
        result[:error_data] = { code: 78, id: 'settings', text: 'missing or invalid --config PATH',
                                action: 'correct the settings and try again' }
        return result
      end
      unless args.size == 2 && args.first == '--config'
        result[:error_data] = { code: 64, id: 'usage', text: 'wrong arguments',
                                action: 'use --config PATH [--check] [--json]' }
        return result
      end
      result[:values][:config] = args.last
      result
    end
  end
end
