require 'digest'
require 'json'

module UG
  module Evidence
    FORMAT = 1
    MAX_JSON = 8 * 1024 * 1024

    BASELINE_FIELDS = %w[format plan breaks records].freeze
    BASELINE_RECORD_FIELDS = %w[id phase exit observed].freeze
    BREAK_RECORD_FIELDS = %w[id phase exit observed caught].freeze
    REVIEW_FIELDS = %w[format build proof attempts reviewer].freeze
    BUILD_FIELDS = %w[revision digest environment inputs_digest].freeze
    PROOF_FIELDS = %w[class revision digest environment attempt exit cause action effect observer
                      cleanup observed leak_free diff_comparison].freeze
    ATTEMPT_FIELDS = %w[attempt exit].freeze
    OUTCOME_FIELDS = %w[cause action effect observer cleanup].freeze

    class Error < StandardError
      attr_reader :code, :id, :action

      def initialize(code, id, text, action = nil)
        @code = code
        @id = id
        @action = action
        super(text)
      end
    end

    class StrictHash < Hash
      def []=(key, value)
        raise JSON::ParserError, 'duplicate field' if key?(key)
        super
      end

      def store(key, value)
        self[key] = value
      end
    end

    def self.fail!(code, id, text, action = nil)
      raise Error.new(code, id, text, action)
    end

    def self.invalid!
      fail!(78, 'invalid_evidence', 'not valid evidence', 'fix or rerun the evidence record')
    end

    def self.text?(value)
      value.is_a?(String) && !value.strip.empty?
    end

    def self.boolean?(value)
      value == true || value == false
    end

    def self.int_in?(value, low, high)
      value.is_a?(Integer) && value >= low && value <= high
    end

    def self.digest?(value)
      value.is_a?(String) && value.match?(/\A[0-9a-f]{64}\z/)
    end

    def self.exact_keys?(hash, fields)
      hash.is_a?(Hash) && hash.size == fields.size && (hash.keys - fields).empty?
    end

    def self.check_baseline(doc)
      invalid! unless doc.is_a?(Hash) && exact_keys?(doc, BASELINE_FIELDS)
      invalid! unless doc['format'].is_a?(Integer) && doc['format'] == FORMAT

      plan = doc['plan']
      invalid! unless plan.is_a?(Array) && !plan.empty? &&
                       plan.all? { |id| text?(id) } && plan.uniq.size == plan.size

      breaks = doc['breaks']
      invalid! unless breaks.is_a?(Hash) && breaks.size == plan.size &&
                       (breaks.keys - plan).empty? && breaks.values.all? { |d| text?(d) }

      records = doc['records']
      invalid! unless records.is_a?(Array)
      records.each do |record|
        invalid! unless record.is_a?(Hash)
        phase = record['phase']
        invalid! unless phase == 'baseline' || phase == 'break'
        if phase == 'baseline'
          invalid! unless exact_keys?(record, BASELINE_RECORD_FIELDS)
          invalid! unless record['id'].is_a?(String)
          invalid! unless int_in?(record['exit'], 0, 255)
          invalid! unless boolean?(record['observed'])
        else
          invalid! unless exact_keys?(record, BREAK_RECORD_FIELDS)
          invalid! unless record['id'].is_a?(String)
          invalid! unless int_in?(record['exit'], 0, 255)
          invalid! unless boolean?(record['observed'])
          invalid! unless boolean?(record['caught'])
        end
      end

      if breaks.values.uniq.size != breaks.size
        fail!(66, 'missing_isolated_break', 'missing isolated break', 'give each case its own break')
      end

      seen = {}
      passed = {}
      breaks_caught = 0
      records.each do |record|
        id = record['id']
        phase = record['phase']
        key = [id, phase]
        if !plan.include?(id) || seen[key]
          fail!(66, 'incomplete_results', 'did not run each planned test and break once', 'read the evidence')
        end
        seen[key] = true

        if phase == 'baseline'
          if record['exit'] == 0 && record['observed'] == true
            passed[id] = true
          elsif record['exit'] == 70
            fail!(70, 'crashed_test', 'crashed test', 'read the errors')
          elsif record['exit'] == 66
            fail!(66, 'skipped_case', 'skipped required case', 'run the required case')
          else
            fail!(1, 'baseline_failed', 'baseline failed', 'read the failures')
          end
        else
          if passed.size != plan.size
            fail!(66, 'baseline_incomplete', 'baseline incomplete', 'run every baseline before breaks')
          end
          if record['exit'] == 70
            fail!(70, 'crashed_test', 'crashed test', 'read the errors')
          elsif record['exit'] == 66
            fail!(66, 'skipped_case', 'skipped required case', 'run the required case')
          end
          unless record['caught'] == true && record['observed'] == true && record['exit'] != 0
            fail!(65, 'escaped_break', 'still passes with the break', 'make its test fail')
          end
          breaks_caught += 1
        end
      end

      plan.each do |id|
        unless seen[[id, 'baseline']] && seen[[id, 'break']]
          fail!(66, 'incomplete_results', 'did not run each planned test and break once', 'read the evidence')
        end
      end

      {
        'format' => FORMAT,
        'program' => 'ug-evidence',
        'command' => 'baseline',
        'ok' => true,
        'state' => 'ok',
        'planned' => plan.size,
        'passed' => passed.size,
        'breaks_caught' => breaks_caught
      }
    end

    def self.check_review(doc, head: nil, build_digest: nil)
      invalid! unless doc.is_a?(Hash) && exact_keys?(doc, REVIEW_FIELDS)
      invalid! unless doc['format'].is_a?(Integer) && doc['format'] == FORMAT

      build = doc['build']
      invalid! unless build.is_a?(Hash) && exact_keys?(build, BUILD_FIELDS)
      invalid! unless text?(build['revision'])
      invalid! unless digest?(build['digest'])
      invalid! unless text?(build['environment'])
      invalid! unless digest?(build['inputs_digest'])

      proof = doc['proof']
      invalid! unless proof.is_a?(Hash) && (proof.keys - PROOF_FIELDS).empty?
      %w[class revision digest environment attempt exit observed leak_free diff_comparison].each do |field|
        invalid! unless proof.key?(field)
      end
      invalid! unless proof['class'].is_a?(String)
      invalid! unless proof['revision'].is_a?(String)
      invalid! unless proof['digest'].is_a?(String)
      invalid! unless proof['environment'].is_a?(String)
      invalid! unless proof['attempt'].is_a?(Integer) && proof['attempt'] >= 1
      invalid! unless int_in?(proof['exit'], 0, 255)
      OUTCOME_FIELDS.each do |field|
        invalid! unless !proof.key?(field) || proof[field].is_a?(String)
      end
      %w[observed leak_free diff_comparison].each { |field| invalid! unless boolean?(proof[field]) }

      attempts = doc['attempts']
      invalid! unless attempts.is_a?(Array) && !attempts.empty?
      attempts.each do |entry|
        invalid! unless entry.is_a?(Hash) && exact_keys?(entry, ATTEMPT_FIELDS)
        invalid! unless entry['attempt'].is_a?(Integer) && entry['attempt'] >= 1
        invalid! unless int_in?(entry['exit'], 0, 255)
      end
      invalid! unless text?(doc['reviewer'])

      unless proof['class'] == 'installed'
        fail!(76, 'installed_proof', 'installed proof', 'run the installed proof')
      end

      if proof['revision'] != build['revision'] || (!head.nil? && proof['revision'] != head)
        fail!(76, 'another_revision', 'another revision', 'rerun on the current revision')
      end

      if proof['digest'] != build['digest'] || proof['environment'] != build['environment'] ||
         (!build_digest.nil? && (proof['digest'] != build_digest || build['digest'] != build_digest))
        fail!(76, 'another_build', 'another build', 'run the proof for this build')
      end

      unless OUTCOME_FIELDS.all? { |field| text?(proof[field]) }
        fail!(76, 'missing_outcome', 'missing outcome field', 'record exit cause action and effect')
      end

      unless proof['exit'] == 0 && proof['observed'] == true
        fail!(76, 'side_effect_mismatch', 'side effect mismatch', 'verify the receiving side')
      end

      unless proof['leak_free'] == true
        fail!(76, 'evidence_leak', 'evidence not leak free', 'redact the evidence and rerun')
      end

      unless proof['diff_comparison'] == true
        fail!(76, 'diff_comparison', 'diff comparison', 'compare the diff')
      end

      unless proof['cleanup'] == 'completed'
        fail!(76, 'missing_outcome', 'missing outcome field', 'record exit cause action and effect')
      end

      numbers = attempts.map { |entry| entry['attempt'] }
      missing = (1..proof['attempt']).any? { |n| !numbers.include?(n) }
      if numbers.uniq.size != numbers.size || missing
        fail!(76, 'missing_attempt', 'failed attempt missing', 'keep every attempt for this build')
      end
      if numbers.max != proof['attempt']
        fail!(76, 'stale_attempt', 'stale attempt', 'rerun on this build attempt')
      end
      current = attempts.find { |entry| entry['attempt'] == proof['attempt'] }
      unless current && current['exit'] == proof['exit']
        fail!(76, 'stale_attempt', 'stale attempt', 'rerun on this build attempt')
      end

      {
        'format' => FORMAT,
        'program' => 'ug-evidence',
        'command' => 'review',
        'ok' => true,
        'state' => 'ok',
        'revision' => build['revision'],
        'digest' => build['digest'],
        'environment' => build['environment'],
        'attempt' => proof['attempt'],
        'class' => 'installed',
        'diff_comparison' => true,
        'cleanup' => 'completed'
      }
    end

    def self.read_json_file(path)
      invalid! unless path.is_a?(String) && !path.empty?
      st = begin
        File.lstat(path)
      rescue SystemCallError, ArgumentError
        nil
      end
      invalid! unless st && st.file? && !st.symlink? && st.size <= MAX_JSON
      raw = begin
        File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
          data = file.read(MAX_JSON + 1)
          after = file.stat
          invalid! unless after.dev == st.dev && after.ino == st.ino && after.size == st.size
          data
        end
      rescue SystemCallError, ArgumentError
        invalid!
      end
      invalid! unless raw.is_a?(String) && raw.bytesize <= MAX_JSON
      raw
    end

    def self.read_json_stdin(io = $stdin)
      raw = begin
        io.read(MAX_JSON + 1)
      rescue SystemCallError, IOError, ArgumentError
        invalid!
      end
      invalid! unless raw.is_a?(String) && raw.bytesize <= MAX_JSON
      raw
    end

    def self.parse_document(raw)
      invalid! unless raw.is_a?(String)
      invalid! unless raw.bytesize <= MAX_JSON
      text = raw.dup.force_encoding(Encoding::UTF_8)
      invalid! unless text.valid_encoding?
      begin
        JSON.parse(text, object_class: StrictHash)
      rescue JSON::ParserError
        invalid!
      end
    end
  end
end
