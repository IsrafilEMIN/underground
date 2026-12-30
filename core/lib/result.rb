require 'json'
require_relative 'files' unless defined?(UG::Error)

module UG
  module Result
    EXIT_CODES = File.join(__dir__, 'exit-codes').freeze
    SECRET_PATTERN = Regexp.new(
      'gh[pousr]_[A-Za-z0-9]{20,}' \
      '|github_pat_[A-Za-z0-9_]{20,}' \
      '|(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{20,}' \
      '|xox[abprs]-[A-Za-z0-9-]{10,}' \
      '|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}' \
      '|AIza[0-9A-Za-z_-]{35}' \
      '|npm_[A-Za-z0-9]{20,}' \
      '|glpat-[A-Za-z0-9_-]{20,}' \
      '|(?:password|passwd|secret|token)[[:space:]]*=[[:space:]]*[^[:space:]]+' \
      '|-----BEGIN [A-Z ]*PRIVATE KEY-----' \
      '|-----BEGIN PGP PRIVATE KEY BLOCK-----' \
      '|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}',
      Regexp::IGNORECASE
    )
    PRIVATE_PATH_PATTERN = %r{(?<![A-Za-z0-9._~+/-])/(?:[A-Za-z0-9._~%@+-]+/)+[A-Za-z0-9._~%@+-]+}.freeze

    module_function

    def codes
      @codes ||= begin
        table = {}
        File.foreach(EXIT_CODES) do |line|
          name, code, what, todo = line.chomp.split('|', 4)
          table[name] = [code.to_i, what, todo]
        end
        table
      end
    end

    def codes_text
      File.read(EXIT_CODES)
    end

    def stop_line(program, name, detail)
      _, what, todo = codes.fetch(name)
      "#{program}: #{what}: #{detail}; #{todo}"
    end

    def fail_line(program, error)
      code = error.code
      pair = codes.values.find { |value| value[0] == code }
      raise "unknown exit code #{code}" unless pair
      detail = clean(error.message, 300)
      action = error.action ? clean(error.action, 200) : ''
      hint = action.empty? ? pair[2] : action
      "#{program}: #{pair[1]}: #{detail}; #{hint}"
    end

    def stop(program, name, detail)
      code, = codes.fetch(name)
      warn stop_line(program, name, detail)
      exit code
    end

    def fail_with(program, error)
      warn fail_line(program, error)
      exit error.code
    end

    def crash(program, detail)
      stop(program, 'crashed', detail)
    end

    def error_action(error, fallback = nil)
      action = error.action
      ((action.nil? || action.empty?) && fallback) ? fallback : action
    end

    def error_line(program, error, fallback = 'read the reason')
      "#{program}: #{error.message}; #{error_action(error, fallback)}"
    end

    def error_fields(error, action_key: 'action', fallback: nil)
      { 'code' => error.code, 'id' => error.id, 'text' => error.message, action_key => error_action(error, fallback) }
    end

    def clean(text, limit = 400)
      value = text.to_s.dup.scrub(' ')
      value = value.gsub(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/, ' ')
      value = value.gsub(/\s+/, ' ').strip
      value = value.gsub(SECRET_PATTERN, '[removed]')
      value = value.gsub(PRIVATE_PATH_PATTERN, '[removed]')
      value = value[0, limit] if value.length > limit
      value
    end

    def scrub(text, paths: [], values: [], limit: 400)
      raw = text.to_s.dup
      values.each do |value|
        next if value.nil? || value.empty?
        begin
          raw = raw.gsub(value.dup.force_encoding(Encoding::UTF_8).scrub(''), '[removed]')
        rescue Encoding::CompatibilityError, ArgumentError
          next
        end
      end
      paths.each do |path|
        next if path.empty?
        raw = raw.gsub(/#{Regexp.escape(path)}(?:\/[^\s,;:()\[\]"']*)?/, '[removed]')
      end
      clean(raw, limit)
    end
  end
end
