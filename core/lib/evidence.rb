require 'digest'
require 'json'

module UG
  module Evidence
    FORMAT = 1
    MAX_JSON = 8 * 1024 * 1024
    HARNESSES = %w[terminal omp opencode hermes].freeze

    BASELINE_FIELDS = %w[format plan breaks records].freeze
    BREAK_FIELDS = %w[description effect].freeze
    BASELINE_RECORD_FIELDS = %w[id phase exit observed].freeze
    BREAK_RECORD_FIELDS = %w[id phase exit observed caught].freeze
    REVIEW_FIELDS = %w[format build proof attempts reviewer].freeze
    MATRIX_FIELDS = %w[format builds].freeze
    MATRIX_BUILD_FIELDS = %w[build proofs].freeze
    HARNESS_RECORD_FIELDS = %w[proof attempts reviewer].freeze
    BUILD_FIELDS = %w[revision digest environment inputs_digest].freeze
    PROOF_FIELDS = %w[class revision digest environment attempt exit cause action effect observer
                      cleanup observed leak_free diff_comparison caught caught_break break_caught
                      harness crashed receiver_effect receipt_effect receiver_count receipts
                      effect_count side_effect_count receiver receiver_fresh diff_digest diff
                      diff_sha256].freeze
    RECEIVER_HASH_FIELDS = %w[count effect fresh observer].freeze
    DIFF_HASH_FIELDS = %w[digest compared].freeze
    ATTEMPT_FIELDS = %w[attempt exit].freeze
    OUTCOME_FIELDS = %w[cause action effect observer cleanup].freeze

    SECRET_RE = /(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|npm_[A-Za-z0-9]{20,}|glpat-[A-Za-z0-9_-]{20,}|(?:password|passwd|secret|token)[[:space:]]*=[[:space:]]*[^\s]+|-----BEGIN [A-Z ]*PRIVATE KEY-----|-----BEGIN PGP PRIVATE KEY BLOCK-----|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,})/m
    PATH_RE = %r{(?<![\w:])/(?:[A-Za-z0-9._@+\[\]-]+/)*[A-Za-z0-9._@+\[\]-]+}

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

    def self.leak_in?(value)
      case value
      when String
        SECRET_RE.match?(value) || PATH_RE.match?(value)
      when Array
        value.any? { |item| leak_in?(item) }
      when Hash
        value.any? { |key, item| leak_in?(key) || leak_in?(item) }
      else
        false
      end
    end

    def self.redact_text(text)
      result = text.dup
      3.times do
        updated = result.gsub(PATH_RE, '[removed]').gsub(SECRET_RE, '[removed]')
        break if updated == result
        result = updated
      end
      result
    end

    def self.redact_value(value)
      case value
      when String
        redact_text(value)
      when Array
        value.map { |item| redact_value(item) }
      when Hash
        out = {}
        value.each { |key, item| out[key] = redact_value(item) }
        out
      else
        value
      end
    end

    def self.redactable_kind(doc)
      invalid! unless doc.is_a?(Hash) && doc['format'].is_a?(Integer) && doc['format'] == FORMAT
      if exact_keys?(doc, BASELINE_FIELDS)
        'baseline'
      elsif exact_keys?(doc, REVIEW_FIELDS)
        'review'
      elsif exact_keys?(doc, MATRIX_FIELDS)
        'matrix'
      else
        invalid!
      end
    end

    def self.redact_document(doc)
      redactable_kind(doc)
      redact_value(doc)
    end

    def self.write_redacted(path, doc)
      invalid! unless path.is_a?(String) && !path.empty?
      st = begin
        File.lstat(path)
      rescue SystemCallError, ArgumentError
        nil
      end
      if st && (st.symlink? || !st.file?)
        fail!(78, 'invalid_output', 'cannot write redacted evidence', 'choose a plain output file')
      end
      begin
        File.open(path, File::WRONLY | File::CREAT | File::TRUNC | File::NOFOLLOW, 0o600) do |file|
          file.write(JSON.generate(doc) + "\n")
        end
        File.chmod(0o600, path)
      rescue SystemCallError, ArgumentError
        fail!(70, 'crashed', 'the evidence command failed unexpectedly', 'read the log and fix the program')
      end
    end

    def self.break_effect_crosses_case?(effect, id, plan)
      plan.any? do |other|
        other != id && effect.match?(/(?<![A-Za-z0-9_.])#{Regexp.escape(other)}(?![A-Za-z0-9_.])/)
      end
    end

    def self.check_baseline(doc)
      invalid! unless doc.is_a?(Hash) && exact_keys?(doc, BASELINE_FIELDS)
      invalid! unless doc['format'].is_a?(Integer) && doc['format'] == FORMAT

      plan = doc['plan']
      invalid! unless plan.is_a?(Array) && !plan.empty? &&
                       plan.all? { |id| text?(id) } && plan.uniq.size == plan.size

      breaks = doc['breaks']
      invalid! unless breaks.is_a?(Hash) && (breaks.keys - plan).empty?

      descriptions = {}
      effects = {}
      missing = plan.any? { |id| !breaks.key?(id) }
      shared = false
      shared_effect = false
      breaks.each do |id, entry|
        description, effect =
          if entry.is_a?(String)
            [entry, nil]
          elsif entry.is_a?(Hash) && exact_keys?(entry, BREAK_FIELDS)
            invalid! unless entry['description'].is_a?(String) &&
                             entry['effect'].is_a?(String) && text?(entry['effect'])
            [entry['description'], entry['effect']]
          else
            invalid!
          end
        if !text?(description)
          missing = true
          next
        end
        if descriptions.key?(description)
          shared = true
        else
          descriptions[description] = id
        end
        next unless effect
        if effects.key?(effect) || break_effect_crosses_case?(effect, id, plan)
          shared_effect = true
        else
          effects[effect] = id
        end
      end
      if missing || shared
        fail!(66, 'missing_isolated_break', 'missing isolated break', 'give each case its own break')
      end
      if shared_effect
        fail!(66, 'break_not_isolated', 'break not isolated', 'confine the break to one case')
      end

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

      seen = {}
      passed = {}
      breaks_caught = 0
      records.each do |record|
        id = record['id']
        phase = record['phase']
        key = [id, phase]
        if !plan.include?(id) || seen[key]
          fail!(66, 'incomplete_results', 'evidence gap or replay', 'rerun missing cases once')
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
          fail!(66, 'incomplete_results', 'evidence gap or replay', 'rerun missing cases once')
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

    def self.receiver_effect_value(proof)
      values = []
      %w[receiver_effect receipt_effect receiver_count receipts effect_count side_effect_count].each do |field|
        values << proof[field] if proof.key?(field)
      end
      if proof.key?('receiver')
        receiver = proof['receiver']
        if receiver.is_a?(Integer)
          values << receiver
        elsif receiver.is_a?(Hash)
          values << receiver['count'] if receiver.key?('count')
          values << receiver['effect'] if receiver.key?('effect')
        end
      end
      return nil if values.empty?
      return :conflict if values.uniq.size != 1
      values.first
    end

    def self.receiver_fresh?(proof)
      return false if proof['receiver_fresh'] == false
      receiver = proof['receiver']
      return false if receiver.is_a?(Hash) && receiver['fresh'] == false
      true
    end

    def self.diff_digest_value(proof)
      return proof['diff_digest'] if proof.key?('diff_digest')
      return proof['diff_sha256'] if proof.key?('diff_sha256')
      diff = proof['diff']
      return diff if diff.is_a?(String)
      return diff['digest'] if diff.is_a?(Hash) && diff.key?('digest')
      nil
    end

    def self.diff_compared?(proof)
      diff = proof['diff']
      return false if diff.is_a?(Hash) && diff['compared'] == false
      true
    end

    def self.validate_build!(build)
      invalid! unless build.is_a?(Hash) && exact_keys?(build, BUILD_FIELDS)
      invalid! unless text?(build['revision'])
      invalid! unless digest?(build['digest'])
      invalid! unless text?(build['environment'])
      invalid! unless digest?(build['inputs_digest'])
    end

    def self.validate_attempts!(attempts)
      invalid! unless attempts.is_a?(Array) && !attempts.empty?
      attempts.each do |entry|
        invalid! unless entry.is_a?(Hash) && exact_keys?(entry, ATTEMPT_FIELDS)
        invalid! unless entry['attempt'].is_a?(Integer) && entry['attempt'] >= 1
        invalid! unless int_in?(entry['exit'], 0, 255)
      end
    end

    def self.validate_proof_shape!(proof)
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
      %w[caught caught_break break_caught receiver_fresh crashed].each do |field|
        invalid! unless !proof.key?(field) || boolean?(proof[field])
      end
      invalid! unless !proof.key?('harness') || proof['harness'].is_a?(String)
      %w[receiver_effect receipt_effect receiver_count receipts effect_count side_effect_count].each do |field|
        next unless proof.key?(field)
        invalid! unless proof[field].is_a?(Integer) && proof[field] >= 0
      end
      if proof.key?('receiver')
        receiver = proof['receiver']
        case receiver
        when Integer
          invalid! unless receiver >= 0
        when Hash
          invalid! unless (receiver.keys - RECEIVER_HASH_FIELDS).empty?
          %w[count effect].each do |field|
            next unless receiver.key?(field)
            invalid! unless receiver[field].is_a?(Integer) && receiver[field] >= 0
          end
          invalid! unless !receiver.key?('fresh') || boolean?(receiver['fresh'])
          invalid! unless !receiver.key?('observer') || receiver['observer'].is_a?(String)
        when String
          nil
        else
          invalid!
        end
      end
      %w[diff_digest diff_sha256].each do |field|
        invalid! unless !proof.key?(field) || proof[field].is_a?(String)
      end
      if proof.key?('diff')
        diff = proof['diff']
        if diff.is_a?(Hash)
          invalid! unless (diff.keys - DIFF_HASH_FIELDS).empty?
          invalid! unless !diff.key?('digest') || diff['digest'].is_a?(String)
          invalid! unless !diff.key?('compared') || boolean?(diff['compared'])
        elsif !diff.is_a?(String)
          invalid!
        end
      end
    end

    def self.validate_review_document!(doc)
      invalid! unless doc.is_a?(Hash) && exact_keys?(doc, REVIEW_FIELDS)
      invalid! unless doc['format'].is_a?(Integer) && doc['format'] == FORMAT
      build = doc['build']
      validate_build!(build)
      proof = doc['proof']
      validate_proof_shape!(proof)
      validate_attempts!(doc['attempts'])
      invalid! unless text?(doc['reviewer'])
      [build, proof, doc['attempts'], doc['reviewer']]
    end

    def self.check_proof_semantics!(build, proof, attempts, reviewer, head:, build_digest:, diff_digest:,
                                    require_caught: false, harness: nil)
      invalid! unless !proof.key?('harness') || text?(proof['harness'])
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

      if harness && proof.key?('harness') && proof['harness'] != harness
        fail!(66, 'missing_harness_evidence', 'missing harness evidence',
              'run the missing harness proof for this build')
      end

      if require_caught
        caught = if proof.key?('caught')
                   proof['caught']
                 elsif proof.key?('caught_break')
                   proof['caught_break']
                 else
                   proof['break_caught']
                 end
        invalid! unless boolean?(caught)
        unless caught == true
          fail!(65, 'escaped_break', 'still passes with the break', 'make its test fail')
        end
      end

      unless OUTCOME_FIELDS.all? { |field| text?(proof[field]) }
        fail!(76, 'missing_outcome', 'missing outcome field', 'record exit cause action and effect')
      end

      receiver_ok = receiver_effect_value(proof) == 1 && proof['exit'] == 0 && proof['observed'] == true &&
                    receiver_fresh?(proof)
      unless receiver_ok
        fail!(76, 'side_effect_mismatch', 'side effect mismatch', 'verify the receiving side')
      end

      leak = proof['leak_free'] != true || leak_in?(proof) || leak_in?(build) || leak_in?(reviewer)
      if leak
        fail!(76, 'evidence_leak', 'evidence not leak free', 'redact the evidence and rerun')
      end

      compared = diff_digest_value(proof)
      if proof['diff_comparison'] != true || !diff_compared?(proof) || !digest?(compared) ||
         (!diff_digest.nil? && compared != diff_digest)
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
      proof
    end

    def self.check_review(doc, head: nil, build_digest: nil, diff_digest: nil, command: 'review')
      build, proof, attempts, reviewer = validate_review_document!(doc)
      check_proof_semantics!(build, proof, attempts, reviewer, head: head, build_digest: build_digest,
                             diff_digest: diff_digest)
      {
        'format' => FORMAT,
        'program' => 'ug-evidence',
        'command' => command,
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

    def self.extract_matrix_build!(entry)
      invalid! unless entry.is_a?(Hash)
      proof_key = if entry.key?('proofs')
                    'proofs'
                  elsif entry.key?('harnesses')
                    'harnesses'
                  end
      if entry.key?('build')
        allowed = ['build', proof_key].compact
        allowed << 'attempts' if entry.key?('attempts')
        allowed << 'reviewer' if entry.key?('reviewer')
        invalid! unless proof_key && (entry.keys - allowed).empty? &&
                         (allowed - entry.keys).empty?
        build = entry['build']
      else
        allowed = BUILD_FIELDS.dup
        allowed << proof_key if proof_key
        allowed << 'attempts' if entry.key?('attempts')
        allowed << 'reviewer' if entry.key?('reviewer')
        invalid! unless proof_key && (entry.keys - allowed).empty? &&
                         BUILD_FIELDS.all? { |field| entry.key?(field) }
        build = {}
        BUILD_FIELDS.each { |field| build[field] = entry[field] }
      end
      [build, entry[proof_key], entry['attempts'], entry['reviewer']]
    end

    def self.normalize_proofs!(proofs)
      entries = {}
      case proofs
      when Hash
        proofs.each do |name, value|
          invalid! unless HARNESSES.include?(name)
          entries[name] = value
        end
      when Array
        proofs.each do |value|
          invalid! unless value.is_a?(Hash) && value['harness'].is_a?(String) && HARNESSES.include?(value['harness'])
          invalid! unless (value.keys - (['harness'] + HARNESS_RECORD_FIELDS)).empty?
          name = value['harness']
          if entries.key?(name)
            fail!(66, 'evidence_gap_or_replay', 'evidence gap or replay', 'rerun missing cases once')
          end
          entries[name] = value.reject { |key, _| key == 'harness' }
        end
      else
        invalid!
      end
      entries
    end

    def self.harness_record!(entry, parent_build, default_attempts = nil, default_reviewer = nil)
      invalid! unless entry.is_a?(Hash)
      proof = nil
      attempts = nil
      reviewer = nil
      if exact_keys?(entry, HARNESS_RECORD_FIELDS)
        proof = entry['proof']
        attempts = entry['attempts']
        reviewer = entry['reviewer']
      elsif exact_keys?(entry, REVIEW_FIELDS)
        invalid! unless entry['format'].is_a?(Integer) && entry['format'] == FORMAT
        embedded = entry['build']
        validate_build!(embedded)
        if embedded['revision'] != parent_build['revision']
          fail!(76, 'another_revision', 'another revision', 'rerun on the current revision')
        end
        unless embedded == parent_build
          fail!(76, 'another_build', 'another build', 'run the proof for this build')
        end
        proof = entry['proof']
        attempts = entry['attempts']
        reviewer = entry['reviewer']
      elsif entry.key?('class') && entry.key?('attempts') && entry.key?('reviewer') &&
            (entry.keys - PROOF_FIELDS - %w[attempts reviewer]).empty?
        attempts = entry['attempts']
        reviewer = entry['reviewer']
        proof = entry.reject { |key, _| %w[attempts reviewer].include?(key) }
      elsif (entry.keys - PROOF_FIELDS).empty? && entry.key?('class') &&
            default_attempts && default_reviewer
        proof = entry
        attempts = default_attempts
        reviewer = default_reviewer
      else
        invalid!
      end
      if proof.is_a?(Hash) && (proof['crashed'] == true || proof['exit'] == 70 || proof['exit'] == 66)
        fail!(66, 'missing_harness_evidence', 'missing harness evidence',
              'run the missing harness proof for this build')
      end
      validate_proof_shape!(proof)
      validate_attempts!(attempts)
      invalid! unless text?(reviewer)
      [proof, attempts, reviewer]
    end

    def self.check_matrix(doc, head: nil, build_digest: nil, diff_digest: nil)
      invalid! unless doc.is_a?(Hash) && exact_keys?(doc, MATRIX_FIELDS)
      invalid! unless doc['format'].is_a?(Integer) && doc['format'] == FORMAT
      builds = doc['builds']
      invalid! unless builds.is_a?(Array) && !builds.empty?

      seen = {}
      proofs_count = 0
      builds.each do |entry|
        build, proofs_value, default_attempts, default_reviewer = extract_matrix_build!(entry)
        validate_build!(build)
        if head && build['revision'] != head
          fail!(76, 'another_revision', 'another revision', 'rerun on the current revision')
        end
        if build_digest && build['digest'] != build_digest
          fail!(76, 'another_build', 'another build', 'run the proof for this build')
        end
        key = [build['revision'], build['digest'], build['environment']]
        if seen[key]
          fail!(66, 'evidence_gap_or_replay', 'evidence gap or replay', 'rerun missing cases once')
        end
        seen[key] = true

        entries = normalize_proofs!(proofs_value)
        missing = HARNESSES.select { |name| !entries.key?(name) || entries[name].nil? || entries[name] == {} }
        unless missing.empty?
          fail!(66, 'missing_harness_evidence', 'missing harness evidence',
                'run the missing harness proof for this build')
        end

        digests = []
        HARNESSES.each do |harness|
          proof, attempts, reviewer = harness_record!(entries[harness], build,
                                                       default_attempts, default_reviewer)
          check_proof_semantics!(build, proof, attempts, reviewer, head: head, build_digest: build_digest,
                                 diff_digest: diff_digest, require_caught: true, harness: harness)
          digests << diff_digest_value(proof)
          proofs_count += 1
        end
        if digests.uniq.size != 1
          fail!(76, 'diff_comparison', 'diff comparison', 'compare the diff')
        end
      end

      {
        'format' => FORMAT,
        'program' => 'ug-evidence',
        'command' => 'matrix',
        'ok' => true,
        'state' => 'ok',
        'builds' => builds.size,
        'harnesses' => HARNESSES.size,
        'proofs' => proofs_count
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
        JSON.parse(text, object_class: StrictHash, allow_duplicate_key: false)
      rescue JSON::ParserError
        invalid!
      end
    end
  end
end
