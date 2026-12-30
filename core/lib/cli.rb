require_relative 'result'

module UG
  module CLI
    USAGE_SECRET = 'usage: ug-secret check --config PATH [--json] | broker --config PATH --grant NAME --operation OP [--json] | grant --config PATH NAME [--json] | revoke --config PATH NAME [--json]'.freeze

    SPECS = {
      'ug-status' => {
        usage: 'usage: ug-status [--json] [--published PATH]',
        unknown: :usage,
        positional: :none,
        options: [
          [%w[--json], :json, :flag],
          [%w[--published], :published, :any, { missing_usage: true }]
        ]
      },
      'ug-log' => {
        usage: 'usage: ug-log --config PATH [NAME] [--last N] [--run ID] [--follow] [--json]',
        unknown: 'unknown option %s',
        options: [
          [%w[--events], :events, :flag],
          [%w[--published], :published, :path, { inline_empty: true }],
          [%w[--config], :config, :any, { missing_usage: true }],
          [%w[--last], :last, :positive],
          [%w[--run], :run, :run, { inline_empty: true }],
          [%w[--stream --stream-id], :stream, :stream, { message: '--stream needs a stream id' }],
          [%w[--cursor], :cursor, :nonneg],
          [%w[--all], :all, :flag],
          [%w[--follow], :follow, :flag],
          [%w[--json], :json, :flag]
        ],
        positional_limit: 1,
        positional_error: 'only one block or service name is allowed'
      },
      'ug-client' => {
        usage: 'usage: ug-client status [--published PATH] | log --published PATH | events --published PATH [--cursor N | --all] [--stream ID] [--run ID] [--last N] | services --root PATH',
        unknown: 'unknown option %s',
        choices: %w[status log events services],
        choice_multiple: 'only one view is allowed',
        choice_unknown: 'unknown view or argument %s',
        options: [
          [%w[--json], :json, :flag],
          [%w[--published], :published, :path],
          [%w[--root], :root, :path],
          [%w[--run], :run, :run],
          [%w[--last], :last, :positive],
          [%w[--cursor], :cursor, :nonneg],
          [%w[--all], :all, :flag],
          [%w[--stream --stream-id], :stream, :stream, { message: '--stream needs a stream id' }]
        ]
      },
      'ug-api' => {
        usage: 'usage: ug-api status [--published PATH] | log --published PATH | events --published PATH [--cursor N | --all] [--stream ID] [--run ID] [--last N]',
        unknown: 'unknown option %s',
        choices: %w[status log events],
        choice_multiple: 'only one view is allowed',
        choice_unknown: 'unknown view or argument %s',
        options: [
          [%w[--json], :json, :flag],
          [%w[--published], :published, :path],
          [%w[--run], :run, :run],
          [%w[--last], :last, :positive],
          [%w[--cursor], :cursor, :nonneg],
          [%w[--all], :all, :flag],
          [%w[--stream --stream-id], :stream, :stream, { message: '--stream needs a stream id' }]
        ]
      },
      'ug-mcp' => {
        usage: 'usage: ug-mcp [--published PATH] [--json]',
        unknown: 'unknown option or argument %s',
        positional: :none,
        options: [
          [%w[--published], :published, :path],
          [%w[--json], :json, :flag]
        ]
      },
      'ug-secret' => {
        command_error: USAGE_SECRET,
        commands: {
          'check' => {
            usage: USAGE_SECRET,
            unknown: USAGE_SECRET,
            positional: :none,
            options: [
              [%w[--config], :config, :any, { missing_usage: true }],
              [%w[--json], :json, :flag]
            ]
          },
          'broker' => {
            usage: USAGE_SECRET,
            collect_unknown: true,
            options: [
              [%w[--config], :config, :any, { missing_usage: true }],
              [%w[--grant], :grant, :any, { missing_usage: true }],
              [%w[--operation], :operation, :any, { missing_usage: true }],
              [%w[--json], :json, :flag]
            ]
          },
          'grant' => {
            usage: USAGE_SECRET,
            unknown: USAGE_SECRET,
            positional_limit: 1,
            positional_error: USAGE_SECRET,
            options: [
              [%w[--config], :config, :any, { missing_usage: true }],
              [%w[--json], :json, :flag]
            ]
          },
          'revoke' => {
            usage: USAGE_SECRET,
            unknown: USAGE_SECRET,
            positional_limit: 1,
            positional_error: USAGE_SECRET,
            options: [
              [%w[--config], :config, :any, { missing_usage: true }],
              [%w[--json], :json, :flag]
            ]
          }
        }
      },
      'ug-sync' => {
        sync: true
      },
      'ug-run' => {
        usage: 'usage: ug-run [--json] [--root PATH] --reconcile NAME',
        unknown: 'unknown option %s',
        dash: '--',
        stop_options: true,
        options: [
          [%w[--json], :json, :flag],
          [%w[--runner-code], :runner_code, :flag],
          [%w[--root], :root, :path, { inline: false }],
          [%w[--config], :config, :path, { inline: false }],
          [%w[--job], :job, :name, { inline: false }],
          [%w[--reconcile], :reconcile, :name, { inline: false }]
        ]
      },
      'ug-switch' => {
        usage: 'usage: ug-switch --config PATH [--json] [--old TARGET --old-plist PATH --resource PATH --receipt PATH --move-id ID] [--wait N] on|off NAME | status',
        unknown: 'unknown option %s',
        dash: '--',
        options: [
          [%w[--json], :json, :flag],
          [%w[--config], :config, :path, { inline_empty: true }],
          [%w[--root], :root, :path],
          [%w[--old], :old, :value, { inline: false, message: '--old needs a launchd target' }],
          [%w[--old-plist], :old_plist, :path, { inline: false, message: '--old-plist needs a path' }],
          [%w[--resource], :resource, :value, { inline: false, no_dash: true }],
          [%w[--receipt], :receipt, :value, { inline: false, no_dash: true }],
          [%w[--move-id], :move_id, :value, { inline: false, no_dash: true }],
          [%w[--wait], :wait, :positive, { inline: false, message: '--wait needs a positive number of seconds' }]
        ]
      }
    }.freeze

    module_function

    def parse(program, argv)
      spec = SPECS.fetch(program)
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
      parse_options(args, spec, result)
      result
    end

    def parse_options(argv, spec, result)
      values = result[:values]
      positional = result[:positional]
      options = spec[:options] || []
      dash = spec[:dash] || '-'
      stop = false
      index = 0
      while index < argv.length
        arg = argv[index]
        index += 1
        if stop
          positional << arg
          next
        end
        if arg.is_a?(String) && (dash == '--' ? arg.start_with?('--') : arg.start_with?('-'))
          row, inline = lookup(arg, options)
          unless row
            if spec[:collect_unknown]
              positional << arg
              next
            end
            result[:error] = unknown_error(spec, arg)
            return
          end
          _, key, kind, opts = row
          opts ||= {}
          if kind == :flag
            values[key] = true
            next
          end
          if inline
            raw = inline
          else
            if index >= argv.length
              result[:error] = opts[:missing_usage] ? spec[:usage] : missing_error(arg, kind, opts)
              return
            end
            raw = argv[index]
            index += 1
          end
          value, error = convert(raw, kind, arg, opts, inline)
          if error
            result[:error] = error
            return
          end
          values[key] = value
          next
        end
        if spec[:stop_options]
          stop = true
          positional << arg
          next
        end
        if spec[:choices]
          if spec[:choices].include?(arg)
            if !positional.empty?
              result[:error] = spec[:choice_multiple]
              return
            end
            positional << arg
          else
            result[:error] = format(spec[:choice_unknown], arg)
            return
          end
          next
        end
        if spec[:positional] == :none
          result[:error] = unknown_error(spec, arg)
          return
        end
        positional << arg
        if spec[:positional_limit] && positional.size > spec[:positional_limit]
          result[:error] = spec[:positional_error] || spec[:usage]
          return
        end
      end
    end

    def lookup(arg, options)
      if arg.include?('=')
        name, raw = arg.split('=', 2)
        options.each do |row|
          next unless row[0].include?(name)
          next if row[2] == :flag
          return [row, raw] if row[3].nil? || row[3].fetch(:inline, true)
        end
      end
      options.each do |row|
        return [row, nil] if row[0].include?(arg)
      end
      [nil, nil]
    end

    def convert(raw, kind, flag, opts, inline)
      if inline && opts[:inline_empty] && raw.to_s.empty?
        return [raw, nil]
      end
      message = opts[:message]
      case kind
      when :any
        [raw, nil]
      when :value, :path, :run, :stream, :name
        bad = raw.nil? || raw.empty? || (opts[:no_dash] && raw.start_with?('--'))
        return [nil, message || missing_error(flag, kind, opts)] if bad
        [raw, nil]
      when :positive
        unless raw =~ /\A[0-9]+\z/ && raw.to_i >= 1
          return [nil, message || missing_error(flag, kind, opts)]
        end
        [raw.to_i, nil]
      when :nonneg
        return [nil, message || missing_error(flag, kind, opts)] unless raw =~ /\A[0-9]+\z/
        [raw.to_i, nil]
      end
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
