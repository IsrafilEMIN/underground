require 'base64'
require 'digest'
require 'fileutils'
require 'json'
require 'rbconfig'
require 'tmpdir'
require_relative 'paths'
require_relative 'schema'
require_relative 'sync'
require_relative 'transaction'
require_relative 'tools'
require_relative 'links'
require_relative 'services'

module UG
  class Places
    IDENT_RE = /\A[a-z_][a-z0-9_-]{0,30}\z/.freeze
    SYSTEM_USERS = %w[root daemon nobody operator].freeze
    CHMOD_BIN = '/bin/chmod'.freeze
    LS_BIN = '/bin/ls'.freeze
    VERSION_RE = /\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/.freeze
    KEY_RE = /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/.freeze
    REPO_GRANT_TOP_FIELDS = %w[secret_grants grants secrets keys key_grants audience consumers access].freeze
    REPO_OVERRIDE_FIELDS = %w[security_rules rules overrides override].freeze
    REPO_GRANT_ENTRY_FIELDS = %w[audience consumer consumers grant grants secret secrets key key_name access mediated as add_key].freeze
    MIN_SECRET_SCAN = 8
    DATA_ROOTS = { 'state' => '.local/state/ug-data/', 'cache' => '.cache/ug-data/' }.freeze
    CONTROL_RE = /[\x00-\x1f\x7f]/.freeze
    PRINTABLE_RE = /\A[^\x00-\x1f\x7f]+\z/.freeze
    KEYS_DIR = 'keys'.freeze
    MANIFEST_DIR = 'places'.freeze
    SERVICES_DIR = 'services'.freeze
    COMMITS_DIR = 'commits'.freeze
    PRIOR_SECONDS = 30 * 24 * 60 * 60
    APPROVAL_FILE = 'withdrawal-approval.json'.freeze
    JOURNAL_FILE = 'withdrawal-journal.json'.freeze
    JOURNAL_PHASES = %w[prepared links keys manifest owner services target switched cleanup].freeze
    JOURNAL_MAX = 16 * 1024 * 1024
    WITHDRAWAL_TABLE = {
      'format' => { type: :integer, value: 1, required: true },
      'plan_id' => { type: :string, pattern: /\A[0-9a-f]{64}\z/, required: true },
      'removals' => {
        type: :array, required: true, unique: true,
        of: { type: :string, pattern: /\A(?:place|service|tool):[^\x00-\x1f\x7f]{1,500}\z/ }
      },
      'missing' => {
        type: :array, required: true, unique: true,
        of: { type: :string, pattern: /\A(?:places\.yml|services\.yml)\z/ }
      },
      'dependents' => { type: :array, max: 0, required: true },
      'source_id' => { type: :string, pattern: /\A[0-9a-f]{64}\z/, required: true },
      'branch' => { type: :string, allow_nil: true },
      'active' => { type: :string, pattern: COMMIT_RE, allow_nil: true },
      'candidate' => { type: :string, pattern: /\A[0-9a-f]{64}\z/, required: true },
      'installation' => { type: :string, pattern: ->(v) { !v.empty? }, required: true }
    }.freeze
    BASE64_RE = /\A(?:[A-Za-z0-9+\/]{4})*(?:[A-Za-z0-9+\/]{2}==|[A-Za-z0-9+\/]{3}=)?\z/.freeze
    RECOVERY_TABLE = {
      'stateless' => { type: :array, of: { type: :string } },
      'trial' => { type: :map, key: { type: :string }, values: { type: :string, pattern: ->(v) { Paths.plain_relative?(v) } } },
      'external' => {
        type: :map, key: { type: :string },
        values: { type: :string, allow_nil: true, pattern: ->(v) { v.empty? || Paths.plain_relative?(v) } }
      },
      'shared' => { type: :array, of: { type: :array, min: 2, of: { type: :string } } },
      'dependencies' => { type: :map, key: { type: :string }, values: { type: :array, of: { type: :string } } }
    }.freeze

    attr_reader :tools_info

    class Writable
      KINDS = DATA_ROOTS.keys.freeze
      MAX_PATH = 4096
      TOOL_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze

      def self.unsafe!(text, action = 'fix what the message names; nothing was changed')
        raise UG::Error.new(77, 'places-unsafe', text, action)
      end

      def self.parent_unsafe!
        unsafe!('data parent not trusted', 'use a plain folder owned by the account without group or other write access')
      end

      def self.subdir_unsafe!
        unsafe!('data path outside assigned subdir', 'use the declared narrow data subdir')
      end

      def self.write_outside!
        unsafe!('write path is outside the declared data directories',
                'declare a separate state or cache directory for this tool and keep writes inside it')
      end

      def self.protected_path!
        unsafe!('write path overlaps a protected path', 'keep writes out of protected paths')
      end

      def self.empty_doc
        { 'state' => [], 'cache' => [], 'writes' => [] }
      end

      def self.normalize(doc)
        doc = {} unless doc.is_a?(Hash)
        {
          'state' => doc['state'].is_a?(Array) ? doc['state'] : [],
          'cache' => doc['cache'].is_a?(Array) ? doc['cache'] : [],
          'writes' => doc['writes'].is_a?(Array) ? doc['writes'] : []
        }
      end

      def self.tool_for(kind, path)
        root = DATA_ROOTS[kind]
        return nil unless root && path.is_a?(String) && path.start_with?(root)
        tool, child = path[root.length..-1].split('/', 2)
        tool && TOOL_RE =~ tool && child && !child.empty? ? tool : nil
      end

      def self.empty?(doc)
        d = normalize(doc)
        d['state'].empty? && d['cache'].empty? && d['writes'].empty?
      end

      def self.report(doc)
        d = normalize(doc)
        writes = d['writes'].select { |w| w.is_a?(Hash) }.map do |w|
          { 'tool' => w['tool'].to_s, 'kind' => w['kind'].to_s, 'path' => w['path'].to_s }
        end
        {
          'state' => d['state'].grep(String).sort,
          'cache' => d['cache'].grep(String).sort,
          'writes' => writes.sort_by { |w| [w['tool'], w['kind'], w['path']] }
        }
      end

      WRITE_FIELDS = {
        'tool' => { type: :string, pattern: TOOL_RE, required: true },
        'kind' => { type: :string, pattern: ->(v) { KINDS.include?(v) }, required: true },
        'path' => { type: :string, pattern: ->(v) { Paths.plain_relative?(v) }, required: true }
      }.freeze
      DOC_FIELDS = {
        'state' => { type: :array, of: { type: :string, pattern: ->(v) { Paths.plain_relative?(v) && tool_for('state', v) } } },
        'cache' => { type: :array, of: { type: :string, pattern: ->(v) { Paths.plain_relative?(v) && tool_for('cache', v) } } },
        'writes' => { type: :array, of: { type: :map, fields: WRITE_FIELDS } }
      }.freeze

      def self.load(raw)
        return empty_doc if raw.nil?
        begin
          Schema.check(raw, DOC_FIELDS)
        rescue UG::Schema::Invalid
          raise UG::Error.new(78, 'places-invalid', 'the places manifest holds invalid writable data', 'run ug-sync again')
        end
        {
          'state' => (raw['state'] || []).dup,
          'cache' => (raw['cache'] || []).dup,
          'writes' => (raw['writes'] || []).map { |w| { 'tool' => w['tool'], 'kind' => w['kind'], 'path' => w['path'] } }
        }
      end

      def self.overlap_any?(path, others)
        folded = Paths.fold(path)
        Array(others).any? { |other| other.is_a?(String) && !other.empty? && Paths.overlap?(folded, Paths.fold(other)) }
      end

      def self.validate_lexical!(doc, protected: [])
        d = normalize(doc)
        protected_list = Array(protected).select { |p| p.is_a?(String) }
        overlap = lambda do |path|
          protected_path! if overlap_any?(path, protected_list)
        end
        KINDS.each do |kind|
          subdir_unsafe! unless d[kind].is_a?(Array)
          d[kind].each do |path|
            subdir_unsafe! unless Paths.plain_relative?(path) && tool_for(kind, path)
            overlap.call(path)
          end
        end
        write_outside! unless d['writes'].is_a?(Array)
        d['writes'].each do |write|
          valid = write.is_a?(Hash) && write.size == 3 && KINDS.include?(write['kind']) &&
                  write['tool'].is_a?(String) && TOOL_RE =~ write['tool'] && Paths.plain_relative?(write['path'])
          write_outside! unless valid
          roots = d[write['kind']].select { |root| tool_for(write['kind'], root) == write['tool'] }
          write_outside! unless roots.any? { |root| Paths.under?(write['path'], root) }
          overlap.call(write['path'])
        end
        report(d)
      end

      def initialize(doc, home:, protected: [], protected_roots: [], uid: nil)
        @home = home.is_a?(String) && home.length > 1 && home.end_with?('/') ? home[0...-1] : home
        self.class.parent_unsafe! unless Paths.plain_absolute?(@home)
        @doc = self.class.normalize(doc)
        @protected = Array(protected).select { |p| p.is_a?(String) && !p.empty? }
        @protected_roots = Array(protected_roots).select { |p| p.is_a?(String) && p.start_with?('/') }.map do |root|
          root.end_with?('/') && root.length > 1 ? root[0...-1] : root
        end
        @uid = uid
        @real_home = nil
      end

      def check_write!(tool, kind, path)
        self.class.write_outside! unless kind.is_a?(String) && KINDS.include?(kind) && tool.is_a?(String) && TOOL_RE =~ tool
        rel = relative_candidate(path)
        roots = @doc[kind].select { |root| Paths.plain_relative?(root) && self.class.tool_for(kind, root) == tool }
        self.class.write_outside! unless roots.any? { |root| Paths.under?(rel, root) }
        self.class.protected_path! if protected_overlap?(rel)
        check_home!
        check_absolute_protection!(rel)
        walk_disk!(rel, false)
        { 'ok' => true, 'tool' => tool, 'kind' => kind, 'path' => rel }
      end

      def validate_layout!(tools: nil)
        filter = tools.nil? ? nil : Array(tools).map(&:to_s)
        out = { 'state' => [], 'cache' => [], 'writes' => [] }
        KINDS.each do |kind|
          @doc[kind].each do |path|
            tool = self.class.tool_for(kind, path)
            next if filter && tool && !filter.include?(tool)
            self.class.subdir_unsafe! unless Paths.plain_relative?(path) && tool
            self.class.unsafe!('write path overlaps a protected path', 'keep writes out of protected paths') if protected_overlap?(path)
            out[kind] << path
          end
        end
        writes = @doc['writes'].reject do |write|
          filter && write.is_a?(Hash) && write['tool'].is_a?(String) && !filter.include?(write['tool'])
        end
        check_home! if !writes.empty? || KINDS.any? { |kind| !out[kind].empty? }
        KINDS.each do |kind|
          out[kind].each do |rel|
            check_absolute_protection!(rel)
            walk_disk!(rel, true)
          end
        end
        writes.each do |write|
          tool = write.is_a?(Hash) ? write['tool'] : nil
          kind = write.is_a?(Hash) ? write['kind'] : nil
          path = write.is_a?(Hash) ? write['path'] : nil
          res = check_write!(tool, kind, path)
          out['writes'] << { 'tool' => res['tool'], 'kind' => res['kind'], 'path' => res['path'] }
        end
        check_data_boundaries!
        out['state'].sort!
        out['cache'].sort!
        out['writes'].sort_by! { |w| [w['tool'], w['kind'], w['path']] }
        out
      end

      private

      def relative_candidate(path)
        self.class.subdir_unsafe! unless path.is_a?(String) && !path.empty? && path.bytesize <= MAX_PATH && PRINTABLE_RE =~ path
        if path.start_with?('/')
          self.class.subdir_unsafe! unless path == @home || path.start_with?(@home + '/')
          rel = path == @home ? '' : path[(@home.length + 1)..-1]
        else
          rel = path
        end
        problem = Paths.relative_problem(rel)
        self.class.subdir_unsafe! if problem == :shape
        self.class.write_outside! if problem
        rel
      end

      def protected_overlap?(rel)
        self.class.overlap_any?(rel, @protected)
      end

      def protected_roots_with_real
        @protected_roots.map { |root| [root, Paths.real_path(root) || root] }
      end

      def check_absolute_protection!(rel)
        paths = [File.join(@home, rel)]
        paths << File.join(@real_home, rel) if @real_home
        paths.each do |path|
          protected_roots_with_real.each do |lexical, real|
            if Paths.overlap?(path, lexical) || Paths.overlap?(path, real)
              self.class.protected_path!
            end
          end
        end
      end

      def check_home!
        bad = Paths.dir_problem(@home, lstat_path(@home), uids: @uid ? [@uid] : nil, mask: 0o022)
        @real_home = bad ? nil : Paths.real_path(@home)
        self.class.parent_unsafe! unless bad.nil? && @real_home
      end

      def check_owner_mode!(st)
        self.class.parent_unsafe! unless (@uid.nil? || st.uid == @uid) && (st.mode & 0o022) == 0
      end

      def lstat_path(path)
        Files.lstat(path)
      rescue SystemCallError
        self.class.parent_unsafe!
      end

      def walk_disk!(rel, for_root)
        cur = @home
        existing = []
        parts = rel.split('/')
        parts.each_with_index do |part, index|
          cur = File.join(cur, part)
          final = index == parts.length - 1
          st = lstat_path(cur)
          if st.nil?
            verify_existing!(existing) unless existing.empty?
            return
          end
          self.class.subdir_unsafe! if st.symlink?
          if st.directory?
            check_owner_mode!(st)
          elsif !final || for_root
            self.class.parent_unsafe!
          end
          existing << part
        end
        verify_existing!(existing)
      end

      def verify_existing!(existing)
        path = File.join(@home, *existing)
        real = Paths.real_path(path)
        self.class.parent_unsafe! unless real
        self.class.subdir_unsafe! if @real_home && real != File.join(@real_home, *existing)
        protected_roots_with_real.each do |lexical, root_real|
          if Paths.under?(path, lexical) || Paths.under?(real, root_real)
            self.class.protected_path!
          end
        end
      end

      def check_data_boundaries!
        KINDS.each do |kind|
          @doc[kind].map { |rel| self.class.tool_for(kind, rel) }.compact.uniq.each do |tool|
            rel_root = "#{DATA_ROOTS[kind]}#{tool}"
            root = File.join(@home, rel_root)
            st = lstat_path(root)
            next unless st
            self.class.parent_unsafe! unless Paths.dir_problem(root, st, uids: nil).nil?
            walk_data_boundary!(root, rel_root)
          end
        end
      end

      def walk_data_boundary!(root, rel_root)
        error = lambda do |reason, path, _st|
          child_rel = path == root ? rel_root : "#{rel_root}/#{path.delete_prefix("#{root}/")}"
          case reason
          when :link
            self.class.unsafe!("symlink in the data boundary at #{child_rel}; replace it with a real path")
          when :special
            self.class.unsafe!("#{child_rel} is not a plain file or folder")
          when :hardlink
            self.class.unsafe!("#{child_rel} is a hard link")
          else
            self.class.parent_unsafe!
          end
        end
        Paths.walk(root, hardlink: true, error: error) do |child_rel, _path, st|
          self.class.unsafe!("executable in data boundary: #{rel_root}/#{child_rel}") if st.file? && (st.mode & 0o111) != 0
        end
      rescue SystemCallError
        self.class.parent_unsafe!
      end
    end

    def initialize(config, data, store)
      settings_error!('host settings must be a map') unless config.is_a?(Hash)
      account = config['account']
      settings_error!('account settings are missing') unless account.is_a?(Hash)
      @config = config
      @agent = account['name']
      @owner = account['owner']
      [@agent, @owner].each do |name|
        unless name.is_a?(String) && IDENT_RE =~ name && !SYSTEM_USERS.include?(name)
          settings_error!('account.name and account.owner must be plain lower-case account names')
        end
      end
      @root = absolute_path(account['folder'], 'account.folder')
      @data = absolute_path(data, 'data folder')
      @store = absolute_path(store, 'config store')
      @key_dir = config['key_dir'].nil? ? nil : absolute_path(config['key_dir'], 'key_dir')
      @secret_grants = UG.secret_grants(config)
      @validators = UG.validators(config)
      @security_rules = []
      if config.key?('security_rules')
        raw_rules = config['security_rules']
        settings_error!('host security_rules must be a list of home paths') unless raw_rules.is_a?(Array)
        raw_rules.each do |rule_path|
          settings_error!('host security_rules must be plain home-relative paths') unless relative_name?(rule_path)
        end
        @security_rules = raw_rules.uniq
      end
      @owner_secret_names = config['secrets'].is_a?(Hash) ? config['secrets'].keys.select { |k| k.is_a?(String) } : []
      @secret_state = nil
      @previous_had_tools = @previous_wish_pending = @had_tools = @had_places = @had_services = @wish_pending = false
      @tree_hash = @real_commit = nil
      @recovered = false
      @tools_info = { present: false, list: [], needed: false }
      @tools_manifest = []
    end

    def self.approval_path(data)
      File.join(data.to_s, APPROVAL_FILE)
    end

    def self.journal_path(data)
      File.join(data.to_s, JOURNAL_FILE)
    end

    def self.withdrawal_doc?(doc)
      Schema.valid?(doc, WITHDRAWAL_TABLE, allow_extra: true) && (!doc['removals'].empty? || !doc['missing'].empty?)
    end

    def self.withdrawal_unsafe!(text)
      raise Error.new(77, 'withdrawal-unsafe', text, 'fix what the message names')
    end

    def self.write_approval(data, withdrawal, now: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'))
      unless withdrawal_doc?(withdrawal)
        raise Error.new(78, 'withdrawal', 'withdrawal plan is not valid', 'run ug-sync --check again')
      end
      dir = data.to_s
      st = begin
        Files.lstat(dir)
      rescue SystemCallError
        nil
      end
      unless st && Paths.dir_problem(dir, st, uids: [Process.euid], mode: 0o700).nil?
        raise Error.new(77, 'withdrawal-unsafe', 'the owner data folder is missing or unsafe', 'check the installation')
      end
      path = approval_path(dir)
      existing = begin
        Files.lstat(path)
      rescue SystemCallError
        withdrawal_unsafe!('the withdrawal approval path cannot be read')
      end
      if existing && Paths.file_problem(path, existing, uid: Process.euid)
        withdrawal_unsafe!('the withdrawal approval is not a plain owner file')
      end
      doc = withdrawal.merge('approved_at' => now)
      Files.write(path, JSON.generate(doc) + "\n", 0o600)
      doc
    end

    def self.read_approval(data)
      path = approval_path(data)
      st = begin
        Files.lstat(path)
      rescue SystemCallError
        withdrawal_unsafe!('the withdrawal approval path cannot be read')
      end
      return nil unless st
      if Paths.file_problem(path, st, uid: Process.euid, mode: 0o600, max: 65_536)
        withdrawal_unsafe!('the withdrawal approval is not a plain owner file')
      end
      raw = File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(65_537) }
      doc = raw.is_a?(String) && raw.bytesize <= 65_536 ? JSON.parse(raw) : nil
      withdrawal_unsafe!('the withdrawal approval is not valid') unless withdrawal_doc?(doc)
      doc
    rescue JSON::ParserError
      withdrawal_unsafe!('the withdrawal approval is not valid')
    end

    def self.remove_approval(data)
      path = approval_path(data)
      st = Files.lstat(path)
      File.unlink(path) if st && st.file? && !st.symlink?
    end

    def self.approve_withdrawal(data, preview_json, plan_id)
      doc = JSON.parse(preview_json.to_s)
      if doc.is_a?(Hash) && doc.key?('code') && !doc.key?('withdrawal')
        raise Error.new(doc['code'].to_i, doc['id'].to_s, doc['text'].to_s, doc['do'].to_s)
      end
      w = doc.is_a?(Hash) ? doc['withdrawal'] : nil
      missing_files = w.is_a?(Hash) && w['missing'].is_a?(Array) ? w['missing'] : []
      unless w.is_a?(Hash) && ((w['removals'].is_a?(Array) && !w['removals'].empty?) ||
             missing_files.any? { |m| %w[places.yml services.yml].include?(m) })
        raise Error.new(2, 'withdrawal', 'nothing to withdraw', 'this candidate removes nothing')
      end
      unless w['plan_id'] == plan_id
        raise Error.new(78, 'withdrawal', 'withdrawal not approved',
                        'record explicit owner withdrawal with the previewed plan id')
      end
      unless w['dependents'].is_a?(Array) && w['dependents'].empty?
        raise Error.new(2, 'withdrawal-dependent', 'dependent items remain', 'remove dependents with owner approval')
      end
      write_approval(data, w)
    end

    def deliver(dir, commit, check: false)
      check = check ? true : false
      commit = commit.to_s
      settings_error!('the commit id is not a valid lowercase hex commit') unless COMMIT_RE =~ commit
      @real_commit = commit
      source = existing_directory(dir, 'source snapshot')
      validate_store!(false)
      @secret_state = UG::Secrets.reconcile!(@config, @data, check: check)
      UG::Secrets.remove_revoked_keys!(@store, @secret_state) unless check
      scan_config_for_secrets!
      scan_wish_for_secrets!
      current = current_commit
      check ? check_journal!(current) : reconcile_journal!(current)
      old_commit = current_commit
      old = load_manifest(old_commit)
      decl = read_declarations(source, old_commit, old)
      plan = plan_delivery(source, old_commit, old, decl, check)
      return plan[:preview] if check
      state = { stage: nil, key_snapshot: {}, journal_written: false, tx: nil, moved: [] }
      begin
        staged = stage_delivery(source, commit, old_commit, decl, plan, state)
        tx = switch_delivery(source, staged, plan, decl, state)
        result = { 'placed' => plan[:placed], 'held' => plan[:held], 'moved' => state[:moved] }
        result['writable'] = Writable.report(plan[:writable]) unless Writable.empty?(plan[:writable])
        result
      rescue StandardError
        failures = state[:tx] ? state[:tx].undo!(clear: state[:journal_written]) : []
        if !state[:key_snapshot].empty? && !(state[:tx] && state[:tx].done?('keys'))
          begin
            restore_keys!(state[:key_snapshot])
          rescue StandardError => error
            failures << error
          end
        end
        unless failures.empty?
          raise UG::Error.new(70, 'places-rollback', 'the places step failed and could not be rolled back',
                              'read the log and check the agent home links')
        end
        raise
      ensure
        FileUtils.rm_rf(state[:stage]) if state[:stage] && Files.lstat(state[:stage])
      end
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(70, 'places-failed', 'the places step failed', 'read the log and fix the program')
    end

    def source_id(commit = nil)
      return nil if commit.nil? || commit.to_s.empty?
      load_manifest(active_commit!(commit))['source_id']
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(70, 'places-source-id', 'the source id could not be read', 'check the config store')
    end

    def source_commit(commit = nil)
      return nil if commit.nil? || commit.to_s.empty?
      load_manifest(active_commit!(commit))['real_commit']
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(70, 'places-source-commit', 'the source commit could not be read', 'check the config store')
    end

    def clear_wish_pending
      target = current_commit
      return if target.nil?
      path = manifest_path(target)
      st = Files.lstat(path)
      return unless st && Paths.file_problem(path, st, uid: Process.euid).nil?
      doc = JSON.parse(File.open(path, 'rb') { |f| f.read })
      return unless doc.is_a?(Hash) && doc['wish_pending'] == true
      doc['wish_pending'] = false
      Files.write(path, JSON.generate(doc), 0o600)
    rescue UG::Error, SystemCallError, JSON::ParserError
      nil
    end

    def recover!
      validate_store!(false)
      current = current_commit
      reconcile_journal!(current)
      current
    end

    def recovered?
      @recovered == true
    end

    def check_recovery!
      validate_store!(false)
      check_journal!(current_commit)
    end

    private

    def read_declarations(source, old_commit, old)
      @previous_had_tools = old['had_tools'] == true
      @previous_wish_pending = old['wish_pending'] == true
      places_path = File.join(source, 'places.yml')
      services_path = File.join(source, 'services.yml')
      tools_path = File.join(source, 'tools.yml')
      places_st = Files.lstat(places_path)
      services_st = Files.lstat(services_path)
      tools_st = Files.lstat(tools_path)
      @had_places = !places_st.nil?
      @had_services = !services_st.nil?
      tools_missing = tools_st.nil? &&
                      (@previous_had_tools || @previous_wish_pending ||
                       Files.exist?(File.join(@root, 'wish', 'tools.json')))
      if old_commit.nil? && places_st.nil? && services_st.nil? && tools_st.nil?
        raise Error.new(78, 'source-root', 'required root missing', 'push required declarations')
      end
      old_services, old_services_present = load_old_services(old_commit)
      tools = parse_tools(source)
      @had_tools = @tools_info[:present]
      @wish_pending = !@tools_info[:present] && @tools_info[:needed]
      @tools_manifest = @tools_info[:list].map do |entry|
        {
          'name' => entry['name'], 'version' => entry['version'],
          'state' => entry['state'] || 'active',
          'request' => Digest::SHA256.hexdigest(JSON.generate(entry))
        }
      end
      old_tools = Array(old['tools'])
      if old_tools.empty? && (wish_pair = UG::Tools.read_wish(@root)).is_a?(Array) &&
         wish_pair[0].is_a?(Hash) && wish_pair[0]['tools'].is_a?(Array)
        old_tools = wish_pair[0]['tools'].select { |e| e.is_a?(Hash) && e['name'].is_a?(String) }.map do |entry|
          { 'name' => entry['name'], 'version' => entry['version'], 'state' => entry['state'] || 'active' }
        end
      end
      manifest = parse_places(source, tools)
      entries = manifest[:entries]
      owner_only = manifest[:owner_only]
      recovery_files = manifest[:recovery_files] || []
      services = UG::Services.parse_services(source, tools, owner_only)
      tool_dependents = tool_dependents_for(@tools_info[:list], entries, services)
      owner_real = owner_only_realpaths(source, owner_only)
      scan_source_for_secrets!(source, recovery_files, owner_only)
      check_grants_outside_source!(source)
      old_places_expected = old['had_places'] == true || !old['links'].empty? || !old['keys'].empty? ||
                            !old['placements'].empty?
      missing = []
      missing << 'places.yml' if places_st.nil? && old_places_expected
      old_services_expected = old['had_services'] == true || !old_services.empty?
      services_history_unknown = !old_commit.nil? && !old_services_present && old['had_services'] != false
      if services_history_unknown && services_st
        message = old['had_services'] == true ? 'the previous services manifest is missing' : 'service history is unknown'
        settings_error!(message, 'restore the previous services manifest before delivering')
      end
      missing << 'services.yml' if services_st.nil? && (old_services_expected || services_history_unknown)
      missing << 'tools.yml' if tools_missing
      old_tool_map = {}
      old_tools.each { |entry| old_tool_map[entry['name']] = entry if entry.is_a?(Hash) && entry['name'].is_a?(String) }
      tool_removals = @tools_info[:list].select do |entry|
        next false unless entry['state'] == 'absent'
        previous = old_tool_map[entry['name']]
        (previous.nil? ? nil : (previous['state'] || 'active')) != 'absent'
      end.map { |entry| "tool:#{entry['name']}" }
      { old_links: old['links'], old_keys: old['keys'], old_drop: old['drop'], entries: entries, owner_only: owner_only,
        recovery_files: recovery_files, owner_real: owner_real, services: services, writable: manifest[:writable],
        tool_dependents: tool_dependents, tool_removals: tool_removals, old_tools: old_tools,
        old_services: old_services, missing: missing, tools: tools }
    end

    def plan_delivery(source, old_commit, old, decl, check)
      entries = decl[:entries]
      owner_only = decl[:owner_only]
      services = decl[:services]
      tool_dependents = decl[:tool_dependents]
      unless check
        tool_dependents.each do |tool_name, deps|
          unless deps.empty?
            raise UG::Error.new(2, 'tool-dependents', "tool #{tool_name} is in use by #{deps.join(', ')}",
                                'remove or change the dependent places or services first')
          end
        end
      end
      groups = group_entries(entries)
      validate_store_groups!(groups)
      validate_sources!(source, groups, owner_only, decl[:owner_real])
      plans = plan_groups(groups)
      resolve_placements!(plans, old['placements'], decl[:old_links], decl[:old_keys])
      new_links = build_links(plans, decl[:old_links])
      writable_doc = decl[:writable]
      protected_paths = entries.map { |entry| entry[:to] }.compact | new_links.keys | @security_rules
      writable = declared_writable_paths(writable_doc)
      unless writable.empty?
        check_path_set!(writable + protected_paths,
                        'places.yml: writable and protected paths must be separate: not an owner config file',
                        false, 'place it from the owner config repository')
      end
      Writable.validate_lexical!(writable_doc, protected: protected_paths) unless Writable.empty?(writable_doc)
      entries.each do |entry|
        folded = entry[:to].is_a?(String) ? fold_path(entry[:to]) : nil
        next unless folded && DATA_ROOTS.each_key.any? { |kind| folded.start_with?(DATA_ROOTS[kind]) }
        unsafe!('places.yml: a managed setting cannot be placed in writable state', 'keep managed settings out of writable state folders')
      end
      placements = build_placements(plans)
      withdrawal = build_withdrawal(source, old_commit, old, decl[:old_services], services, placements,
                                    decl[:missing], decl[:tool_removals], tool_dependents)
      placed_names = plans.reject { |p| p[:held] }.flat_map { |p| p[:entries].map { |e| entry_name(e) } }.sort.uniq
      held_names = plans.select { |p| p[:held] }.flat_map { |p| p[:entries].map { |e| entry_name(e) } }.sort.uniq
      if check
        call_links(decl[:old_links], new_links, true)
        preview_dependents = tool_dependents_for(@tools_info[:list], entries, services, all: true)
        result = { 'placed' => placed_names, 'held' => held_names, 'moved' => [],
                   'tools' => tool_lifecycle_preview(@tools_info[:list], decl[:old_tools], preview_dependents) }
        result.merge!('withdrawal' => withdrawal, 'removals' => withdrawal['removals'], 'plan_id' => withdrawal['plan_id']) if withdrawal
        return { preview: result }
      end
      approved_withdrawal = false
      if withdrawal
        removals = withdrawal['removals']
        raise Error.new(78, 'tools-missing', 'missing tools.yml', 'restore tools.yml') if decl[:missing].include?('tools.yml')
        missing_decls = decl[:missing] & %w[places.yml services.yml]
        approval = (!removals.empty? || missing_decls.any?) ? UG::Places.read_approval(@data) : nil
        approved = !approval.nil? && approval_matches?(approval, withdrawal)
        if missing_decls.any?
          unless approved
            missing = decl[:missing].include?('places.yml') ? 'places.yml' : 'services.yml'
            settings_error!("missing #{missing}", "restore #{missing} or approve withdrawal")
          end
          approved_withdrawal = true
        end
        if withdrawal['dependents'].any?
          raise Error.new(2, 'withdrawal-dependents', 'dependent items remain', 'remove dependents with owner approval')
        end
        if !removals.empty?
          unless approved
            if removals.any? { |removal| removal.is_a?(String) && removal.start_with?('tool:') }
              raise Error.new(2, 'confirmation', 'confirm the removal',
                              'confirm the removal with the previewed plan id')
            end
            raise Error.new(78, 'withdrawal', 'withdrawal not approved', 'record explicit owner withdrawal')
          end
          approved_withdrawal = true
        end
      end
      decl[:tool_removals].each do |removal|
        name = removal.sub(/\Atool:/, '')
        next unless UG::Tools.path_in_use?(UG::Tools.tool_dir(@root, name))
        raise Error.new(2, 'tool-in-use', "tool #{name} is in use", 'stop the consumer first')
      end
      preserved_keys = plans.select { |p| p[:held] }.flat_map { |p| p[:preserved] }
                            .select { |p| p['kind'] == 'key' }.map { |p| p['store'] }.uniq
      prepare_keys = {}
      plans.each do |plan|
        next unless plan[:kind] == :key && !plan[:held]
        UG::Secrets.ensure_not_revoked!(@data, plan[:name])
        prepare_keys[plan[:name]] = read_key(plan[:name])
      end
      keep_keys = (prepare_keys.keys + preserved_keys).sort.uniq
      keep_folds = keep_keys.map { |name| fold_path(name) }
      stale_keys = (decl[:old_keys] | decl[:old_drop]).reject { |name| keep_folds.include?(fold_path(name)) }.sort.uniq
      if old_commit && old['tree_hash'] &&
         (plans.any? { |plan| plan[:held] } || (old['real_commit'] && old_commit != old['real_commit']))
        current_hash = begin
          tree_digest(File.join(@store, old_commit))
        rescue SystemCallError
          settings_error!('the store already holds different content for this commit')
        end
        settings_error!('the store already holds different content for this commit') if current_hash != old['tree_hash']
      end
      { plans: plans, new_links: new_links, writable: writable_doc, placements: placements, protected_paths: protected_paths,
        withdrawal: withdrawal, approved_withdrawal: approved_withdrawal, prepare_keys: prepare_keys, keep_keys: keep_keys,
        stale_keys: stale_keys, placed: placed_names, held: held_names }
    end

    def stage_delivery(source, commit, old_commit, decl, plan, state)
      @tree_hash = nil
      validate_store!(true)
      legacy_release = false
      plans = plan[:plans]
      owner_only = decl[:owner_only]
      recovery_files = decl[:recovery_files]
      if plans.any? { |item| item[:held] }
        state[:stage] = build_stage!(source, plans, old_commit, owner_only, recovery_files)
        stage_hash = tree_digest(state[:stage])
        commit = Digest::SHA256.hexdigest("ug-generation\n#{@real_commit}\n#{stage_hash}")
        @tree_hash = stage_hash
      else
        commit = @real_commit
      end
      target = File.join(@store, commit)
      reuse = false
      if Files.lstat(target)
        check_plain_target!(target)
        if state[:stage]
          unless Paths.same_item?(state[:stage], target)
            settings_error!('the store already holds different content for this commit')
          end
          reuse = true
          drop_stage!(state)
        elsif plans.none? { |item| item[:requires] }
          check_stage_owner_only!(target, owner_only)
          unless target_matches_plans?(source, plans, target, recovery_files)
            settings_error!('the store already holds different content for this commit')
          end
          reuse = true
        else
          state[:stage] = build_stage!(source, plans, old_commit, owner_only, recovery_files)
          @tree_hash = tree_digest(state[:stage])
          unless Paths.same_item?(state[:stage], target)
            legacy_release = legacy_release?(commit, plans)
            unless legacy_release
              settings_error!('the store already holds different content for this commit')
            end
          end
          reuse = true
          drop_stage!(state) unless legacy_release
        end
      elsif state[:stage].nil?
        state[:stage] = build_stage!(source, plans, old_commit, owner_only, recovery_files)
      end
      if legacy_release
        commit = Digest::SHA256.hexdigest("ug-generation\n#{@real_commit}\n#{@tree_hash}")
        target = File.join(@store, commit)
        if Files.lstat(target)
          check_plain_target!(target)
          unless Paths.same_item?(state[:stage], target)
            settings_error!('the store already holds different content for this commit')
          end
          reuse = true
          drop_stage!(state)
        end
      end
      @tree_hash = tree_digest(state[:stage] || target) if @tree_hash.nil?
      validate_native_entries!(state[:stage] || target, plans, source)
      keys_dir = File.join(@store, KEYS_DIR)
      snapshot_keys!(keys_dir, plan[:stale_keys], plan[:prepare_keys].keys, state[:key_snapshot])
      mpath = manifest_path(commit)
      services_manifest_path = File.join(@data, SERVICES_DIR, "#{commit}.json")
      manifest_existed, manifest_old =
        backup_file!(mpath, 'the places manifest path is not a plain owner file')
      services_manifest_existed, services_manifest_old =
        backup_file!(services_manifest_path, 'the services manifest path is not a plain owner file')
      owner_copy_existed = Files.exist?(File.join(@data, COMMITS_DIR, commit))
      keys_before = state[:key_snapshot].transform_values do |bytes|
        bytes.nil? ? nil : Base64.strict_encode64(bytes)
      end
      delivered_plan = [old_commit, commit, plan[:new_links], plan[:keep_keys], plan[:stale_keys]]
      delivery_plan_id = Digest::SHA256.hexdigest(JSON.generate(['delivery', *delivered_plan]))
      journal = {
        'format' => 1,
        'kind' => plan[:approved_withdrawal] ? 'withdrawal' : 'delivery',
        'phase' => 'prepared',
        'plan_id' => plan[:approved_withdrawal] ? plan[:withdrawal]['plan_id'] : delivery_plan_id,
        'old' => old_commit,
        'new' => commit,
        'remove_approval' => plan[:approved_withdrawal] ? true : false,
        'removals' => plan[:withdrawal] ? plan[:withdrawal]['removals'] : [],
        'missing' => plan[:withdrawal] ? plan[:withdrawal]['missing'] : [],
        'old_links' => decl[:old_links] || {},
        'new_links' => plan[:new_links],
        'keep_keys' => plan[:keep_keys],
        'stale_keys' => plan[:stale_keys],
        'keys_before' => keys_before,
        'old_drop' => decl[:old_drop] || [],
        'target_reused' => reuse == true,
        'owner_copy_existed' => owner_copy_existed,
        'places_existed' => manifest_existed,
        'places_backup' => manifest_existed ? Base64.strict_encode64(manifest_old) : nil,
        'services_existed' => services_manifest_existed,
        'services_backup' => services_manifest_existed ? Base64.strict_encode64(services_manifest_old) : nil
      }
      {
        commit: commit, target: target, reuse: reuse, keys_dir: keys_dir, mpath: mpath,
        services_manifest_path: services_manifest_path, manifest_existed: manifest_existed,
        manifest_old: manifest_old, services_manifest_existed: services_manifest_existed,
        services_manifest_old: services_manifest_old, journal: journal
      }
    end

    def switch_delivery(source, staged, plan, decl, state)
      journal = staged[:journal]
      commit = staged[:commit]
      old_commit = journal['old']
      old_links = decl[:old_links]
      new_links = plan[:new_links]
      key_snapshot = state[:key_snapshot]
      prepare_keys = plan[:prepare_keys]
      tx = Transaction.new(
        journal: journal,
        write: ->(doc) { write_journal(doc) },
        advance: ->(doc, phase) { advance_journal!(doc, phase) },
        clear: -> { ignore_errors { clear_journal! } }
      )
      state[:tx] = tx
      tx.step('links', priority: 1,
              run: lambda do |_|
                UG::Secrets.record_grants!(@data, @secret_grants, prepare_keys.keys)
                make_link_readable(File.join(@store, 'current')) if old_commit
                state[:moved] = call_links(old_links, new_links, false)
              end,
              undo: ->(_) { call_links(new_links, old_links, false) })
      tx.step('keys', priority: 2,
              run: lambda do |_|
                ensure_keys_dir!(staged[:keys_dir])
                prepare_keys.keys.sort.each do |name|
                  UG::Secrets.ensure_not_revoked!(@data, name)
                  path = File.join(staged[:keys_dir], name)
                  unless key_snapshot[name] == prepare_keys[name] && key_acl_safe?(path)
                    write_key_file!(path, prepare_keys[name])
                  end
                end
              end,
              undo: ->(_) { restore_keys!(key_snapshot) unless key_snapshot.empty? })
      tx.step('manifest', priority: 3,
              run: lambda do |_|
                write_manifest!(staged[:mpath], commit, new_links, plan[:keep_keys],
                                plan[:stale_keys], plan[:placements], plan[:writable])
              end,
              undo: lambda do |_|
                restore_manifest_file!(staged[:mpath], staged[:manifest_existed],
                                       staged[:manifest_old], nil, 'places manifest')
              end)
      tx.step('owner', priority: 5,
              run: ->(_) { state[:copy_created] = stage_owner_only!(source, decl[:owner_only], commit) },
              undo: ->(_) { remove_owner_tree!(state[:copy_created], 'owner commit copy') })
      tx.step('services', priority: 4,
              run: lambda do |_|
                write_services_manifest!(staged[:services_manifest_path], commit, decl[:services],
                                         decl[:owner_only], decl[:tools], plan[:writable], plan[:protected_paths])
              end,
              undo: lambda do |_|
                restore_manifest_file!(staged[:services_manifest_path], staged[:services_manifest_existed],
                                       staged[:services_manifest_old], nil, 'services manifest')
              end)
      tx.step('target', priority: 6,
              run: lambda do |_|
                unless staged[:reuse]
                  File.rename(state[:stage], staged[:target])
                  state[:stage] = nil
                  state[:created_target] = staged[:target]
                end
              end,
              undo: ->(_) { remove_owner_tree!(state[:created_target], 'new commit folder') })
      tx.step('switched', priority: 0,
              run: ->(_) { switch_current(commit) },
              undo: ->(_) { switch_current(old_commit) })
      tx.step(run: ->(_) { verify_pair!(commit, plan[:plans]) })
      tx.step('cleanup', run: ->(_) { cleanup_delivery(staged, plan, decl, state) })
      tx.write_initial!
      state[:journal_written] = true
      tx.run!
      tx
    end

    def cleanup_delivery(staged, plan, decl, state)
      remove_stale_keys!(staged[:keys_dir], plan[:stale_keys])
      unless plan[:stale_keys].empty? && decl[:old_drop].empty?
        write_manifest!(staged[:mpath], staged[:commit], plan[:new_links], plan[:keep_keys], [],
                        plan[:placements], plan[:writable])
      end
      prune_commits(staged[:commit], [staged[:journal]['old']])
      ignore_errors { UG::Places.remove_approval(@data) } if plan[:approved_withdrawal]
      ignore_errors { clear_journal! }
      state[:journal_written] = false
      ignore_errors { prune_commits(staged[:commit]) }
    end

    def withdrawal_unsafe!(text)
      raise UG::Error.new(77, 'withdrawal-unsafe', text, 'fix what the message names')
    end

    def journal_invalid!
      withdrawal_unsafe!('the withdrawal journal is not valid')
    end

    def journal_bytes(value, max)
      journal_invalid! unless value.is_a?(String)
      bytes = begin
        Base64.strict_decode64(value)
      rescue ArgumentError
        journal_invalid!
      end
      journal_invalid! if bytes.bytesize > max
      bytes
    end

    def journal_table
      key_list = { type: :array, max: 10_000, unique_fold: true, required: true, of: { type: :string, pattern: KEY_RE } }
      link_map = { type: :map, max: 10_000, required: true, unique_fold: true, no_nested: true,
                   key: { type: :string, pattern: ->(v) { relative_name?(v) } },
                   values: { type: :string, pattern: ->(v) { valid_link_value?(v) } } }
      {
        'format' => { type: :integer, value: 1, required: true },
        'kind' => { type: :string, pattern: /\A(?:delivery|withdrawal)\z/, required: true },
        'phase' => { type: :string, pattern: ->(v) { JOURNAL_PHASES.include?(v) }, required: true },
        'plan_id' => { type: :string, pattern: /\A[0-9a-f]{64}\z/, required: true },
        'old' => { type: :string, pattern: COMMIT_RE, allow_nil: true, required: true },
        'new' => { type: :string, pattern: COMMIT_RE, required: true },
        'remove_approval' => { type: :boolean, required: true },
        'removals' => {
          type: :array, max: 10_000, unique: true, required: true,
          of: { type: :string, pattern: /\A(?:place|service|tool):[^\x00-\x1f\x7f]{1,500}\z/ }
        },
        'missing' => { type: :array, unique: true, required: true, of: { type: :string, pattern: /\A(?:places\.yml|services\.yml)\z/ } },
        'old_links' => link_map, 'new_links' => link_map,
        'keep_keys' => key_list, 'stale_keys' => key_list, 'old_drop' => key_list,
        'keys_before' => {
          type: :map, max: 10_000, required: true,
          key: { type: :string, pattern: KEY_RE },
          values: { type: :string, allow_nil: true, pattern: BASE64_RE }
        },
        'target_reused' => { type: :boolean, required: true }, 'owner_copy_existed' => { type: :boolean, required: true },
        'places_existed' => { type: :boolean, required: true },
        'places_backup' => { type: :string, allow_nil: true, pattern: BASE64_RE, required: true },
        'services_existed' => { type: :boolean, required: true },
        'services_backup' => { type: :string, allow_nil: true, pattern: BASE64_RE, required: true }
      }
    end

    def validate_journal_doc!(doc)
      begin
        Schema.check(doc, journal_table)
      rescue UG::Schema::Invalid
        journal_invalid!
      end
      allowed_keys = (doc['keep_keys'] + doc['stale_keys']).map { |name| fold_path(name) }
      doc['keys_before'].each do |name, value|
        journal_invalid! unless allowed_keys.include?(fold_path(name))
        journal_bytes(value, 4_194_304) unless value.nil?
      end
      [['places_existed', 'places_backup', 1_048_576], ['services_existed', 'services_backup', 2_097_152]].each do |existed, backup, max|
        doc[existed] ? journal_bytes(doc[backup], max) : (journal_invalid! unless doc[backup].nil?)
      end
      true
    end

    def read_journal(path)
      raw = read_owner_bytes!(path, 'withdrawal journal', JOURNAL_MAX, 0o600)
      return nil unless raw
      journal_invalid! unless raw.bytesize <= JOURNAL_MAX
      doc = begin
        JSON.parse(raw)
      rescue JSON::ParserError, EncodingError
        journal_invalid!
      end
      validate_journal_doc!(doc)
      doc
    end

    def validate_journal_consistency!(doc, current)
      unless current == doc['new'] || current == doc['old']
        withdrawal_unsafe!('the withdrawal journal does not match the active generation')
      end
      if doc['old'].nil?
        journal_invalid! unless doc['old_links'] == {}
      elsif doc['old'] != doc['new'] && current != doc['new']
        old_manifest = load_manifest(doc['old'])
        withdrawal_unsafe!('the withdrawal journal does not match the stored manifest') unless old_manifest['links'] == doc['old_links']
      end
      return unless doc['remove_approval']
      ast = lstat_or!(UG::Places.approval_path(@data)) { withdrawal_unsafe!('the withdrawal approval cannot be read') }
      return unless ast
      approval = UG::Places.read_approval(@data)
      unless approval['plan_id'] == doc['plan_id'] &&
             approval['removals'] == doc['removals'] && approval['missing'] == doc['missing']
        withdrawal_unsafe!('the withdrawal journal does not match the approval')
      end
    end

    def reconcile_journal!(old_commit)
      path = UG::Places.journal_path(@data)
      doc = read_journal(path)
      return unless doc
      @recovered = true
      current = current_commit
      withdrawal_unsafe!('the withdrawal journal does not match the active generation') unless old_commit.nil? || old_commit == current
      validate_journal_consistency!(doc, current)
      journal_finalize?(doc, current) ? finalize_journal!(doc) : rollback_journal!(doc)
    end

    def journal_finalize?(doc, current)
      current == doc['new'] && (doc['old'] != doc['new'] || %w[switched cleanup].include?(doc['phase']))
    end

    def check_journal!(old_commit)
      path = UG::Places.journal_path(@data)
      doc = read_journal(path)
      return unless doc
      current = current_commit
      withdrawal_unsafe!('the withdrawal journal does not match the active generation') unless old_commit.nil? || old_commit == current
      validate_journal_consistency!(doc, current)
    end

    def check_owner_file_path!(path, label)
      st = safe_lstat(path, "the #{label} cannot be read")
      return nil unless st
      withdrawal_unsafe!("the #{label} is not a plain owner file") if Paths.file_problem(path, st, uid: Process.euid, mode: 0o600)
      st
    end

    def remove_owner_file!(path, label)
      st = check_owner_file_path!(path, label)
      return if st.nil?
      File.unlink(path)
    rescue SystemCallError
      withdrawal_unsafe!("the #{label} cannot be removed")
    end

    def safe_lstat(path, text)
      Files.lstat(path)
    rescue SystemCallError
      withdrawal_unsafe!(text)
    end

    def lstat_or!(path, &block)
      Files.lstat(path)
    rescue SystemCallError
      block.call
    end

    def read_owner_bytes!(path, label, max, mode = nil)
      st = safe_lstat(path, "the #{label} cannot be read")
      return nil unless st
      if Paths.file_problem(path, st, uid: Process.euid, mode: mode, max: max)
        withdrawal_unsafe!("the #{label} is not a plain owner file")
      end
      begin
        File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(max + 1) }
      rescue SystemCallError
        withdrawal_unsafe!("the #{label} cannot be read")
      end
    end

    def restore_keys!(snapshot, state = nil)
      keys_dir = File.join(@store, KEYS_DIR)
      state ||= UG::Secrets.load_state(@data)
      keys_st = safe_lstat(keys_dir, 'the store keys path cannot be read')
      if keys_st
        unless Paths.dir_problem(keys_dir, keys_st, uids: [Process.euid]).nil?
          withdrawal_unsafe!('the store keys path is not a plain folder owned by the owner')
        end
      elsif snapshot.any? { |_name, bytes| !bytes.nil? }
        ensure_keys_dir!(keys_dir)
      end
      snapshot.each do |name, bytes|
        path = File.join(keys_dir, name)
        st = safe_lstat(path, 'a store key file cannot be read')
        withdrawal_unsafe!('a store key file is not a plain owner file') if st && Paths.file_problem(path, st, uid: Process.euid)
        if bytes.nil? || UG::Secrets.revoked?(state, name)
          File.unlink(path) if st
          next
        end
        next if st && (st.mode & 0o777) == 0o600 && key_acl_safe?(path) && File.open(path, 'rb') { |f| f.read } == bytes
        write_key_file!(path, bytes)
      end
    end

    def restore_manifest_file!(path, existed, bytes, max, label)
      st = safe_lstat(path, "the #{label} cannot be read")
      if existed
        withdrawal_unsafe!("the #{label} is not a plain owner file") if st && Paths.file_problem(path, st, uid: Process.euid)
        bytes = bytes.to_s.b
        journal_invalid! if max && bytes.bytesize > max
        return if st && (st.mode & 0o777) == 0o600 && File.open(path, 'rb') { |f| f.read } == bytes
        Files.write(path, bytes, 0o600)
      else
        return unless st
        withdrawal_unsafe!("the #{label} is not a plain owner file") if Paths.file_problem(path, st, uid: Process.euid)
        File.unlink(path)
      end
    end

    def remove_owner_tree!(path, label)
      return unless path
      st = safe_lstat(path, "the #{label} cannot be read")
      return unless st
      withdrawal_unsafe!("the #{label} is not a plain folder") unless Paths.dir_problem(path, st, uids: [Process.euid]).nil?
      FileUtils.rm_rf(path)
    end


    def backup_file!(path, text)
      st = Files.lstat(path)
      return [false, nil] unless st
      unsafe!(text) if Paths.file_problem(path, st, uid: Process.euid)
      [true, File.open(path, 'rb') { |f| f.read }]
    end

    def drop_stage!(state)
      FileUtils.rm_rf(state[:stage])
      state[:stage] = nil
    end

    def validate_journal_target_services!(commit)
      path = File.join(@data, SERVICES_DIR, "#{commit}.json")
      st = safe_lstat(path, 'the services manifest cannot be read')
      settings_error!('the services manifest for the current commit is missing') unless st
      unsafe!('the services manifest is not a plain owner file') if Paths.file_problem(path, st, uid: Process.euid, max: 2_097_152)
      doc = begin
        JSON.parse(File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(2_097_153) })
      rescue JSON::ParserError, SystemCallError
        settings_error!('the services manifest for the current commit is invalid')
      end
      valid = doc.is_a?(Hash) && doc['format'] == 1 && doc['commit'] == commit && doc['services'].is_a?(Array)
      settings_error!('the services manifest for the current commit is invalid') unless valid
    end

    def finalize_journal!(doc)
      commit = doc['new']
      target = File.join(@store, commit)
      tst = lstat_or!(target) { withdrawal_unsafe!('the withdrawal journal target cannot be read') }
      withdrawal_unsafe!('the withdrawal journal target is missing') unless tst
      withdrawal_unsafe!('the withdrawal journal target is not a plain folder') if Paths.dir_problem(target, tst, uids: [Process.euid])
      raw = nil
      load_manifest(commit, capture: ->(doc) { raw = doc })
      unless raw['links'] == doc['new_links'] && raw['keys'] == doc['keep_keys'].sort.uniq
        withdrawal_unsafe!('the withdrawal journal does not match the stored manifest')
      end
      drops = doc['stale_keys'].sort.uniq
      stored_drop = raw.key?('drop') ? raw['drop'] : []
      withdrawal_unsafe!('the withdrawal journal does not match the stored manifest') unless stored_drop == [] || stored_drop == drops
      validate_journal_target_services!(commit)
      check_owner_file_path!(UG::Places.approval_path(@data), 'withdrawal approval') if doc['remove_approval']
      keys_dir = File.join(@store, KEYS_DIR)
      tx = Transaction.new(clear: -> { clear_journal! })
      tx.step('links', finish: ->(_) { call_links(doc['old_links'], doc['new_links'], false) })
      tx.step('cleanup', finish: ->(_) {
        ensure_keys_dir!(keys_dir)
        remove_stale_keys!(keys_dir, doc['stale_keys'])
        if stored_drop != []
          raw['drop'] = []
          Files.write(manifest_path(commit), JSON.generate(raw), 0o600)
        end
        prune_commits(commit)
        remove_owner_file!(UG::Places.approval_path(@data), 'withdrawal approval') if doc['remove_approval']
      })
      tx.finish!
    end

    def rollback_journal!(doc)
      check_owner_file_path!(UG::Places.approval_path(@data), 'withdrawal approval') if doc['remove_approval']
      effective = UG::Secrets.reconcile!(@config, @data, check: true)
      keys = doc['keys_before'].transform_values { |value| value.nil? ? nil : journal_bytes(value, 4_194_304) }
      places_backup = doc['places_existed'] ? journal_bytes(doc['places_backup'], 1_048_576) : nil
      services_backup = doc['services_existed'] ? journal_bytes(doc['services_backup'], 2_097_152) : nil
      tx = Transaction.new(clear: -> { clear_journal! })
      tx.step('links', priority: 1,
              undo: ->(_) { call_links(doc['new_links'], doc['old_links'], false) })
      tx.step('keys', priority: 2, undo: ->(_) { restore_keys!(keys, effective) })
      tx.step('manifest', priority: 3,
              undo: lambda do |_|
                restore_manifest_file!(manifest_path(doc['new']), doc['places_existed'],
                                       places_backup, 1_048_576, 'places manifest')
              end)
      tx.step('services', priority: 4,
              undo: lambda do |_|
                restore_manifest_file!(File.join(@data, SERVICES_DIR, "#{doc['new']}.json"),
                                       doc['services_existed'], services_backup, 2_097_152,
                                       'services manifest')
              end)
      tx.step('owner', priority: 5,
              undo: lambda do |_|
                path = doc['owner_copy_existed'] ? nil : File.join(@data, COMMITS_DIR, doc['new'])
                remove_owner_tree!(path, 'owner commit copy')
              end)
      tx.step('target', priority: 6,
              undo: lambda do |_|
                path = doc['target_reused'] || doc['new'] == doc['old'] ? nil : File.join(@store, doc['new'])
                remove_owner_tree!(path, 'new commit folder')
              end)
      failures = tx.undo!(all: true, clear: true, fail_fast: true)
      raise failures.first unless failures.empty?
    end

    def load_old_services(old_commit)
      return [[], true] if old_commit.nil?
      path = File.join(@data, SERVICES_DIR, "#{old_commit}.json")
      st = lstat_or!(path) { unsafe!('the previous services manifest cannot be read') }
      return [[], false] unless st
      unsafe!('the previous services manifest is not a plain owner file') if Paths.file_problem(path, st, uid: Process.euid, max: 2_097_152)
      doc = JSON.parse(File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(2_097_153) })
      unless doc.is_a?(Hash) && doc['format'] == 1 && doc['services'].is_a?(Array)
        settings_error!('the previous services manifest is invalid')
      end
      [doc['services'].select { |s| s.is_a?(Hash) && s['name'].is_a?(String) }, true]
    rescue JSON::ParserError, SystemCallError
      settings_error!('the previous services manifest is invalid')
    end

    def placement_token(placement)
      return placement['to'] if placement['to']
      store = placement['store']
      return "key:#{store}" if placement['kind'] == 'key'
      store.is_a?(String) && store.start_with?('tool/') ? "tool:#{store[5..-1]}" : store
    end

    def build_withdrawal(source, old_commit, old, old_services, services, new_placements, missing,
                         tool_removals = [], tool_dependents = {})
      old_ids = old['placements'].map { |p| placement_token(p) }
      new_ids = new_placements.map { |p| placement_token(p) }
      old_names = old_services.map { |s| s['name'] }.uniq
      new_names = services.map { |s| s['name'] }.uniq
      removals = ((old_ids - new_ids).map { |t| "place:#{t}" } + (old_names - new_names).map { |n| "service:#{n}" }).uniq.sort
      removals = (removals + Array(tool_removals)).uniq.sort
      return nil if removals.empty? && missing.empty?
      dependents = (withdrawal_dependents(removals, old, services) +
                    tool_dependents.values.flatten).uniq.sort
      candidate = tree_digest(source)
      binding = {
        'format' => 1,
        'installation' => Digest::SHA256.hexdigest("#{@owner}:#{@agent}@#{@root}"),
        'branch' => @config['branch'],
        'source_id' => configured_source_id,
        'active' => old_commit, 'candidate' => candidate, 'removals' => removals,
        'missing' => missing
      }
      binding.merge('plan_id' => Digest::SHA256.hexdigest(JSON.generate(binding)),
                    'dependents' => dependents, 'missing' => missing)
    end

    def withdrawal_dependents(removals, old, services)
      stores = old['placements'].select do |p|
        removals.include?("place:#{placement_token(p)}") && p['kind'] == 'path' && p['store'].is_a?(String)
      end.map { |p| p['store'] }
      return [] if stores.empty?
      deps = []
      services.each do |svc|
        name = svc['name']
        next if removals.include?("service:#{name}")
        Array(svc['run']).each do |token|
          next unless token.is_a?(String)
          rel = token.start_with?('store:') ? token[6..-1] : (token.start_with?('source:') ? token[7..-1] : nil)
          next unless rel
          rel = rel.sub(%r{\A/+}, '')
          if stores.any? { |st| rel == st || rel.start_with?("#{st}/") }
            deps << "service:#{name}"
            break
          end
        end
      end
      deps.uniq.sort
    end

    def tool_dependents_for(tools_list, entries, services, all: false)
      dependents = {}
      Array(tools_list).each do |tool|
        next unless tool.is_a?(Hash)
        state = tool['state'] || 'active'
        next unless all || state == 'archived' || state == 'absent'
        name = tool['name']
        deps = []
        Array(entries).each do |entry|
          hit = entry[:tool_name] == name || (entry[:requires].is_a?(Hash) && entry[:requires][:name] == name)
          next unless hit
          token = entry[:to] || (entry[:kind] == :tool ? entry[:display_from] : entry[:from_rel])
          deps << "place:#{token}" if token
        end
        Array(services).each do |svc|
          next unless svc.is_a?(Hash)
          hit = (svc['requires'].is_a?(Hash) && svc['requires']['name'] == name) ||
                Array(svc['run']).any? do |token|
                  token.is_a?(String) && token.start_with?("tool:#{name}/")
                end
          deps << "service:#{svc['name']}" if hit && svc['name'].is_a?(String)
        end
        dependents[name] = deps.uniq.sort
      end
      dependents
    end

    def tool_lifecycle_preview(tools_list, old_tools, tool_dependents)
      old_map = {}
      Array(old_tools).each do |entry|
        old_map[entry['name']] = entry if entry.is_a?(Hash) && entry['name'].is_a?(String)
      end
      seen = {}
      preview = []
      Array(tools_list).each do |entry|
        name = entry['name']
        seen[name] = true
        state = entry['state'] || 'active'
        previous = old_map[name]
        old_version = previous.nil? ? nil : previous['version']
        previous_state = previous.nil? ? nil : (previous['state'] || 'active')
        action = if state == 'absent'
                   'removed'
                 elsif state == 'archived'
                   'archived'
                 elsif previous.nil? || previous_state == 'absent'
                   'added'
                 elsif previous['version'] != entry['version'] || previous_state != 'active'
                   'changed'
                 else
                   'unchanged'
                 end
        preview << {
          'name' => name,
          'action' => action,
          'state' => state,
          'old_version' => old_version,
          'requested_version' => entry['version'],
          'dependents' => Array(tool_dependents[name]).uniq.sort,
          'data' => 'retained',
          'rollback' => state == 'absent' ? 'removed' : 'retained'
        }
      end
      Array(old_tools).each do |entry|
        next unless entry.is_a?(Hash) && entry['name'].is_a?(String)
        next if seen[entry['name']]
        preview << {
          'name' => entry['name'],
          'action' => 'no longer requested',
          'state' => nil,
          'old_version' => entry['version'],
          'requested_version' => nil,
          'dependents' => [],
          'data' => 'retained',
          'rollback' => 'retained'
        }
      end
      preview
    end

    def approval_matches?(doc, plan)
      keys = %w[plan_id removals source_id branch active candidate installation missing]
      keys.all? { |key| doc[key] == plan[key] } && doc['dependents'] == []
    end

    def write_journal(doc)
      validate_journal_doc!(doc)
      raw = JSON.generate(doc) + "\n"
      withdrawal_unsafe!('the withdrawal journal is too large') if raw.bytesize > JOURNAL_MAX
      path = UG::Places.journal_path(@data)
      st = safe_lstat(path, 'the withdrawal journal cannot be read')
      if st && Paths.file_problem(path, st, uid: Process.euid, mode: 0o600)
        withdrawal_unsafe!('the withdrawal journal is not a plain owner file')
      end
      Files.write(path, raw, 0o600)
    end

    def advance_journal!(doc, phase)
      journal_invalid! unless JOURNAL_PHASES.include?(phase)
      doc['phase'] = phase
      write_journal(doc)
    end

    def clear_journal!
      path = UG::Places.journal_path(@data)
      st = safe_lstat(path, 'the withdrawal journal cannot be read')
      return nil unless st
      withdrawal_unsafe!('the withdrawal journal is not a plain owner file') if Paths.file_problem(path, st, uid: Process.euid)
      File.unlink(path)
    rescue Errno::ENOENT
      nil
    end

    def ignore_errors
      yield
    rescue StandardError
      nil
    end

    def settings_error!(text, action = 'correct the named file and run the sync again')
      raise UG::Error.new(78, 'places-invalid', text, action)
    end

    def unsafe!(text, action = 'fix what the message names; nothing was changed')
      raise UG::Error.new(77, 'places-unsafe', text, action)
    end

    def refused!(text, action = 'read the reason; do not blindly retry')
      raise UG::Error.new(2, 'places-unsupported', text, action)
    end

    def absolute_path(value, field)
      settings_error!("#{field} must be an absolute path") unless value.is_a?(String) && PRINTABLE_RE =~ value
      value.split('/').each { |part| settings_error!("#{field} has a . or .. part") if part == '.' || part == '..' }
      unless Paths.plain_absolute?(value) && !value.end_with?('/')
        settings_error!("#{field} must be an absolute path without a trailing slash")
      end
      value
    end

    def existing_directory(path, what)
      settings_error!("#{what} is not an absolute folder") unless path.is_a?(String) && Paths.plain_absolute?(path)
      st = Files.lstat(path)
      settings_error!("#{what} is missing") unless st
      unsafe!("#{what} is not a plain folder") unless Paths.dir_problem(path, st, uids: nil).nil?
      path
    end


    def validate_store!(create)
      validate_owner_dir!(@data, 0o077, 'the owner data folder', create, 0o700)
      validate_owner_dir!(@store, 0o022, 'the config store', create, 0o755)
      validate_owner_dir!(File.join(@data, MANIFEST_DIR), 0o077, 'the places manifest folder', create, 0o700)
      validate_owner_dir!(File.join(@data, SERVICES_DIR), 0o077, 'the services manifest folder', create, 0o700)
      validate_owner_dir!(File.join(@data, COMMITS_DIR), 0o077, 'the owner commit copy folder', false, 0o700)
      keys = File.join(@store, KEYS_DIR)
      st = Files.lstat(keys)
      if st
        bad = Paths.dir_problem(keys, st, uids: [Process.euid], mask: 0o022)
        unsafe!('the store keys path is not a plain folder owned by the owner') if [:not_folder, :owner].include?(bad)
        unsafe!('the store keys folder is writable by group or others') if bad == :open
      elsif create
        Dir.mkdir(keys, 0o755)
        File.chmod(0o755, keys)
      end
      current_commit
    end

    def validate_owner_dir!(path, forbidden_mask, what, create, mode)
      st = Files.lstat(path)
      if st
        bad = Paths.dir_problem(path, st, uids: [Process.euid], mask: forbidden_mask)
        unsafe!("#{what} is not a plain folder") if bad == :not_folder
        unsafe!("#{what} is not owned by the owner") if bad == :owner
        unsafe!("#{what} is open to group or others") if bad == :open
      elsif create
        begin
          Dir.mkdir(path, mode)
          File.chmod(mode, path)
        rescue Errno::EACCES, Errno::ENOENT
          unsafe!("#{what} cannot be made")
        end
      end
    end

    def active_commit!(commit)
      commit = commit.to_s
      settings_error!('the active commit is not valid') unless COMMIT_RE =~ commit
      dir = File.join(@store, commit)
      st = Files.lstat(dir)
      settings_error!('the active commit folder is missing') unless st
      unsafe!('the active commit folder is not a plain folder') unless st.directory? && !st.symlink?
      commit
    end

    def current_commit
      current = File.join(@store, 'current')
      st = Files.lstat(current)
      return nil unless st
      unsafe!('the config store current path is not a symlink') unless st.symlink?
      target = File.readlink(current)
      unsafe!('the config store current link points to an unexpected name') unless COMMIT_RE =~ target
      dir = File.join(@store, target)
      dst = Files.lstat(dir)
      unsafe!('the config store current link points to a missing folder') unless dst
      unsafe!('the config store current link points to a non-folder') unless dst.directory? && !dst.symlink?
      target
    end

    def manifest_path(commit)
      File.join(@data, MANIFEST_DIR, "#{commit}.json")
    end

    def load_manifest(commit, capture: nil)
      if commit.nil?
        return {
          'links' => {}, 'keys' => [], 'drop' => [], 'placements' => [], 'source_id' => nil,
          'had_tools' => false, 'had_places' => false, 'had_services' => false,
          'wish_pending' => false, 'real_commit' => nil, 'tree_hash' => nil,
          'writable' => Writable.empty_doc, 'tools' => []
        }
      end
      path = manifest_path(commit)
      st = Files.lstat(path)
      settings_error!('the places manifest for the current commit is missing') unless st
      unsafe!('the places manifest is not a plain owner file') if Paths.file_problem(path, st, uid: Process.euid)
      settings_error!('the places manifest is too large') if st.size > 1_048_576
      doc = begin
        JSON.parse(File.open(path, 'rb') { |f| f.read })
      rescue JSON::ParserError
        settings_error!('the places manifest is unreadable')
      end
      capture&.call(doc)
      begin
        Schema.check(doc, manifest_table(commit), allow_extra: true)
      rescue UG::Schema::Invalid => error
        manifest_invalid!(error)
      end
      links = doc['links'].dup
      keys = doc['keys'].dup
      tools = (doc['tools'] || []).map do |item|
        {
          'name' => item['name'],
          'version' => item['version'],
          'state' => item.key?('state') ? item['state'] : 'active'
        }
      end
      {
        'links' => links,
        'keys' => keys,
        'drop' => (doc['drop'] || []).dup,
        'placements' => load_placements(doc, links, keys),
        'source_id' => doc['source_id'],
        'had_tools' => doc.fetch('had_tools', false),
        'had_places' => doc.fetch('had_places', false),
        'had_services' => doc['had_services'],
        'wish_pending' => doc.fetch('wish_pending', false),
        'real_commit' => doc.key?('real_commit') ? doc['real_commit'] : commit,
        'tree_hash' => doc['tree_hash'],
        'writable' => doc.key?('writable') ? Writable.load(doc['writable']) : Writable.empty_doc,
        'tools' => tools
      }
    end

    def manifest_table(commit)
      {
        'format' => { type: :integer, value: 1, required: true },
        'commit' => { type: :string, pattern: ->(v) { v == commit && COMMIT_RE.match?(v) }, required: true },
        'links' => {
          type: :map, required: true,
          key: { type: :string, pattern: ->(v) { relative_name?(v) } },
          values: { type: :string, pattern: ->(v) { valid_link_value?(v) } }
        },
        'keys' => { type: :array, required: true, unique_fold: true, of: { type: :string, pattern: KEY_RE } },
        'drop' => { type: :array, unique_fold: true, of: { type: :string, pattern: KEY_RE } },
        'placements' => { type: :any },
        'tools' => { type: :array, max: UG::Tools::MAX_TOOLS, of: { type: :map, extra: true, fields: tool_entry_table } },
        'source_id' => { type: :string, pattern: /\A[0-9a-f]{64}\z/, required: true },
        'had_tools' => { type: :boolean },
        'had_places' => { type: :boolean },
        'had_services' => { type: :boolean },
        'wish_pending' => { type: :boolean },
        'real_commit' => { type: :string, pattern: COMMIT_RE },
        'tree_hash' => { type: :string, pattern: /\A[0-9a-f]{64}\z/, allow_nil: true },
        'writable' => { type: :any }
      }
    end

    def tool_entry_table
      {
        'name' => { type: :string, pattern: ->(v) { UG::Tools.valid_name?(v) }, required: true },
        'version' => { type: :string, pattern: VERSION_RE, required: true },
        'state' => { type: :string, pattern: ->(v) { UG::Tools::LIFECYCLE_STATES.include?(v) } }
      }
    end

    def manifest_invalid!(error)
      head = error.path[0]
      messages = {
        'format' => 'the places manifest is invalid',
        'commit' => 'the places manifest is invalid',
        'source_id' => 'the places manifest holds an invalid source id',
        'real_commit' => 'the places manifest holds an invalid real commit',
        'tree_hash' => 'the places manifest holds an invalid tree hash',
        'had_tools' => 'the places manifest holds an invalid tools flag',
        'had_places' => 'the places manifest holds an invalid places flag',
        'wish_pending' => 'the places manifest holds an invalid wish flag',
        'had_services' => 'the places manifest holds an invalid services flag'
      }
      message = messages[head]
      if head == 'links'
        message = error.path.length == 1 ? 'the places manifest is invalid' : 'the places manifest holds an invalid link'
      elsif head == 'keys'
        message = if error.path.length == 1 && error.reason == :type
                    'the places manifest is invalid'
                  else
                    'the places manifest holds an invalid key name'
                  end
      elsif head == 'drop'
        message = if error.path.length == 1 && error.reason == :type
                    'the places manifest holds an invalid drop list'
                  else
                    'the places manifest holds an invalid drop key name'
                  end
      elsif head == 'tools'
        message = if error.path.length == 1 && [:type, :max].include?(error.reason)
                    'the places manifest holds an invalid tools list'
                  elsif error.path[2] == 'state'
                    'the places manifest holds an invalid tool state'
                  else
                    'the places manifest holds an invalid tool entry'
                  end
      end
      settings_error!(message || 'the places manifest is invalid')
    end

    def placement_table
      {
        'kind' => { type: :string, pattern: /\A(?:path|key)\z/, required: true },
        'store' => {
          type: :string, required: true,
          pattern: lambda do |value, doc|
            doc['kind'] == 'path' ? relative_name?(value) : KEY_RE.match?(value)
          end
        },
        'to' => { type: :string, pattern: ->(v) { relative_name?(v) }, allow_nil: true }
      }
    end

    def load_placements(doc, links, keys)
      raw = doc.key?('placements') ? doc['placements'] : legacy_placements(links, keys)
      unless raw.is_a?(Array) && raw.length <= 10_000
        settings_error!('the places manifest holds invalid placements')
      end
      raw.map do |placement|
        begin
          Schema.check(placement, placement_table)
        rescue UG::Schema::Invalid => error
          if error.reason == :unknown
            settings_error!('the places manifest holds an invalid placement field')
          else
            settings_error!('the places manifest holds an invalid placement')
          end
        end
        { 'kind' => placement['kind'], 'store' => placement['store'], 'to' => placement['to'] }
      end
    end

    def legacy_placements(links, keys)
      out = []
      linked = {}
      current_prefix = "#{@store}/current/"
      keys_prefix = "#{@store}/#{KEYS_DIR}/"
      links.each do |to, value|
        if value.start_with?(current_prefix)
          out << { 'kind' => 'path', 'store' => value.delete_prefix(current_prefix), 'to' => to }
        elsif value.start_with?(keys_prefix)
          name = value.delete_prefix(keys_prefix)
          linked[name] = true
          out << { 'kind' => 'key', 'store' => name, 'to' => to }
        end
      end
      keys.each do |name|
        out << { 'kind' => 'key', 'store' => name, 'to' => nil } unless linked[name]
      end
      out
    end

    def write_manifest!(path, commit, links, keys, drop, placements, writable = nil)
      doc = {
        'format' => 1, 'commit' => commit, 'source_id' => configured_source_id,
        'links' => links, 'keys' => keys.sort.uniq, 'drop' => drop.sort.uniq,
        'placements' => placements, 'had_tools' => @had_tools == true,
        'had_places' => @had_places == true, 'had_services' => @had_services == true,
        'wish_pending' => @wish_pending == true, 'real_commit' => @real_commit,
        'tree_hash' => @tree_hash, 'tools' => @tools_manifest || []
      }
      doc['writable'] = Writable.normalize(writable) unless Writable.empty?(writable)
      payload = JSON.generate(doc)
      scan_bytes_for_secrets!(payload, 'move secret to host grant')
      Files.write(path, payload, 0o600)
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(1, 'places-manifest', 'the places manifest cannot be written',
                          'check the owner data folder and run the sync again')
    end

    def configured_source_id
      settings_error!('the host settings have no source id helper') unless UG.respond_to?(:source_id)
      value = UG.source_id(@config)
      settings_error!('the host settings have no valid source id') unless value.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(value)
      value
    end


    def fold_path(value)
      Paths.fold(value)
    end

    def relative_name?(value)
      Paths.plain_relative?(value)
    end

    def valid_link_value?(value)
      return false unless value.is_a?(String) && PRINTABLE_RE =~ value
      ["#{@store}/current/", "#{@store}/#{KEYS_DIR}/"].each do |prefix|
        return relative_name?(value.delete_prefix(prefix)) if value.start_with?(prefix)
      end
      false
    end

    def parse_tools(source)
      path = File.join(source, 'tools.yml')
      st = Files.lstat(path)
      unless st
        needed = @previous_had_tools == true || @previous_wish_pending == true ||
                 Files.exist?(File.join(@root, 'wish', 'tools.json'))
        @tools_info = { present: false, list: [], needed: needed }
        return {}
      end
      unsafe!('tools.yml is not a plain file') if Paths.file_problem(path, st, uid: nil)
      normalized = begin
        UG::Tools.validate_list(UG.yaml(path), source: 'tools.yml')
      rescue UG::Error => error
        raise error if error.code != 78 || error.id == 'tools-invalid'
        raise UG::Error.new(78, 'tools-invalid', "tools.yml: #{error.message}", 'correct tools.yml and push it again')
      end
      list = normalized['tools']
      @tools_info = { present: true, list: list, needed: true }
      list.each_with_object({}) { |entry, map| map[entry['name']] = entry['version'] }
    end

    def stage_owner_only!(source, owner_only, commit)
      root = File.join(@data, COMMITS_DIR)
      items = owner_only.reject do |rel|
        owner_only.any? { |other| other != rel && under_any?(rel, [other]) }
      end
      return nil if items.empty?
      unless Files.lstat(root)
        Dir.mkdir(root, 0o700)
        File.chmod(0o700, root)
      end
      target = File.join(root, commit)
      st = Files.lstat(target)
      if st
        bad = Paths.dir_problem(target, st, uids: [Process.euid], mode: 0o700)
        unsafe!('the owner commit copy is not a plain owner folder') if bad
        verify_private_tree!(target)
        return nil
      end
      stage = Dir.mktmpdir('.owner-', root)
      File.chmod(0o700, stage)
      begin
        items.each do |rel|
          st = Files.lstat(File.join(source, rel))
          next unless st
          unsafe!("owner_only #{rel} holds a link or special file") if st.symlink? || !(st.file? || st.directory?)
          copy_private_item(source, rel, stage, rel)
        end
        scan_tree_for_secrets!(stage, 'exclude secret from bundle')
        verify_private_tree!(stage)
        File.chmod(0o700, stage)
        File.rename(stage, target)
        stage = nil
        target
      ensure
        FileUtils.rm_rf(stage) if stage && Files.lstat(stage)
      end
    end

    def write_services_manifest!(path, commit, services, owner_only, tools, writable = nil, protected = [])
      doc = { 'format' => 1, 'commit' => commit, 'services' => services,
              'owner_only' => owner_only, 'tools' => tools }
      unless Writable.empty?(writable)
        doc['writable'] = Writable.normalize(writable)
        doc['protected'] = Array(protected).select { |p| p.is_a?(String) }.sort.uniq
      end
      payload = JSON.generate(doc)
      scan_bytes_for_secrets!(payload, 'move secret to host grant')
      Files.write(path, payload, 0o600)
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(70, 'places-services', 'the services manifest cannot be written',
                          'check the owner data folder and run the sync again')
    end

    def validate_native_entries!(content_root, plans, source)
      specs = {}
      plans.each do |plan|
        next if plan[:held]
        plan[:entries].each do |entry|
          next unless entry[:validator]
          specs[[entry[:from_rel], entry[:validator]['name']]] ||= begin
            staged = File.join(content_root, plan[:name])
            settings_error!("places.yml: validator input for #{entry[:display_from]} is missing") unless Files.lstat(staged)
            [entry, staged]
          end
        end
      end
      specs.each_value { |entry, staged| run_native_validator!(entry, staged, source) }
    end

    def validator_sandbox!
      if Process.euid == 0
        unsafe!('validator not isolated', 'hold change or approve isolated validator')
      end
      begin
        UG::Services::Confinement.check_sandbox!
      rescue UG::Error
        unsafe!('validator not isolated', 'hold change or approve isolated validator')
      end
    end

    def sandbox_quote(value)
      unless value.is_a?(String) && PRINTABLE_RE =~ value && value.start_with?('/')
        unsafe!('validator not isolated', 'hold change or approve isolated validator')
      end
      '"' + value.gsub(/[\\"]/) { |c| "\\#{c}" } + '"'
    end

    def sandbox_paths(values)
      paths = []
      values.compact.each do |path|
        next unless path.is_a?(String) && path.start_with?('/') && path != '/'
        paths << path
        real = Paths.real_path(path)
        paths << real if real && real != path
      end
      paths.uniq
    end

    def validator_profile(source)
      sensitive = sandbox_paths([source, @data, @key_dir])
      home = begin
        Etc.getpwuid(Process.euid).dir
      rescue StandardError
        nil
      end
      paths = sandbox_paths([source, @data, @key_dir, home])
      allowed = sandbox_paths(@validator_allow_paths || []).reject do |path|
        sensitive.any? { |root| Paths.under?(path, root) }
      end
      lines = ['(version 1)', '(allow default)', '(deny network*)', '(deny file-write*)',
               '(allow file-write*', '  (literal "/dev/null")', ')']
      paths.each { |path| lines << "(deny file-read* (subpath #{sandbox_quote(path)}))" }
      allowed.each do |path|
        next unless paths.any? { |root| Paths.under?(path, root) }
        lines << "(allow file-read* (subpath #{sandbox_quote(path)}))"
      end
      lines.join("\n") + "\n"
    end

    def validator_env
      {
        'PATH' => '/usr/bin:/bin', 'HOME' => '/var/empty', 'TMPDIR' => '/var/empty',
        'TMP' => '/var/empty', 'LANG' => 'C', 'LC_ALL' => 'C'
      }
    end

    def run_bounded_command(argv, env, seconds)
      status, = ChildProcess.run(argv, env: env, timeout: seconds, max_output: 0, stderr: 0, chdir: '/')
      status.exitstatus || :failed
    rescue Timeout::Error
      :timeout
    rescue SystemCallError
      :unavailable
    end

    def validator_status!(result, entry, message, action)
      if result == :timeout
        raise UG::Error.new(124, 'validator-timeout', "validator timed out for #{entry[:display_from]}", 'hold change')
      elsif result == :unavailable
        unsafe!('validator not isolated', 'hold change or approve isolated validator')
      elsif result != 0
        raise UG::Error.new(78, 'places-invalid', message, action)
      end
    end

    def run_native_validator!(entry, staged, source)
      unsafe!('validator not isolated', 'hold change or approve isolated validator') if Process.euid == 0
      spec = entry[:validator]
      if spec['schema']
        sandbox = validator_sandbox!
        code = begin
          File.read(File.join(__dir__, 'files.rb')) + "\n" + File.read(File.join(__dir__, 'schema.rb'))
        rescue SystemCallError
          unsafe!('validator not isolated', 'hold change or approve isolated validator')
        end
        @validator_allow_paths = [staged]
        argv = [[sandbox, sandbox], '-p', validator_profile(source), RbConfig.ruby, '-e', code,
                JSON.generate(spec['schema']), staged]
        result = run_bounded_command(argv, validator_env, spec['seconds'])
        validator_status!(result, entry, "invalid native setting for #{entry[:display_from]}", 'correct the named setting')
        return
      end
      listed = @tools_info[:list].find do |item|
        item.is_a?(Hash) && item['name'] == spec['tool'] && (item['state'] || 'active') == 'active'
      end
      version = listed && listed['version']
      settings_error!("places.yml: validator #{spec['name']} needs #{spec['tool']} listed in tools.yml") unless version
      info = UG::Tools.inspect_installed_release(@root, spec['tool'], id: 'places-unsafe')
      unless info['status'] == 'ok' && info['version'] == version
        settings_error!("places.yml: validator #{spec['name']} needs #{spec['tool']}@#{version} installed")
      end
      program = UG::Tools.release_program!(@root, spec['tool'], version, spec['program'], id: 'places-unsafe')
      unsafe!('validator not isolated', 'hold change or approve isolated validator') unless program
      sandbox = validator_sandbox!
      @validator_allow_paths = [staged, program]
      argv = [[sandbox, sandbox], '-p', validator_profile(source), program, *spec['args'], staged]
      result = run_bounded_command(argv, validator_env, spec['seconds'])
      validator_status!(result, entry, "validation failed for #{entry[:display_from]}", 'fix setting or hold change')
    end

    def parse_places(source, tools)
      path = File.join(source, 'places.yml')
      st = Files.lstat(path)
      return { entries: [], owner_only: [], writable: Writable.empty_doc, recovery_files: [] } unless st
      unsafe!('places.yml is not a plain file') if Paths.file_problem(path, st, uid: nil)
      doc = UG.yaml(path)
      settings_error!('places.yml must hold a map') unless doc.is_a?(Hash)
      if doc.keys.any? { |k| REPO_GRANT_TOP_FIELDS.include?(k.to_s) }
        unsafe!('places.yml: repo cannot grant', 'grant only in host policy')
      end
      host_override_unsafe! if doc.keys.any? { |k| REPO_OVERRIDE_FIELDS.include?(k.to_s) }
      begin
        Schema.check(doc, places_top_table)
      rescue UG::Schema::Invalid => error
        places_top_invalid!(error)
      end
      validate_recovery!(doc['recovery'], tools) if doc.key?('recovery')
      owner_only = (doc['owner_only'] || []).uniq.sort
      entries = (doc['places'] || []).each_with_index.map do |item, index|
        where = "places.yml item #{index + 1}"
        settings_error!("#{where} must be a map") unless item.is_a?(Hash)
        if item.keys.any? { |k| REPO_GRANT_ENTRY_FIELDS.include?(k.to_s) }
          unsafe!('places.yml: repo cannot grant', 'grant only in host policy')
        end
        host_override_unsafe! if item.keys.any? { |k| REPO_OVERRIDE_FIELDS.include?(k.to_s) }
        begin
          Schema.check(item, place_entry_table)
        rescue UG::Schema::Invalid => error
          places_entry_invalid!(error, item, where)
        end
        refused!("#{where}: prepare is not supported in this step") if item.key?('prepare')
        from_raw = item['from']
        kind, from_rel, key_name, tool_name, tool_path, display_from = parse_from(from_raw, where)
        requires = item.key?('requires_tool') ? parse_requires(item['requires_tool'], tools, where) : nil
        requires = { name: tool_name, version: tools[tool_name] } if kind == :tool && requires.nil?
        {
          from: from_raw, display_from: display_from, kind: kind, from_rel: from_rel,
          key: key_name, tool_name: tool_name, tool_path: tool_path, to: item['to'],
          requires: requires, validator: parse_validator(item, kind, tools, where)
        }
      end
      check_owner_only!(entries, owner_only)
      check_entry_conflicts!(entries)
      entries.each do |entry|
        host_override_unsafe! if entry[:to] && host_rule_conflict?(entry[:to])
        authorize_key!(entry[:key], owner_only) if entry[:kind] == :key
      end
      writable = validate_writable_paths(doc, tools)
      paths = declared_writable_paths(writable) +
              Array(writable['writes']).map { |w| w.is_a?(Hash) ? w['path'] : nil }
      paths.each do |path|
        host_override_unsafe! if path.is_a?(String) && host_rule_conflict?(path)
      end
      spec = doc['recovery']
      recovery_files = []
      if spec.is_a?(Hash)
        recovery_files << 'places.yml'
        %w[trial external].each do |field|
          next unless spec[field].is_a?(Hash)
          spec[field].each_value do |value|
            if value.is_a?(String) && (!value.empty? || field == 'trial')
              recovery_files << value
            end
          end
        end
        recovery_files.uniq!
        Array(@tools_manifest).each do |choice|
          choice['stateless'] = true if Array(spec['stateless']).include?(choice['name'])
        end
        Array(spec['stateless']).each do |tool|
          next unless tool.is_a?(String)
          state_prefix = "#{DATA_ROOTS['state']}#{tool}/"
          cache_prefix = "#{DATA_ROOTS['cache']}#{tool}/"
          state_hit = Array(writable['state']).any? { |p| p.is_a?(String) && p.start_with?(state_prefix) }
          cache_hit = Array(writable['cache']).any? { |p| p.is_a?(String) && p.start_with?(cache_prefix) }
          if state_hit || cache_hit
            settings_error!("#{tool} cannot be both stateless and declare data paths")
          end
        end
      end
      { entries: entries, owner_only: owner_only, writable: writable, recovery_files: recovery_files }
    end

    def parse_from(raw, where)
      if raw.start_with?('key:')
        key = raw.delete_prefix('key:')
        settings_error!("#{where}: key name is not valid") unless KEY_RE =~ key
        [:key, nil, key, nil, nil, "key:#{key}"]
      elsif raw.start_with?('tool:')
        tool, path = raw.delete_prefix('tool:').split('/', 2)
        unless tool && path && UG::Tools.valid_name?(tool) && relative_name?(path)
          settings_error!("#{where}: a tool place must be tool:<name>/<path>")
        end
        [:tool, "tool/#{tool}/#{path}", nil, tool, path, "tool:#{tool}/#{path}"]
      elsif raw.start_with?('/', '~/')
        settings_error!("places.yml: from #{safe_field(raw)} is not an owner config file", 'place it from the owner config repository')
      else
        settings_error!("#{where}: from must be a plain relative path") unless relative_name?(raw)
        [:path, raw, nil, nil, nil, raw]
      end
    end

    def parse_validator(item, kind, tools, where)
      return nil unless item.key?('validator')
      settings_error!("#{where}: validator cannot be used with a key place") if kind == :key
      vname = item['validator']
      if Process.euid == 0
        unsafe!('validator not isolated', 'hold change or approve isolated validator')
      end
      unless @validators.key?(vname)
        unsafe!('validator not isolated', 'hold change or approve isolated validator')
      end
      spec = @validators[vname]
      if spec['schema']
        { 'name' => vname, 'schema' => spec['schema'], 'seconds' => spec['seconds'] }
      else
        settings_error!("#{where}: validator #{vname} tool is not listed in tools.yml") unless tools.key?(spec['tool'])
        { 'name' => vname, 'tool' => spec['tool'], 'program' => spec['program'],
          'args' => spec['args'], 'seconds' => spec['seconds'] }
      end
    end

    def places_top_table
      {
        'places' => { type: :array },
        'owner_only' => { type: :array, of: { type: :string, pattern: ->(v) { relative_name?(v) } } },
        'writes' => { type: :array },
        'recovery' => { type: :map, allow_nil: true },
        'state' => { type: :array },
        'cache' => { type: :array }
      }
    end

    def places_top_invalid!(error)
      field = error.path[0]
      case field
      when 'recovery'
        settings_error!('places.yml: recovery must be a map')
      when 'owner_only'
        settings_error!(error.path.length == 1 ? 'places.yml: owner_only must be a list' :
                                                'places.yml: owner_only entries must be plain relative names')
      when 'places'
        settings_error!('places.yml: places must be a list')
      when 'state', 'cache', 'writes'
        settings_error!("places.yml: #{field} must be a list")
      else
        settings_error!("places.yml: unknown field #{safe_field(field)}")
      end
    end

    def place_entry_table
      {
        'prepare' => { type: :any },
        'from' => { type: :string, pattern: PRINTABLE_RE, required: true },
        'to' => { type: :string, pattern: ->(v) { relative_name?(v) } },
        'requires_tool' => { type: :string, pattern: PRINTABLE_RE },
        'validator' => { type: :string, pattern: UG::VALIDATOR_NAME_RE }
      }
    end

    def places_entry_invalid!(error, item, where)
      case error.path[0]
      when 'from'
        settings_error!("#{where}: from must be given as text")
      when 'to'
        if Paths.relative_problem(item['to']) == :shape
          unsafe!("#{where}: to must be a plain relative path inside the agent home", 'correct places.yml')
        else
          settings_error!("#{where}: to must be a plain relative path inside the agent home")
        end
      when 'requires_tool'
        settings_error!("#{where}: requires_tool must be given as text")
      when 'validator'
        unsafe!('validator not isolated', 'hold change or approve isolated validator')
      else
        settings_error!("#{where}: unknown field #{safe_field(error.path[0])}")
      end
    end

    def validate_recovery!(spec, tools)
      return if spec.nil?
      settings_error!('places.yml: recovery must be a map') unless spec.is_a?(Hash)
      begin
        Schema.check(spec, RECOVERY_TABLE)
      rescue UG::Schema::Invalid => error
        recovery_invalid!(error)
      end
      recovery_tools!(spec, tools)
    end

    def recovery_invalid!(error)
      field = error.path[0]
      if error.reason == :unknown
        return settings_error!("places.yml: unknown recovery field #{safe_field(field)}")
      end
      kinds = {
        'stateless' => [
          'places.yml: recovery.stateless must be a list',
          'places.yml: recovery.stateless must name tools listed in tools.yml'
        ],
        'trial' => [
          'places.yml: recovery.trial must be a map',
          'places.yml: recovery.trial must name tools listed in tools.yml'
        ],
        'external' => [
          'places.yml: recovery.external must be a map',
          'places.yml: recovery.external must name tools listed in tools.yml'
        ],
        'shared' => [
          'places.yml: recovery.shared must be a list of tool groups',
          'places.yml: recovery.shared groups must list at least two tools from tools.yml'
        ],
        'dependencies' => [
          'places.yml: recovery.dependencies must be a map',
          'places.yml: recovery.dependencies must name tools listed in tools.yml'
        ]
      }
      settings_error!(kinds[field][0]) if error.path.length == 1 && kinds[field]
      if %w[trial external].include?(field) && error.role == :value
        suffix = field == 'external' ? ' or empty' : ''
        settings_error!("places.yml: recovery.#{field} paths must be plain relative paths#{suffix}")
      end
      settings_error!(kinds[field] ? kinds[field][1] : 'places.yml: recovery must be a map')
    end

    def recovery_tools!(spec, tools)
      check_tools = lambda do |names, message|
        settings_error!(message) unless names.all? { |name| tools.key?(name) }
      end
      check_tools.call(spec['stateless'] || [],
                       'places.yml: recovery.stateless must name tools listed in tools.yml')
      %w[trial external].each do |field|
        check_tools.call((spec[field] || {}).keys,
                         "places.yml: recovery.#{field} must name tools listed in tools.yml")
      end
      (spec['shared'] || []).each do |group|
        check_tools.call(group, 'places.yml: recovery.shared groups must list at least two tools from tools.yml')
      end
      (spec['dependencies'] || {}).each do |name, deps|
        check_tools.call([name, *deps],
                         'places.yml: recovery.dependencies must name tools listed in tools.yml')
      end
    end

    def host_override_unsafe!
      unsafe!('host rule overrides user', 'remove conflicting override')
    end

    def host_rule_conflict?(path)
      folded = fold_path(path)
      @security_rules.any? { |rule| Paths.overlap?(folded, fold_path(rule)) }
    end

    def mixed_pair!
      raise UG::Error.new(1, 'mixed-version-pair', 'mixed version pair', 'switch verified pair together')
    end

    def verify_pair!(commit, plans)
      current = File.join(@store, 'current')
      target = begin
        File.readlink(current)
      rescue SystemCallError
        nil
      end
      mixed_pair! unless target == commit
      plans.each do |plan|
        next if plan[:held]
        req = plan[:requires]
        mixed_pair! if req && installed_version(req[:name]) != req[:version]
        next unless plan[:kind] == :tool
        entry = plan[:entries].first
        info = UG::Tools.inspect_installed_release(@root, entry[:tool_name], id: 'places-unsafe')
        version = req && req[:version]
        mixed_pair! unless info['status'] == 'ok' && version && info['version'] == version
        source = File.join(info['dir'], entry[:tool_path])
        stored = File.join(@store, commit, plan[:name])
        mixed_pair! unless Paths.same_item?(source, stored, from_source: true)
      end
      true
    end

    def validate_writable_paths(doc, tools)
      directories = {}
      declared = { 'state' => [], 'cache' => [] }
      DATA_ROOTS.each do |kind, root|
        doc.fetch(kind, []).each do |path|
          tool, child = if relative_name?(path) && path.start_with?(root)
                          path.delete_prefix(root).split('/', 2)
                        end
          if child && tools.key?(tool)
            settings_error!("places.yml: duplicate #{kind} directory") if directories.key?(path)
            directories[path] = [kind, tool]
            declared[kind] << path
            next
          end
          settings_error!("places.yml: #{kind} must name a directory below #{root}<tool>/ for a listed tool")
        end
      end
      writes = doc.fetch('writes', [])
      writes.each_with_index do |write, index|
        require_declared_write(write, directories, "places.yml: writes[#{index}]")
      end
      declared['writes'] = writes.map do |write|
        { 'tool' => write['tool'], 'kind' => write['kind'], 'path' => write['path'] }
      end
      declared
    end

    def declared_writable_paths(writable)
      return [] unless writable.is_a?(Hash)
      (Array(writable['state']) + Array(writable['cache'])).select do |p|
        p.is_a?(String)
      end
    end

    def require_declared_write(write, directories, where)
      valid = write.is_a?(Hash) && write.size == 3 && DATA_ROOTS.key?(write['kind']) &&
              write['tool'].is_a?(String) && write['path'].is_a?(String)
      settings_error!("#{where} must specify tool, kind (state or cache) and path") unless valid
      path = write['path']
      if relative_name?(path)
        writer = [write['kind'], write['tool']]
        until path == '.'
          return if directories[path] == writer
          path = File.dirname(path)
        end
      end
      unsafe!("#{where} is outside the declared data directories",
              'declare a separate state or cache directory for this tool and keep writes inside it')
    end

    def safe_field(key)
      text = key.to_s.gsub(CONTROL_RE, '?')
      text = text[0, 60] + '...' if text.length > 60
      secret_scan_values.each do |value|
        next if value.nil? || value.empty?
        begin
          text = text.gsub(value.dup.force_encoding(Encoding::UTF_8).scrub(''), '[removed]')
        rescue Encoding::CompatibilityError, ArgumentError
          next
        end
      end
      text
    end

    def check_owner_only!(entries, owner_only)
      return if owner_only.empty?
      entries.each do |entry|
        unsafe!('places.yml: a place names an owner_only item') if entry[:kind] == :path && under_any?(entry[:from_rel], owner_only)
      end
    end

    def under_any?(rel, names)
      Paths.under_any?(rel, names)
    end

    def check_path_set!(values, message, allow_exact_duplicate, action = nil)
      chosen = allow_exact_duplicate ? values.uniq : values
      seen = {}
      chosen.map { |value| fold_path(value) }.sort.each do |folded|
        parts = folded.split('/')
        bad = seen[folded]
        (1...parts.length).each { |i| bad ||= seen[parts[0...i].join('/')] }
        (action ? settings_error!(message, action) : settings_error!(message)) if bad
        seen[folded] = true
      end
    end

    def check_entry_conflicts!(entries)
      check_path_set!(entries.map { |e| e[:to] }.compact, 'places.yml: two entries share or nest a to path', false)
      seen_store = {}
      entries.select { |e| e[:kind] == :path || e[:kind] == :tool }.each do |entry|
        folded = fold_path(entry[:from_rel])
        settings_error!('places.yml: two places overlap in the store') if seen_store[folded] && seen_store[folded] != entry[:kind]
        seen_store[folded] = entry[:kind]
      end
      check_path_set!(entries.select { |e| e[:kind] == :path || e[:kind] == :tool }.map { |e| e[:from_rel] },
                      'places.yml: two places overlap in the store', true)
      entries.select { |e| e[:kind] == :key }.map { |e| e[:key] }.uniq.group_by { |name| fold_path(name) }.each_value do |names|
        settings_error!('places.yml: two key names differ only by case or normalization') if names.length > 1
      end
    end

    def parse_requires(value, tools, where)
      match = /\A([a-z0-9][a-z0-9._-]{0,63})(?:@([A-Za-z0-9][A-Za-z0-9._+-]{0,63}))?\z/.match(value)
      settings_error!("#{where}: requires_tool must be name or name@version") unless match
      name, version = match[1], match[2]
      if version.nil?
        settings_error!("#{where}: requires_tool without a version needs a tools.yml entry") unless tools.key?(name)
        version = tools[name]
      elsif version == 'latest' || version == 'current'
        settings_error!("#{where}: requires_tool version is not exact")
      end
      { name: name, version: version }
    end

    def group_entries(entries)
      entries.each_with_object({}) do |entry, groups|
        key = [entry[:kind], entry[:kind] == :key ? entry[:key] : entry[:from_rel]]
        (groups[key] ||= []) << entry
      end
    end

    def validate_store_groups!(groups)
      groups.each_value do |list|
        first = list.first
        list.each do |entry|
          settings_error!('places.yml: two entries for the same source differ in requires_tool') if entry[:requires] != first[:requires]
          settings_error!('places.yml: two entries for the same source differ in validator') if entry[:validator] != first[:validator]
        end
      end
    end

    def owner_config_file!(st, rel)
      unless [0, Process.euid].include?(st.uid) && (st.mode & 0o022) == 0
        settings_error!("places.yml: from #{rel} is not an owner config file",
                        'place it from the owner config repository')
      end
    end

    def validate_sources!(source, groups, owner_only, owner_real)
      source_st = Files.lstat(source)
      if source_st && !source_st.symlink? && source_st.directory?
        owner_config_file!(source_st, '.')
      end
      groups.each do |key, list|
        first = list.first
        if key[0] == :key
          key_file(first[:key]) unless held?(first)
          next
        end
        if key[0] == :tool
          check_tool_source!(first) unless held?(first)
          next
        end
        check_source_tree(source, first[:from_rel], owner_only, owner_real)
      end
    end

    def tool_source_dir(entry)
      info = UG::Tools.inspect_installed_release(@root, entry[:tool_name], id: 'places-unsafe')
      required = entry[:requires].is_a?(Hash) && entry[:requires][:version]
      valid = info['status'] == 'ok' &&
              (!required || info['version'] == entry[:requires][:version])
      unless valid
        settings_error!("places.yml: from #{entry[:display_from]} needs the tool #{entry[:tool_name]} installed")
      end
      info['dir']
    end

    def check_tool_source!(entry)
      check_source_path!(tool_source_dir(entry), entry[:tool_path], entry[:display_from], 'in the tool', [], [], true)
    end

    def owner_only_realpaths(source, owner_only)
      owner_only.map { |name| Paths.real_path(File.join(source, name)) }.compact
    end

    def check_source_tree(source, rel, owner_only, owner_real)
      check_source_path!(source, rel, rel, 'in the commit', owner_only, owner_real, false)
      true
    end

    def check_source_path!(root, rel, label, where, owner_only, owner_real, tool_release)
      current = root
      parts = rel.split('/')
      parts.each_with_index do |part, index|
        current = File.join(current, part)
        st = Files.lstat(current)
        settings_error!("places.yml: from #{label} is missing #{where}") unless st
        unsafe!("places.yml: from #{label} holds a link") if st.symlink?
        if tool_release
          unsafe!("places.yml: from #{label} is not protected") if ![0, Process.euid].include?(st.uid) || (st.mode & 0o022) != 0
        else
          owner_config_file!(st, label)
        end
        unless index == parts.length - 1
          settings_error!("places.yml: from #{label} is not a plain path") unless st.directory?
          next
        end
        unsafe!("places.yml: from #{label} is not a plain file or folder") unless st.directory? || st.file?
        check_real_under_owner!(current, owner_real) unless tool_release
        if st.directory?
          walk_check_tree(current, label, owner_only, owner_real, tool_release)
        elsif st.nlink > 1
          unsafe!("places.yml: from #{label} holds a hard-linked file")
        end
      end
    end

    def walk_check_tree(dir, rel, owner_only, owner_real, tool_release = false)
      error = lambda do |reason, _path, _st|
        text = {
          control: 'holds a name with a control character',
          reserved: 'holds a reserved name',
          link: 'holds a link',
          special: 'holds a special file'
        }[reason] || 'is missing'
        unsafe!("places.yml: from #{rel} #{text}")
      end
      Paths.walk(dir, names: true, error: error) do |child_rel, path, st|
        full = rel.empty? ? child_rel : "#{rel}/#{child_rel}"
        unsafe!("places.yml: from #{rel} contains an owner_only item") if under_any?(full, owner_only)
        owner_config_file!(st, full) unless tool_release
        if tool_release && (![0, Process.euid].include?(st.uid) || (st.mode & 0o022) != 0)
          unsafe!("places.yml: from #{rel} is not protected")
        end
        check_real_under_owner!(path, owner_real)
        unsafe!("places.yml: from #{rel} holds a hard-linked file") if st.file? && st.nlink > 1
      end
    end

    def check_real_under_owner!(path, owner_real)
      return if owner_real.empty?
      real = Paths.real_path(path)
      owner_real.each do |owner|
        unsafe!('places.yml: a place reaches an owner_only item') if real && Paths.under?(real, owner)
      end
    end

    def secret_state
      @secret_state ||= UG::Secrets.load_state(@data)
    end

    def authorize_key!(name, owner_only)
      state = secret_state
      unsafe!('grant revoked', 'request explicit owner grant') if UG::Secrets.revoked?(state, name)
      grant = @secret_grants[name]
      mediated = @owner_secret_names.include?(name) ||
                 (grant && (grant['access'] != 'readable' ||
                            %w[owner mediated mediated_access owner_only].include?(grant['audience'].to_s))) ||
                 owner_only.any? do |item|
                   folded = fold_path(item)
                   folded == fold_path(name) || File.basename(folded) == fold_path(name)
                 end
      unsafe!('places.yml: owner_only cannot be placed', 'use mediated operation') if mediated
      if grant.nil?
        unsafe!('grant revoked', 'request explicit owner grant') if state['grants'].is_a?(Hash) && state['grants'].key?(name)
        unsafe!('places.yml: key not granted', 'ask owner to grant opaque key')
      end
      unsafe!('grant revoked', 'request explicit owner grant') if UG::Secrets.grant_expired?(grant)
      snapshot = state['grants'].is_a?(Hash) ? state['grants'][name] : nil
      if snapshot.is_a?(Hash)
        if snapshot['access'] != 'readable' && grant['access'] == 'readable'
          unsafe!('places.yml: owner_only cannot be placed', 'use mediated operation')
        end
        if snapshot['audience'].is_a?(String) && snapshot['audience'] != grant['audience'].to_s
          unsafe!('places.yml: mismatched audience', 'bind key to consumer')
        end
      end
      audience = grant['audience'].to_s
      unsafe!('places.yml: mismatched audience', 'bind key to consumer') unless audience == @agent || audience == 'agent'
      settings_error!('places.yml: a key place needs key_dir in the host settings') if grant['file'].nil? && @key_dir.nil?
      grant
    end

    def key_file(name)
      grant = @secret_grants[name]
      path = grant && grant['file']
      if path.nil?
        settings_error!('places.yml: a key place needs key_dir in the host settings') if @key_dir.nil?
        dir_st = Files.lstat(@key_dir)
        settings_error!('key_dir is missing') unless dir_st
        bad = Paths.dir_problem(@key_dir, dir_st, uids: nil, mask: 0o077)
        unsafe!('key_dir is not a plain folder') if bad == :not_folder
        unsafe!('key_dir is open to group or others') if bad == :open
        path = File.join(@key_dir, name)
      end
      st = Files.lstat(path)
      settings_error!("places.yml: key #{name} is missing in key_dir") unless st
      bad = Paths.file_problem(path, st, uid: Process.euid)
      unsafe!('a key file is not a plain file') if [:missing, :not_file].include?(bad)
      unsafe!('a key file belongs to another user') if bad == :owner
      unsafe!('a key file is open to group or others') if (st.mode & 0o077) != 0
      unless grant && grant['file']
        real_dir = Paths.real_path(@key_dir)
        real = Paths.real_path(path)
        unsafe!('a key file escapes key_dir') unless real && real_dir && File.dirname(real) == real_dir
      end
      path
    end

    def read_key(name)
      UG::Secrets.ensure_not_revoked!(@data, name)
      bytes = File.open(key_file(name), 'rb') { |f| f.read }
      settings_error!('places.yml: a key file is empty') if bytes.empty?
      bytes
    end

    def secret_file_paths
      paths = @config['secrets'].is_a?(Hash) ? @config['secrets'].values.select { |p| p.is_a?(String) } : []
      @secret_grants.each do |name, grant|
        path = grant['file']
        path = File.join(@key_dir, name) if path.nil? && @key_dir
        paths << path if path
      end
      paths.uniq
    end

    def secret_scan_values
      return @secret_scan_values if defined?(@secret_scan_values) && @secret_scan_values
      values = []
      secret_file_paths.each do |path|
        st = begin
          Files.lstat(path)
        rescue SystemCallError
          next
        end
        next unless st && st.file? && st.size <= 4_194_304 && st.uid == Process.euid
        raw = begin
          File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read }
        rescue SystemCallError
          next
        end
        raw = raw.to_s.chomp
        values << raw.dup.force_encoding(Encoding::BINARY) if raw.bytesize >= MIN_SECRET_SCAN
      end
      @secret_scan_values = values.uniq
    end

    def secret_hit?(data)
      values = secret_scan_values
      return false if values.empty?
      binary = data.to_s.b
      values.any? { |value| binary.include?(value) }
    end

    def scan_bytes_for_secrets!(data, action)
      unsafe!('secret value not allowed', action) if secret_hit?(data)
    end

    def scan_file_for_secrets!(path, action)
      values = secret_scan_values
      return if values.empty?
      st = begin
        File.lstat(path)
      rescue SystemCallError
        nil
      end
      return unless st && st.file? && !st.symlink?
      overlap = values.map(&:bytesize).max
      tail = ''.b
      begin
        File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
          while (chunk = file.read(65_536))
            window = tail + chunk.b
            unsafe!('secret value not allowed', action) if values.any? { |value| window.include?(value) }
            tail = window.bytesize > overlap ? window.byteslice(window.bytesize - overlap, overlap) : window
          end
        end
      rescue SystemCallError
        nil
      end
    end

    def scan_tree_for_secrets!(root, action, rel = '', chooser = nil)
      return if secret_scan_values.empty?
      dir = rel.empty? ? root : File.join(root, rel)
      Dir.entries(dir).sort.each do |entry|
        next if entry == '.' || entry == '..'
        child = rel.empty? ? entry : "#{rel}/#{entry}"
        path = File.join(root, child)
        st = begin
          File.lstat(path)
        rescue SystemCallError
          nil
        end
        next unless st
        if st.directory? && !st.symlink?
          scan_tree_for_secrets!(root, action, child, chooser)
        elsif st.file? && !st.symlink?
          scan_file_for_secrets!(path, chooser ? chooser.call(child) : action)
        end
      end
    end

    def scan_config_for_secrets!
      walk = lambda do |value|
        case value
        when Hash
          value.each do |key, child|
            scan_bytes_for_secrets!(key.to_s, 'move secret to host grant')
            walk.call(child)
          end
        when Array
          value.each { |child| walk.call(child) }
        when String
          scan_bytes_for_secrets!(value, 'move secret to host grant')
        end
      end
      walk.call(@config)
    end

    def scan_wish_for_secrets!
      scan_file_for_secrets!(File.join(@root, 'wish', 'tools.json'), 'move secret to host grant')
    end

    def scan_source_for_secrets!(source, recovery_files, owner_only)
      return if secret_scan_values.empty?
      bundle = (Array(recovery_files) + Array(owner_only)).select { |p| p.is_a?(String) }
      chooser = lambda do |rel|
        under_any?(rel, bundle) ? 'exclude secret from bundle' : 'move secret to host grant'
      end
      scan_tree_for_secrets!(source, 'move secret to host grant', '', chooser)
    end

    def check_grants_outside_source!(source)
      source_real = Paths.real_path(source)
      return unless source_real
      secret_file_paths.each do |path|
        real = Paths.real_path(path)
        next unless real
        unsafe!('secret value not allowed', 'move secret to host grant') if real == source_real || real.start_with?(source_real + '/')
      end
    end

    def installed_version(name)
      info = UG::Tools.inspect_installed_release(@root, name, id: 'places-unsafe')
      info['status'] == 'ok' ? info['version'] : nil
    end

    def held?(entry)
      return false unless entry[:requires]
      installed = installed_version(entry[:requires][:name])
      entry[:requires][:version].nil? ? installed.nil? : installed != entry[:requires][:version]
    end

    def plan_groups(groups)
      groups.map do |key, list|
        first = list.first
        {
          kind: key[0], name: key[1], entries: list,
          requires: first[:requires], held: held?(first)
        }
      end
    end

    def placement_matches?(placement, plan)
      kind = plan[:kind] == :key ? 'key' : 'path'
      return false unless placement['kind'] == kind
      return true if fold_path(placement['store']) == fold_path(plan[:name])
      return false unless placement['to']
      folded = fold_path(placement['to'])
      plan[:entries].any? { |e| e[:to] && fold_path(e[:to]) == folded }
    end

    def resolve_placements!(plans, old_placements, old_links, old_keys)
      claimed = {}
      plans.reject { |plan| plan[:held] }.each do |plan|
        old_placements.each_with_index do |placement, index|
          if !claimed[index] && placement_matches?(placement, plan)
            claimed[index] = true
          end
        end
      end
      pending = []
      plans.each do |plan|
        next unless plan[:held]
        candidates = old_placements.each_with_index.select do |placement, _index|
          placement_matches?(placement, plan)
        end.map { |placement, index| [index, placement] }
        if candidates.empty?
          pending << plan
          next
        end
        stores = candidates.map { |_index, placement| fold_path(placement['store']) }.uniq
        if stores.length > 1
          settings_error!('places.yml: a held entry matches more than one previous placement')
        end
        candidates.each do |index, _placement|
          if claimed[index]
            settings_error!('places.yml: a held entry matches a previous placement already in use')
          end
          claimed[index] = true
        end
        plan[:preserved] = candidates.map { |_index, placement| placement }
        plan[:preserved].each do |placement|
          if placement['kind'] == 'key' &&
             old_keys.none? { |key| fold_path(key) == fold_path(placement['store']) }
            settings_error!('places.yml: a held key is not in the previous manifest')
          end
          if placement['to'] && !old_links.key?(placement['to'])
            settings_error!('places.yml: a held link is not in the previous manifest')
          end
        end
      end
      unless pending.empty?
        if old_placements.each_with_index.any? { |_placement, index| !claimed[index] }
          settings_error!('places.yml: a held entry cannot be matched to its previous placement')
        end
        pending.each { |plan| plan[:preserved] = [] }
      end
    end

    def build_links(plans, old_links)
      links = {}
      plans.each do |plan|
        if plan[:held]
          plan[:preserved].each do |placement|
            next unless placement['to']
            value = old_links[placement['to']]
            settings_error!('a held link is not in the previous manifest') unless value
            prefix = if placement['kind'] == 'key'
                       "#{@store}/#{KEYS_DIR}/"
                     else
                       "#{@store}/current/"
                     end
            unless value.start_with?(prefix)
              settings_error!('a held entry does not match its previous link')
            end
            links[placement['to']] = value
          end
          next
        end
        plan[:entries].each do |entry|
          next unless entry[:to]
          if entry[:kind] == :key
            links[entry[:to]] = "#{@store}/#{KEYS_DIR}/#{entry[:key]}"
          else
            links[entry[:to]] = "#{@store}/current/#{entry[:from_rel]}"
          end
        end
      end
      links
    end

    def build_placements(plans)
      plans.flat_map do |plan|
        if plan[:held]
          plan[:preserved].map do |placement|
            { 'kind' => placement['kind'], 'store' => placement['store'], 'to' => placement['to'] }
          end
        else
          plan[:entries].map do |entry|
            {
              'kind' => plan[:kind] == :key ? 'key' : 'path',
              'store' => plan[:name],
              'to' => entry[:to]
            }
          end
        end
      end
    end

    def entry_name(entry)
      return entry[:to] if entry[:to]
      return "key:#{entry[:key]}" if entry[:kind] == :key
      return entry[:display_from] if entry[:kind] == :tool
      entry[:from_rel]
    end

    def add_dest!(dests, rel)
      folded = fold_path(rel)
      dests.each do |other|
        if Paths.overlap?(folded, fold_path(other))
          settings_error!('places.yml: two placed paths overlap in the store')
        end
      end
      dests << rel
    end

    def add_recovery_files!(source, stage, dests, recovery_files)
      recovery_files.each do |rel|
        folded = fold_path(rel)
        next if dests.any? { |dest| Paths.under?(folded, fold_path(dest)) }
        next unless Files.lstat(File.join(source, rel))
        add_dest!(dests, rel)
        copy_tree_item(source, rel, stage, rel)
      end
    end

    def build_stage!(source, plans, old_commit, owner_only, recovery_files = [])
      stage = Dir.mktmpdir('.places-', @store)
      begin
        File.chmod(0o700, stage)
        dests = []
        plans.each do |plan|
          if plan[:held]
            preserve_held(plan, stage, dests, old_commit)
          elsif plan[:kind] == :path
            add_dest!(dests, plan[:name])
            copy_tree_item(source, plan[:name], stage, plan[:name])
          elsif plan[:kind] == :tool
            add_dest!(dests, plan[:name])
            entry = plan[:entries].first
            copy_tree_item(tool_source_dir(entry), entry[:tool_path], stage, plan[:name])
          end
        end
        add_recovery_files!(source, stage, dests, recovery_files)
        check_stage_owner_only!(stage, owner_only)
        scan_tree_for_secrets!(stage, 'exclude secret from bundle')
        File.chmod(0o755, stage)
      rescue StandardError
        begin
          FileUtils.rm_rf(stage)
        rescue StandardError
          nil
        end
        raise
      end
      stage
    end

    def target_matches_plans?(source, plans, target, recovery_files = [])
      sources = []
      plans.each do |plan|
        next unless plan[:kind] == :path || plan[:kind] == :tool
        if plan[:kind] == :path
          src = File.join(source, plan[:name])
        else
          entry = plan[:entries].first
          src = File.join(tool_source_dir(entry), entry[:tool_path])
        end
        sources << [plan[:name], src]
      end
      planned = sources.map { |rel, _src| fold_path(rel) }
      recovery_files.each do |rel|
        folded = fold_path(rel)
        next if planned.any? { |name| Paths.under?(folded, name) }
        next unless Files.lstat(File.join(source, rel))
        sources << [rel, File.join(source, rel)]
      end
      allowed = {}
      leaf_dirs = {}
      sources.each do |rel, src|
        parts = rel.split('/')
        parts.each_index { |index| allowed[fold_path(parts[0..index].join('/'))] = true }
        st = begin
          File.lstat(src)
        rescue SystemCallError
          nil
        end
        leaf_dirs[fold_path(rel)] = true if st && st.directory?
      end
      return false unless tree_allowed?(target, '', allowed, leaf_dirs)
      sources.all? { |rel, src| Paths.same_item?(src, File.join(target, rel), from_source: true) }
    end

    def tree_allowed?(dir, prefix, allowed, leaf_dirs)
      Dir.entries(dir).sort.each do |name|
        next if name == '.' || name == '..'
        rel = prefix.empty? ? name : "#{prefix}/#{name}"
        folded = fold_path(rel)
        return false unless allowed[folded]
        path = File.join(dir, name)
        st = begin
          File.lstat(path)
        rescue SystemCallError
          nil
        end
        return false unless st && !st.symlink?
        if st.directory?
          return false unless (st.mode & 0o777) == 0o755
          return false unless leaf_dirs[folded] || tree_allowed?(path, rel, allowed, leaf_dirs)
        elsif st.file?
          return false unless [0o444, 0o555].include?(st.mode & 0o777)
        else
          return false
        end
      end
      true
    end

    def preserve_held(plan, stage, dests, old_commit)
      return if plan[:kind] == :key
      rels = plan[:preserved].select { |placement| placement['kind'] == 'path' }.map do |placement|
        placement['store']
      end.uniq
      rels.each do |old_rel|
        settings_error!('places.yml: a held entry has no previous commit') unless old_commit
        old_path = File.join(@store, old_commit, old_rel)
        unless Files.lstat(old_path)
          settings_error!('places.yml: the previous content for a held entry is missing')
        end
        add_dest!(dests, old_rel)
        copy_tree_item(File.join(@store, old_commit), old_rel, stage, old_rel)
      end
    end

    def copy_private_item(root, rel, dest_root, dest_rel)
      copy_item(root, rel, dest_root, dest_rel, true)
    end

    def copy_tree_item(root, rel, dest_root, dest_rel)
      copy_item(root, rel, dest_root, dest_rel, false)
    end

    def copy_item(root, rel, dest_root, dest_rel, private)
      error = ->(reason, _path, _st) { copy_error!(reason, private) }
      Paths.copy_item(root, rel, dest_root, dest_rel, private: private, error: error)
    end

    def copy_error!(reason, private)
      messages = {
        link: 'places.yml: a source holds a link',
        hardlink: 'places.yml: a source holds a hard-linked file',
        control: 'places.yml: a source holds a name with a control character',
        reserved: 'places.yml: a source holds a reserved name',
        special: 'places.yml: a source holds a special file',
        parent: private ? 'places.yml: a private parent path is not a closed folder' :
                          'places.yml: a placed parent path is not a folder'
      }
      unsafe!(messages[reason] || 'places.yml: a source is not a plain file or folder')
    end

    def verify_private_tree!(root)
      error = lambda do |reason, _path, st|
        text = {
          control: 'holds an unsafe name', reserved: 'holds an unsafe name',
          link: 'holds a link', special: 'holds a special file'
        }[reason]
        unsafe!("the owner commit copy #{text}") if text
        unsafe!(st && st.file? ? 'the owner commit copy holds a file that is not a closed private file' :
                                 'the owner commit copy is not a closed folder')
      end
      Paths.verify_private_tree!(root, error: error)
    end

    def check_stage_owner_only!(stage, owner_only)
      return if owner_only.empty?
      error = lambda do |reason, _path, _st|
        unsafe!(reason == :link ? 'the prepared package contains a link' :
                                  'the prepared package contains a special file')
      end
      Paths.walk(stage, error: error) do |rel, _path, _st|
        unsafe!('the prepared package contains an owner_only item') if under_any?(rel, owner_only)
      end
    end

    def check_plain_target!(target)
      bad = Paths.dir_problem(target, Files.lstat(target), uids: [Process.euid], mode: 0o755)
      unsafe!('the store commit path is not a plain folder') if bad
    end

    def legacy_target?(target_id)
      return false unless target_id == @real_commit
      path = manifest_path(target_id)
      st = Files.lstat(path)
      return false unless st && Paths.file_problem(path, st, uid: Process.euid).nil?
      load_manifest(target_id)['tree_hash'].nil?
    end

    def legacy_release?(target_id, plans)
      return false unless legacy_target?(target_id)
      legacy = load_manifest(target_id)
      plans.any? do |plan|
        next false unless plan[:requires] && !plan[:held]
        legacy['placements'].any? { |placement| placement_matches?(placement, plan) }
      end
    end

    def tree_digest(root)
      error = lambda do |reason, _path, _st|
        unsafe!(reason == :link ? 'the store stage holds a link' : 'the store stage holds a special file')
      end
      Paths.digest(root, error: error)
    end

    def call_links(old_links, new_links, check)
      moved = UG::Links.new(@config).apply(old_links, new_links, check: check)
      unless moved.is_a?(Array)
        raise UG::Error.new(70, 'places-links', 'the links helper gave an unexpected answer',
                            'read the log and fix the program')
      end
      moved.map { |x| x.to_s }.sort.uniq
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(70, 'places-links', 'the links helper failed',
                          'read the log and fix the program')
    end

    def ensure_keys_dir!(keys)
      unless Files.lstat(keys)
        Dir.mkdir(keys, 0o755)
        File.chmod(0o755, keys)
      end
    end

    def write_key_file!(path, bytes)
      dir = File.dirname(path)
      tmp = File.join(dir, ".key-#{Process.pid}-#{rand(1_000_000)}")
      begin
        File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
          file.binmode
          file.write(bytes)
          file.flush
          file.fsync
        end
        File.chmod(0o600, tmp)
        secure_key_file!(tmp)
        File.rename(tmp, path)
        tmp = nil
      rescue UG::Error
        raise
      rescue StandardError
        unsafe!('the key file could not be written safely')
      ensure
        if tmp && Files.lstat(tmp)
          begin
            File.unlink(tmp)
          rescue SystemCallError
            nil
          end
        end
      end
    end

    def secure_key_file!(path)
      ok = begin
        system(CHMOD_BIN, '+a', "user:#{@agent} allow read", path, out: File::NULL, err: File::NULL)
      rescue StandardError
        false
      end
      unless ok && key_acl_safe?(path)
        unsafe!('the key read grant failed')
      end
    end

    def key_acl_safe?(path)
      st = begin
        File.lstat(path)
      rescue SystemCallError
        nil
      end
      return false unless st && st.file? && !st.symlink? &&
                          st.uid == Process.euid && (st.mode & 0o777) == 0o600
      out = nil
      status = nil
      begin
        out = IO.popen([LS_BIN, '-led', path], 'rb', &:read)
        status = $?
      rescue SystemCallError
        return false
      end
      return false unless status && status.success? && out.is_a?(String)
      lines = out.split("\n")
      aces = lines[1..-1].to_a.map(&:strip).reject(&:empty?)
      aces == ["0: user:#{@agent} allow read"]
    end

    def snapshot_keys!(keys_dir, stale_keys, new_names, snapshot)
      (new_names + stale_keys).uniq.each do |name|
        path = File.join(keys_dir, name)
        st = Files.lstat(path)
        if st.nil?
          snapshot[name] = nil
        else
          unsafe!('the store keys folder holds a link') if st.symlink?
          snapshot[name] = File.open(path, 'rb') { |f| f.read } if st.file?
        end
      end
    end


    def remove_stale_keys!(keys_dir, stale_names)
      stale_names.sort.each do |name|
        path = File.join(keys_dir, name)
        next unless Files.lstat(path)
        st = File.lstat(path)
        unsafe!('the store keys folder holds a link') if st.symlink?
        File.unlink(path) if st.file?
      end
    rescue SystemCallError
      raise UG::Error.new(1, 'places-manifest', 'an old key file could not be removed',
                          'check the config store and run the sync again')
    end

    # macOS checks the link's own read bits on readlink, even for a public target.
    def make_link_readable(path)
      return unless RUBY_PLATFORM.include?('darwin')
      File.lchmod(0o755, path) unless (File.lstat(path).mode & 0o777) == 0o755
    rescue SystemCallError
      unsafe!('cannot make the current link readable by the agent')
    end

    def switch_current(commit)
      current = File.join(@store, 'current')
      if commit.nil?
        File.unlink(current) if Files.lstat(current)
        return
      end
      tmp = File.join(@store, ".current-#{Process.pid}-#{rand(1_000_000)}")
      File.symlink(commit, tmp)
      begin
        make_link_readable(tmp)
        File.rename(tmp, current)
      rescue SystemCallError
        unsafe!('the config store current link could not be switched')
      ensure
        File.unlink(tmp) if Files.lstat(tmp)
      end
    end

    def prune_commits(keep_commit, also_keep = [])
      cutoff = Time.now - PRIOR_SECONDS
      referenced = applied_service_commits
      mdir = File.join(@data, MANIFEST_DIR)
      return unless Files.lstat(mdir)
      keep = Array(also_keep)
      Dir.entries(mdir).sort.each do |name|
        match = /\A([0-9a-f]{40}(?:[0-9a-f]{24})?|local-[0-9a-f]{64})\.json\z/.match(name)
        next unless match
        old = match[1]
        next if keep.include?(old)
        next if old == keep_commit || referenced.nil? || referenced.include?(old)
        mpath = File.join(mdir, name)
        mst = begin
          File.lstat(mpath)
        rescue SystemCallError
          next
        end
        next unless mst.file? && !mst.symlink?
        cdir = File.join(@store, old)
        if Files.lstat(cdir)
          cst = begin
            File.lstat(cdir)
          rescue SystemCallError
            next
          end
          next unless cst.directory? && !cst.symlink? && cst.mtime < cutoff
          unsafe!('generation in use', 'retain until reader finishes') if active_reader?(old)
          begin
            FileUtils.rm_rf(cdir)
          rescue SystemCallError
            next
          end
          begin
            File.unlink(mpath)
          rescue SystemCallError
            nil
          end
          prune_commit_private!(old)
        elsif mst.mtime < cutoff
          unsafe!('generation in use', 'retain until reader finishes') if active_reader?(old)
          begin
            File.unlink(mpath)
          rescue SystemCallError
            nil
          end
          prune_commit_private!(old)
        end
      end
    end

    def active_reader?(commit)
      targets = [File.join(@store, commit), File.join(@data, COMMITS_DIR, commit),
                 manifest_path(commit), File.join(@data, SERVICES_DIR, "#{commit}.json")]
      targets = targets.select { |path| Files.lstat(path) }
      return false if targets.empty?
      if File.directory?('/proc')
        targets.any? { |target| proc_reader?(target) }
      else
        lsof_reader?(targets)
      end
    end

    def proc_reader?(target)
      prefix = File.directory?(target) ? "#{target}/" : nil
      match = lambda do |path|
        next false if path.nil? || path.empty?
        prefix ? (path == target || path.start_with?(prefix)) : path == target
      end
      Dir.glob('/proc/[0-9]*').sort.each do |dir|
        pid = File.basename(dir).to_i
        next if pid == Process.pid
        begin
          return true if match.call(File.readlink(File.join(dir, 'cwd')))
          Dir.glob(File.join(dir, 'fd', '*')).sort.each do |fd|
            begin
              return true if match.call(File.readlink(fd))
            rescue SystemCallError
              next
            end
          end
        rescue SystemCallError
          next
        end
      end
      false
    end

    def lsof_reader?(targets)
      lsof = ['/usr/sbin/lsof', '/usr/bin/lsof'].find do |path|
        st = begin
          File.lstat(path)
        rescue SystemCallError
          nil
        end
        st && st.file? && !st.symlink? && (st.mode & 0o022) == 0 && File.executable?(path)
      end
      return true if lsof.nil?
      targets.each do |target|
        cmd = [lsof, '-nP', '-F', 'p']
        cmd += File.directory?(target) ? ['+D', target] : [target]
        out = nil
        status = nil
        begin
          Timeout.timeout(5) do
            out = IO.popen(cmd, err: File::NULL, &:read)
            status = $?
          end
        rescue Timeout::Error, SystemCallError
          return true
        end
        text = out.to_s
        return true if text.each_line.any? { |line| line.start_with?('p') }
        return true if status.nil? || (!status.success? && status.exitstatus != 1)
      end
      false
    end

    def prune_commit_private!(commit)
      copy = File.join(@data, COMMITS_DIR, commit)
      cst = begin
        File.lstat(copy)
      rescue SystemCallError
        nil
      end
      if cst && cst.directory? && !cst.symlink? && cst.uid == Process.euid
        begin
          FileUtils.rm_rf(copy)
        rescue SystemCallError
          nil
        end
      end
      manifest = File.join(@data, SERVICES_DIR, "#{commit}.json")
      mst = begin
        File.lstat(manifest)
      rescue SystemCallError
        nil
      end
      if mst && mst.file? && !mst.symlink? && mst.uid == Process.euid
        begin
          File.unlink(manifest)
        rescue SystemCallError
          nil
        end
      end
    end

    def applied_service_commits
      path = File.join(@data, 'services.applied.json')
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return []
      end
      return nil unless st.file? && !st.symlink? &&
                        st.uid == Process.euid && st.size <= 1_048_576
      doc = Files.read_json(path, 1_048_576)
      return nil unless doc.is_a?(Hash) && doc['format'] == 1
      refs = {}
      add = lambda do |value|
        refs[value] = true if value.is_a?(String) && COMMIT_RE.match?(value)
      end
      add.call(doc['commit'])
      jobs = doc['jobs'].is_a?(Hash) ? doc['jobs'] : {}
      jobs.each_value do |spec|
        next unless spec.is_a?(Hash)
        add.call(spec['commit'])
        %w[argv paths].each do |field|
          list = spec[field]
          next unless list.is_a?(Array)
          list.each do |item|
            next unless item.is_a?(String)
            [@store + '/', File.join(@data, COMMITS_DIR) + '/'].each do |prefix|
              if item.start_with?(prefix)
                add.call(item[prefix.length..-1].split('/', 2).first)
              end
            end
          end
        end
      end
      refs.keys
    rescue StandardError
      nil
    end
  end
end
