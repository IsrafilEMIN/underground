require 'json'
require_relative 'files' unless defined?(UG::Error)

module UG
  module Result
    EXIT_CODES = File.join(__dir__, 'exit-codes').freeze
    SECRET_PATTERN = Regexp.new(
      'gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{20,}' \
      '|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|npm_[A-Za-z0-9]{20,}' \
      '|glpat-[A-Za-z0-9_-]{20,}|(?:password|passwd|secret|token)[[:space:]]*=[[:space:]]*[^[:space:]]+' \
      '|-----BEGIN [A-Z ]*PRIVATE KEY-----|-----BEGIN PGP PRIVATE KEY BLOCK-----' \
      '|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}',
      Regexp::IGNORECASE
    )
    PRIVATE_PATH_PATTERN = %r{(?<![A-Za-z0-9._~+/-])/(?:[A-Za-z0-9._~%@+-]+/)+[A-Za-z0-9._~%@+-]+}.freeze

    module_function

    def codes
      @codes ||= File.readlines(EXIT_CODES, chomp: true).to_h do |line|
        name, code, what, todo = line.split('|', 4)
        [name, [code.to_i, what, todo]]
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
      pair = codes.values.find { |value| value[0] == error.code } || raise("unknown exit code #{error.code}")
      action = error.action ? clean(error.action, 200) : ''
      "#{program}: #{pair[1]}: #{clean(error.message, 300)}; #{action.empty? ? pair[2] : action}"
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

    def error_line(program, error, fallback = 'read the reason')
      "#{program}: #{error.message}; #{error.action.to_s.empty? ? fallback : error.action}"
    end

    def error_fields(error, action_key: 'action', fallback: nil)
      action = (error.action.nil? || error.action.empty?) && fallback ? fallback : error.action
      { 'code' => error.code, 'id' => error.id, 'text' => error.message, action_key => action }
    end

    def clean(text, limit = 400)
      value = text.to_s.dup.scrub(' ').gsub(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/, ' ').gsub(/\s+/, ' ').strip
      value = value.gsub(SECRET_PATTERN, '[removed]')
      value.gsub(PRIVATE_PATH_PATTERN, '[removed]')[0, limit]
    end

    def scrub(text, paths: [], values: [], limit: 400)
      raw = values.compact.reject(&:empty?).inject(text.to_s.dup) do |text, value|
        text.gsub(value.dup.force_encoding(Encoding::UTF_8).scrub(''), '[removed]')
      rescue Encoding::CompatibilityError, ArgumentError
        text
      end
      paths.each do |path|
        raw = raw.gsub(/#{Regexp.escape(path)}(?:\/[^\s,;:()\[\]"']*)?/, '[removed]') unless path.empty?
      end
      clean(raw, limit)
    end
  end
end
