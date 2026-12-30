require 'base64'
require 'digest'
require 'fileutils'
require 'json'
require 'rbconfig'
require 'tmpdir'
require_relative 'sync'
require_relative 'tools'
require_relative 'links'
require_relative 'services'

module UG
  class Places
    COMMIT_RE = /\A(?:[0-9a-f]{40}(?:[0-9a-f]{24})?|local-[0-9a-f]{64})\z/.freeze
    IDENT_RE = /\A[a-z_][a-z0-9_-]{0,30}\z/.freeze
    SYSTEM_USERS = %w[root daemon nobody operator].freeze
    CHMOD_BIN = '/bin/chmod'.freeze
    LS_BIN = '/bin/ls'.freeze
    VERSION_RE = /\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/.freeze
    KEY_RE = /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/.freeze
    PLACE_FIELDS = %w[from to prepare requires_tool validator].freeze
    REPO_GRANT_TOP_FIELDS = %w[secret_grants grants secrets keys key_grants audience consumers access].freeze
    REPO_OVERRIDE_FIELDS = %w[security_rules rules overrides override].freeze
    REPO_GRANT_ENTRY_FIELDS = %w[audience consumer consumers grant grants secret secrets key key_name access mediated as add_key].freeze
    MIN_SECRET_SCAN = 8
    DATA_ROOTS = { 'state' => '.local/state/ug-data/', 'cache' => '.cache/ug-data/' }.freeze
    RECOVERY_FIELDS = %w[stateless trial external shared dependencies].freeze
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
    JOURNAL_FIELDS = %w[
      format kind phase plan_id old new remove_approval removals missing
      old_links new_links keep_keys stale_keys keys_before old_drop
      target_reused owner_copy_existed places_existed places_backup
      services_existed services_backup
    ].freeze
    JOURNAL_MAX = 16 * 1024 * 1024

    attr_reader :tools_info

    class Writable
      KINDS = DATA_ROOTS.keys.freeze
      MAX_PATH = 4096
      TOOL_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze

      def self.unsafe!(text, action = 'fix what the message names; nothing was changed')
        raise UG::Error.new(77, 'places-unsafe', text, action)
      end

      def self.fold(value)
        value.to_s.downcase.unicode_normalize(:nfc)
      rescue ArgumentError, Encoding::CompatibilityError
        value.to_s.downcase
      end

      def self.empty_doc
        { 'state' => [], 'cache' => [], 'writes' => [] }
      end

      def self.normalize(doc)
        return empty_doc unless doc.is_a?(Hash)
        {
          'state' => doc['state'].is_a?(Array) ? doc['state'] : [],
          'cache' => doc['cache'].is_a?(Array) ? doc['cache'] : [],
          'writes' => doc['writes'].is_a?(Array) ? doc['writes'] : []
        }
      end

      def self.plain_relative?(value)
        return false unless value.is_a?(String) && !value.empty? && value.bytesize <= MAX_PATH
        return false unless PRINTABLE_RE =~ value
        return false if value.start_with?('/') || value.end_with?('/')
        return false if value.start_with?(' ') || value.end_with?(' ')
        parts = value.split('/', -1)
        return false if parts.any? { |part| part.empty? || part == '.' || part == '..' }
        return false if parts.any? { |part| fold(part) == '.git' || fold(part).start_with?('.ug-') }
        true
      end

      def self.tool_for(kind, path)
        root = DATA_ROOTS[kind]
        return nil unless root && path.is_a?(String) && path.start_with?(root)
        rest = path[root.length..-1]
        tool, child = rest.split('/', 2)
        return nil if tool.nil? || tool.empty? || child.nil? || child.empty?
        return nil unless TOOL_RE =~ tool
        tool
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
          'state' => d['state'].select { |p| p.is_a?(String) }.sort,
          'cache' => d['cache'].select { |p| p.is_a?(String) }.sort,
          'writes' => writes.sort_by { |w| [w['tool'], w['kind'], w['path']] }
        }
      end

      def self.load(raw)
        return empty_doc if raw.nil?
        invalid = 'the places manifest holds invalid writable data'
        unless raw.is_a?(Hash) && raw.keys.all? { |key| %w[state cache writes].include?(key) }
          raise UG::Error.new(78, 'places-invalid', invalid, 'run ug-sync again')
        end
        KINDS.each do |kind|
          list = raw.key?(kind) ? raw[kind] : []
          unless list.is_a?(Array) && list.all? { |path| plain_relative?(path) && tool_for(kind, path) }
            raise UG::Error.new(78, 'places-invalid', invalid, 'run ug-sync again')
          end
        end
        writes = raw.key?('writes') ? raw['writes'] : []
        valid_writes = writes.is_a?(Array) && writes.all? do |write|
          write.is_a?(Hash) && write.size == 3 && KINDS.include?(write['kind']) &&
            write['tool'].is_a?(String) && TOOL_RE =~ write['tool'] &&
            plain_relative?(write['path'])
        end
        unless valid_writes
          raise UG::Error.new(78, 'places-invalid', invalid, 'run ug-sync again')
        end
        {
          'state' => (raw['state'] || []).dup,
          'cache' => (raw['cache'] || []).dup,
          'writes' => writes.map do |write|
            { 'tool' => write['tool'], 'kind' => write['kind'], 'path' => write['path'] }
          end
        }
      end

      def self.overlap_any?(path, others)
        folded = fold(path)
        Array(others).any? do |other|
          next false unless other.is_a?(String) && !other.empty?
          o = fold(other)
          folded == o || folded.start_with?(o + '/') || o.start_with?(folded + '/')
        end
      end

      def self.validate_lexical!(doc, protected: [])
        d = normalize(doc)
        protected_list = Array(protected).select { |p| p.is_a?(String) }
        KINDS.each do |kind|
          unless d[kind].is_a?(Array)
            unsafe!('data path outside assigned subdir', 'use the declared narrow data subdir')
          end
          d[kind].each do |path|
            unless plain_relative?(path) && tool_for(kind, path)
              unsafe!('data path outside assigned subdir', 'use the declared narrow data subdir')
            end
            if overlap_any?(path, protected_list)
              unsafe!('write path overlaps a protected path', 'keep writes out of protected paths')
            end
          end
        end
        unless d['writes'].is_a?(Array)
          unsafe!('write path is outside the declared data directories',
                  'declare a separate state or cache directory for this tool and keep writes inside it')
        end
        d['writes'].each do |write|
          unless write.is_a?(Hash) && write.size == 3 &&
                 KINDS.include?(write['kind']) && write['tool'].is_a?(String) &&
                 TOOL_RE =~ write['tool'] && plain_relative?(write['path'])
            unsafe!('write path is outside the declared data directories',
                    'declare a separate state or cache directory for this tool and keep writes inside it')
          end
          roots = d[write['kind']].select { |root| tool_for(write['kind'], root) == write['tool'] }
          path = write['path']
          unless roots.any? { |root| path == root || path.start_with?(root + '/') }
            unsafe!('write path is outside the declared data directories',
                    'declare a separate state or cache directory for this tool and keep writes inside it')
          end
          if overlap_any?(path, protected_list)
            unsafe!('write path overlaps a protected path', 'keep writes out of protected paths')
          end
        end
        report(d)
      end

      def initialize(doc, home:, protected: [], protected_roots: [], uid: nil)
        unless home.is_a?(String) && home.start_with?('/') && home.length > 1 && PRINTABLE_RE =~ home
          self.class.unsafe!('data parent not trusted',
                             'use a plain folder owned by the account without group or other write access')
        end
        @home = home.end_with?('/') ? home[0...-1] : home
        @doc = self.class.normalize(doc)
        @protected = Array(protected).select { |p| p.is_a?(String) && !p.empty? }
        @protected_roots = Array(protected_roots).select { |p| p.is_a?(String) && p.start_with?('/') }.map do |root|
          root.end_with?('/') && root.length > 1 ? root[0...-1] : root
        end
        @uid = uid
        @real_home = nil
      end

      def report
        self.class.report(@doc)
      end

      def check_write!(tool, kind, path)
        unless kind.is_a?(String) && KINDS.include?(kind) && tool.is_a?(String) && TOOL_RE =~ tool
          self.class.unsafe!('write path is outside the declared data directories',
                             'declare a separate state or cache directory for this tool and keep writes inside it')
        end
        rel = relative_candidate(path)
        roots = @doc[kind].select do |root|
          self.class.plain_relative?(root) && self.class.tool_for(kind, root) == tool
        end
        matched = roots.any? { |root| rel == root || rel.start_with?(root + '/') }
        unless matched
          self.class.unsafe!('write path is outside the declared data directories',
                             'declare a separate state or cache directory for this tool and keep writes inside it')
        end
        if protected_overlap?(rel)
          self.class.unsafe!('write path overlaps a protected path', 'keep writes out of protected paths')
        end
        check_home!
        check_absolute_protection!(rel)
        walk_disk!(rel, false)
        { 'ok' => true, 'tool' => tool, 'kind' => kind, 'path' => rel }
      end

      def validate_layout!(tools: nil)
        filter = tools.nil? ? nil : Array(tools).map(&:to_s)
        out = { 'state' => [], 'cache' => [], 'writes' => [] }
        need_home = false
        KINDS.each do |kind|
          @doc[kind].each do |path|
            tool = self.class.tool_for(kind, path)
            next if filter && tool && !filter.include?(tool)
            unless self.class.plain_relative?(path) && tool
              self.class.unsafe!('data path outside assigned subdir', 'use the declared narrow data subdir')
            end
            need_home = true
            if protected_overlap?(path)
              self.class.unsafe!('write path overlaps a protected path', 'keep writes out of protected paths')
            end
            out[kind] << path
          end
        end
        writes = []
        @doc['writes'].each do |write|
          if filter && write.is_a?(Hash) && write['tool'].is_a?(String) && !filter.include?(write['tool'])
            next
          end
          writes << write
        end
        need_home = true unless writes.empty?
        check_home! if need_home
        KINDS.each do |kind|
          out[kind].each do |rel|
            check_absolute_protection!(rel)
            walk_disk!(rel, true)
          end
        end
        writes.each do |write|
          res = check_write!(write.is_a?(Hash) ? write['tool'] : nil,
                             write.is_a?(Hash) ? write['kind'] : nil,
                             write.is_a?(Hash) ? write['path'] : nil)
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
        unless path.is_a?(String) && !path.empty? && path.bytesize <= MAX_PATH && PRINTABLE_RE =~ path
          self.class.unsafe!('data path outside assigned subdir', 'use the declared narrow data subdir')
        end
        if path.start_with?('/')
          unless path == @home || path.start_with?(@home + '/')
            self.class.unsafe!('data path outside assigned subdir', 'use the declared narrow data subdir')
          end
          rel = path == @home ? '' : path[(@home.length + 1)..-1]
        else
          rel = path
        end
        if rel.empty?
          self.class.unsafe!('data path outside assigned subdir', 'use the declared narrow data subdir')
        end
        parts = rel.split('/', -1)
        if parts.any? { |part| part.empty? || part == '.' || part == '..' }
          self.class.unsafe!('data path outside assigned subdir', 'use the declared narrow data subdir')
        end
        if parts.any? { |part| self.class.fold(part) == '.git' || self.class.fold(part).start_with?('.ug-') }
          self.class.unsafe!('write path is outside the declared data directories',
                             'declare a separate state or cache directory for this tool and keep writes inside it')
        end
        rel
      end

      def protected_overlap?(rel)
        self.class.overlap_any?(rel, @protected)
      end

      def overlaps_absolute?(path, root)
        path == root || path.start_with?(root + '/') || root.start_with?(path + '/')
      end

      def inside_absolute?(path, root)
        path == root || path.start_with?(root + '/')
      end

      def protected_roots_with_real
        @protected_roots.map do |root|
          real = begin
            File.realpath(root)
          rescue SystemCallError
            root
          end
          [root, real]
        end
      end

      def check_absolute_protection!(rel)
        roots = protected_roots_with_real
        return if roots.empty?
        paths = [File.join(@home, rel)]
        paths << File.join(@real_home, rel) if @real_home
        paths.each do |path|
          roots.each do |lexical, real|
            if overlaps_absolute?(path, lexical) || overlaps_absolute?(path, real)
              self.class.unsafe!('write path overlaps a protected path', 'keep writes out of protected paths')
            end
          end
        end
      end

      def check_home!
        st = lstat_path(@home)
        unless st && st.directory? && !st.symlink?
          self.class.unsafe!('data parent not trusted',
                             'use a plain folder owned by the account without group or other write access')
        end
        check_owner_mode!(st)
        real = begin
          File.realpath(@home)
        rescue SystemCallError
          nil
        end
        unless real
          self.class.unsafe!('data parent not trusted',
                             'use a plain folder owned by the account without group or other write access')
        end
        @real_home = real
      end

      def check_owner_mode!(st)
        if @uid && st.uid != @uid
          self.class.unsafe!('data parent not trusted',
                             'use a plain folder owned by the account without group or other write access')
        end
        if (st.mode & 0o022) != 0
          self.class.unsafe!('data parent not trusted',
                             'use a plain folder owned by the account without group or other write access')
        end
      end

      def lstat_path(path)
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue SystemCallError
        self.class.unsafe!('data parent not trusted',
                           'use a plain folder owned by the account without group or other write access')
      end

      def walk_disk!(rel, for_root)
        parts = rel.split('/')
        cur = @home
        existing = []
        parts.each_with_index do |part, index|
          cur = File.join(cur, part)
          final = index == parts.length - 1
          st = lstat_path(cur)
          if st.nil?
            verify_existing!(existing) unless existing.empty?
            return
          end
          if st.symlink?
            self.class.unsafe!('data path outside assigned subdir', 'use the declared narrow data subdir')
          end
          if !final || for_root
            unless st.directory?
              self.class.unsafe!('data parent not trusted',
                                 'use a plain folder owned by the account without group or other write access')
            end
            check_owner_mode!(st)
          elsif st.directory?
            check_owner_mode!(st)
          end
          existing << part
        end
        verify_existing!(existing)
      end

      def verify_existing!(existing)
        path = File.join(@home, *existing)
        real = begin
          File.realpath(path)
        rescue SystemCallError
          nil
        end
        unless real
          self.class.unsafe!('data parent not trusted',
                             'use a plain folder owned by the account without group or other write access')
        end
        expected = @real_home ? File.join(@real_home, *existing) : nil
        if expected && real != expected
          self.class.unsafe!('data path outside assigned subdir', 'use the declared narrow data subdir')
        end
        protected_roots_with_real.each do |lexical, root_real|
          if inside_absolute?(path, lexical) || inside_absolute?(real, root_real)
            self.class.unsafe!('write path overlaps a protected path', 'keep writes out of protected paths')
          end
        end
      end

      def check_data_boundaries!
        seen = {}
        KINDS.each do |kind|
          @doc[kind].each do |rel|
            tool = self.class.tool_for(kind, rel)
            next unless tool
            key = "#{kind}/#{tool}"
            next if seen[key]
            seen[key] = true
            rel_root = "#{DATA_ROOTS[kind]}#{tool}"
            root = File.join(@home, rel_root)
            st = lstat_path(root)
            next unless st
            unless st.directory? && !st.symlink?
              self.class.unsafe!('data parent not trusted',
                                 'use a plain folder owned by the account without group or other write access')
            end
            walk_data_boundary!(root, rel_root)
          end
        end
      end

      def walk_data_boundary!(dir, rel)
        Dir.children(dir).sort.each do |name|
          path = File.join(dir, name)
          child_rel = "#{rel}/#{name}"
          st = lstat_path(path)
          next unless st
          if st.symlink?
            self.class.unsafe!("symlink in the data boundary at #{child_rel}; replace it with a real path")
          end
          unless st.directory? || st.file?
            self.class.unsafe!("#{child_rel} is not a plain file or folder")
          end
          if st.file?
            if st.nlink > 1
              self.class.unsafe!("#{child_rel} is a hard link")
            end
            if (st.mode & 0o111) != 0
              self.class.unsafe!("executable in data boundary: #{child_rel}")
            end
          end
          walk_data_boundary!(path, child_rel) if st.directory?
        end
      rescue SystemCallError
        self.class.unsafe!('data parent not trusted',
                           'use a plain folder owned by the account without group or other write access')
      end
    end

    def initialize(config, data, store)
      unless config.is_a?(Hash)
        settings_error!('host settings must be a map')
      end
      account = config['account']
      unless account.is_a?(Hash)
        settings_error!('account settings are missing')
      end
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
      @key_dir = nil
      unless config['key_dir'].nil?
        @key_dir = absolute_path(config['key_dir'], 'key_dir')
      end
      @secret_grants = UG.secret_grants(config)
      @validators = UG.validators(config)
      @security_rules = []
      if config.key?('security_rules')
        raw_rules = config['security_rules']
        settings_error!('host security_rules must be a list of home paths') unless raw_rules.is_a?(Array)
        raw_rules.each do |rule_path|
          unless relative_name?(rule_path)
            settings_error!('host security_rules must be plain home-relative paths')
          end
        end
        @security_rules = raw_rules.uniq
      end
      @owner_secret_names = config['secrets'].is_a?(Hash) ? config['secrets'].keys.select { |k| k.is_a?(String) } : []
      @secret_state = nil
      @previous_had_tools = false
      @previous_wish_pending = false
      @had_tools = false
      @had_places = false
      @had_services = false
      @wish_pending = false
      @tree_hash = nil
      @real_commit = nil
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
      doc.is_a?(Hash) && doc['format'] == 1 &&
        doc['plan_id'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(doc['plan_id']) &&
        doc['removals'].is_a?(Array) && doc['removals'].uniq.length == doc['removals'].length &&
        doc['removals'].all? { |r| r.is_a?(String) && r.match?(/\A(?:place|service|tool):[^\x00-\x1f\x7f]{1,500}\z/) } &&
        doc['missing'].is_a?(Array) && doc['missing'].uniq.length == doc['missing'].length &&
        doc['missing'].all? { |m| %w[places.yml services.yml].include?(m) } &&
        (!doc['removals'].empty? || !doc['missing'].empty?) &&
        doc['dependents'].is_a?(Array) && doc['dependents'].empty? &&
        doc['source_id'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(doc['source_id']) &&
        (doc['branch'].nil? || doc['branch'].is_a?(String)) &&
        (doc['active'].nil? || (doc['active'].is_a?(String) && /\A(?:[0-9a-f]{40}(?:[0-9a-f]{24})?|local-[0-9a-f]{64})\z/.match?(doc['active']))) &&
        doc['candidate'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(doc['candidate']) &&
        doc['installation'].is_a?(String) && !doc['installation'].empty?
    end

    def self.write_approval(data, withdrawal, now: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'))
      unless withdrawal_doc?(withdrawal)
        raise Error.new(78, 'withdrawal', 'withdrawal plan is not valid', 'run ug-sync --check again')
      end
      dir = data.to_s
      st = begin
        File.lstat(dir)
      rescue SystemCallError
        nil
      end
      unless st && st.directory? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o700
        raise Error.new(77, 'withdrawal-unsafe', 'the owner data folder is missing or unsafe', 'check the installation')
      end
      path = approval_path(dir)
      existing = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue SystemCallError
        raise Error.new(77, 'withdrawal-unsafe', 'the withdrawal approval path cannot be read', 'fix what the message names')
      end
      if existing && !(existing.file? && !existing.symlink? && existing.uid == Process.euid)
        raise Error.new(77, 'withdrawal-unsafe', 'the withdrawal approval is not a plain owner file', 'fix what the message names')
      end
      doc = withdrawal.merge('approved_at' => now)
      UG.atomic(path, JSON.generate(doc) + "\n", 0o600)
      doc
    end

    def self.read_approval(data)
      path = approval_path(data)
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue SystemCallError
        raise Error.new(77, 'withdrawal-unsafe', 'the withdrawal approval path cannot be read', 'fix what the message names')
      end
      return nil unless st
      unless st.file? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o600 && st.size <= 65_536
        raise Error.new(77, 'withdrawal-unsafe', 'the withdrawal approval is not a plain owner file', 'fix what the message names')
      end
      raw = File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(65_537) }
      unless raw.is_a?(String) && raw.bytesize <= 65_536
        raise Error.new(77, 'withdrawal-unsafe', 'the withdrawal approval is not valid', 'fix what the message names')
      end
      doc = JSON.parse(raw)
      unless withdrawal_doc?(doc)
        raise Error.new(77, 'withdrawal-unsafe', 'the withdrawal approval is not valid', 'fix what the message names')
      end
      doc
    rescue JSON::ParserError
      raise Error.new(77, 'withdrawal-unsafe', 'the withdrawal approval is not valid', 'fix what the message names')
    end

    def self.remove_approval(data)
      path = approval_path(data)
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return
      end
      File.unlink(path) if st.file? && !st.symlink?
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
        raise Error.new(78, 'withdrawal', 'withdrawal not approved', 'record explicit owner withdrawal with the previewed plan id')
      end
      unless w['dependents'].is_a?(Array) && w['dependents'].empty?
        raise Error.new(2, 'withdrawal-dependent', 'dependent items remain', 'remove dependents with owner approval')
      end
      write_approval(data, w)
    end

    def deliver(dir, commit, check: false)
      check = check ? true : false
      commit = commit.to_s
      unless COMMIT_RE =~ commit
        settings_error!('the commit id is not a valid lowercase hex commit')
      end
      @real_commit = commit
      source = existing_directory(dir, 'source snapshot')
      validate_store!(false)
      @secret_state = UG::Secrets.reconcile!(@config, @data, check: check)
      UG::Secrets.remove_revoked_keys!(@store, @secret_state) unless check
      scan_config_for_secrets!
      scan_wish_for_secrets!
      current = current_commit
      if check
        check_journal!(current)
      else
        reconcile_journal!(current)
      end
      old_commit = current_commit
      old = load_manifest(old_commit)
      old_links = old['links']
      old_keys = old['keys']
      old_drop = old['drop']
      @previous_had_tools = old['had_tools'] == true
      @previous_wish_pending = old['wish_pending'] == true

      tools_path = File.join(source, 'tools.yml')
      places_path = File.join(source, 'places.yml')
      services_path = File.join(source, 'services.yml')
      @had_places = exists_lstat?(places_path) ? true : false
      @had_services = exists_lstat?(services_path) ? true : false
      tools_missing = !exists_lstat?(tools_path) &&
                      (@previous_had_tools == true || @previous_wish_pending == true ||
                       exists_lstat?(File.join(@root, 'wish', 'tools.json')))
      if old_commit.nil? && !exists_lstat?(places_path) && !exists_lstat?(services_path) && !exists_lstat?(tools_path)
        raise Error.new(78, 'source-root', 'required root missing', 'push required declarations')
      end
      old_services, old_services_present = load_old_services(old_commit)

      tools = parse_tools(source)
      @had_tools = @tools_info[:present]
      @wish_pending = !@tools_info[:present] && @tools_info[:needed]
      @tools_manifest = @tools_info[:list].map do |entry|
        { 'name' => entry['name'], 'version' => entry['version'], 'state' => entry['state'] || 'active',
          'request' => Digest::SHA256.hexdigest(JSON.generate(entry)) }
      end
      old_tools = Array(old['tools'])
      if old_tools.empty?
        wish_pair = UG::Tools.read_wish(@root)
        if wish_pair.is_a?(Array) && wish_pair[0].is_a?(Hash) && wish_pair[0]['tools'].is_a?(Array)
          old_tools = wish_pair[0]['tools'].select { |entry| entry.is_a?(Hash) && entry['name'].is_a?(String) }.map do |entry|
            { 'name' => entry['name'], 'version' => entry['version'], 'state' => entry['state'] || 'active' }
          end
        end
      end
      manifest = parse_places(source, tools)
      entries = manifest[:entries]
      owner_only = manifest[:owner_only]
      recovery_files = manifest[:recovery_files] || []
      services = parse_services(source, tools, owner_only)
      tool_dependents = tool_dependents_for(@tools_info[:list], entries, services)
      unless check
        tool_dependents.each do |tool_name, deps|
          next if deps.empty?
          raise UG::Error.new(2, 'tool-dependents',
                              "tool #{tool_name} is in use by #{deps.join(', ')}",
                              'remove or change the dependent places or services first')
        end
      end
      owner_real = owner_only_realpaths(source, owner_only)
      scan_source_for_secrets!(source, recovery_files, owner_only)
      check_grants_outside_source!(source)

      groups = group_entries(entries)
      validate_store_groups!(groups)
      validate_sources!(source, groups, owner_only, owner_real)

      plans = plan_groups(groups)
      resolve_placements!(plans, old['placements'], old_links, old_keys)
      new_links = build_links(plans, old_links)
      writable_doc = manifest[:writable]
      # A held placement can retain a different home name from the requested one.
      protected_paths = entries.map { |entry| entry[:to] }.compact | new_links.keys | @security_rules
      writable = declared_writable_paths(writable_doc)
      if !writable.empty?
        check_path_set!(writable + protected_paths, 'places.yml: writable and protected paths must be separate: not an owner config file', false, 'place it from the owner config repository')
      end
      unless Writable.empty?(writable_doc)
        Writable.validate_lexical!(writable_doc, protected: protected_paths)
      end
      entries.each do |entry|
        to = entry[:to]
        next unless to.is_a?(String)
        folded = fold_path(to)
        next unless DATA_ROOTS.each_key.any? { |kind| folded.start_with?(DATA_ROOTS[kind]) }
        unsafe!('places.yml: a managed setting cannot be placed in writable state',
                'keep managed settings out of writable state folders')
      end
      placements = build_placements(plans)
      old_places_expected = old['had_places'] == true || !old['links'].empty? || !old['keys'].empty? || !old['placements'].empty?
      missing = []
      missing << 'places.yml' if !exists_lstat?(places_path) && old_places_expected
      old_services_expected = old['had_services'] == true || !old_services.empty?
      services_history_unknown = !old_commit.nil? && !old_services_present && old['had_services'] != false
      if services_history_unknown && exists_lstat?(services_path)
        if old['had_services'] == true
          settings_error!('the previous services manifest is missing', 'restore the previous services manifest before delivering')
        else
          settings_error!('service history is unknown', 'restore the previous services manifest before delivering')
        end
      end
      missing << 'services.yml' if !exists_lstat?(services_path) && (old_services_expected || services_history_unknown)
      missing << 'tools.yml' if tools_missing
      old_tool_map = {}
      old_tools.each { |entry| old_tool_map[entry['name']] = entry if entry.is_a?(Hash) && entry['name'].is_a?(String) }
      tool_removals = @tools_info[:list].select do |entry|
        next false unless entry['state'] == 'absent'
        previous = old_tool_map[entry['name']]
        previous_state = previous.nil? ? nil : (previous['state'] || 'active')
        previous_state != 'absent'
      end.map { |entry| "tool:#{entry['name']}" }
      withdrawal = build_withdrawal(source, old_commit, old, old_services, services, placements, missing,
                                    tool_removals, tool_dependents)
      placed_names = []
      held_names = []
      plans.each do |plan|
        plan[:entries].each do |entry|
          name = entry_name(entry)
          if plan[:held]
            held_names << name
          else
            placed_names << name
          end
        end
      end
      placed_names = placed_names.sort.uniq
      held_names = held_names.sort.uniq

      if check
        call_links(old_links, new_links, true)
        result = { 'placed' => placed_names, 'held' => held_names, 'moved' => [] }
        preview_dependents = tool_dependents_for(@tools_info[:list], entries, services, all: true)
        result['tools'] = tool_lifecycle_preview(@tools_info[:list], old_tools, preview_dependents)
        if withdrawal
          result['withdrawal'] = withdrawal
          result['removals'] = withdrawal['removals']
          result['plan_id'] = withdrawal['plan_id']
        end
        return result
      end

      approved_withdrawal = false
      if withdrawal
        removals = withdrawal['removals']
        if missing.include?('tools.yml')
          raise Error.new(78, 'tools-missing', 'missing tools.yml', 'restore tools.yml')
        end
        approval = nil
        if !removals.empty? || missing.include?('places.yml') || missing.include?('services.yml')
          approval = UG::Places.read_approval(@data)
        end
        approved = !approval.nil? && approval_matches?(approval, withdrawal)
        if (missing.include?('places.yml') || missing.include?('services.yml'))
          unless approved
            if missing.include?('places.yml')
              settings_error!('missing places.yml', 'restore places.yml or approve withdrawal')
            else
              settings_error!('missing services.yml', 'restore services.yml or approve withdrawal')
            end
          end
          approved_withdrawal = true
        end
        unless withdrawal['dependents'].empty?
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

      unless check || tool_removals.empty?
        tool_removals.each do |removal|
          name = removal.sub(/\Atool:/, '')
          next unless UG::Tools.path_in_use?(UG::Tools.tool_dir(@root, name))
          raise Error.new(2, 'tool-in-use', "tool #{name} is in use", 'stop the consumer first')
        end
      end

      preserved_keys = plans.select { |plan| plan[:held] }
                             .flat_map { |plan| plan[:preserved] }
                             .select { |p| p['kind'] == 'key' }
                             .map { |p| p['store'] }.uniq
      prepare_keys = {}
      plans.each do |plan|
        if plan[:kind] == :key && !plan[:held]
          UG::Secrets.ensure_not_revoked!(@data, plan[:name])
          prepare_keys[plan[:name]] = read_key(plan[:name])
        end
      end
      keep_keys = (prepare_keys.keys + preserved_keys).sort.uniq
      keep_folds = keep_keys.map { |name| fold_path(name) }
      stale_keys = (old_keys | old_drop).reject { |name| keep_folds.include?(fold_path(name)) }.sort.uniq

      if old_commit && old['tree_hash'] &&
         (plans.any? { |plan| plan[:held] } || (old['real_commit'] && old_commit != old['real_commit']))
        current_hash = begin
          tree_digest(File.join(@store, old_commit))
        rescue SystemCallError
          settings_error!('the store already holds different content for this commit')
        end
        if current_hash != old['tree_hash']
          settings_error!('the store already holds different content for this commit')
        end
      end

      @tree_hash = nil
      stage = nil
      created_target = nil
      key_snapshot = {}
      journal_written = false
      manifest_old = nil
      manifest_existed = false
      manifest_written = false
      services_manifest_path = nil
      services_manifest_old = nil
      services_manifest_existed = false
      services_manifest_written = false
      commit_copy_created = nil
      links_applied = false
      switched = false
      begin
        validate_store!(true)
        legacy_release = false
        if plans.any? { |plan| plan[:held] }
          stage = build_stage!(source, plans, old_commit, owner_only, recovery_files)
          stage_hash = tree_digest(stage)
          commit = Digest::SHA256.hexdigest("ug-generation\n#{@real_commit}\n#{stage_hash}")
          @tree_hash = stage_hash
        else
          commit = @real_commit
        end
        target = File.join(@store, commit)
        reuse = false
        if exists_lstat?(target)
          check_plain_target!(target)
          if stage
            unless same_tree?(stage, target)
              settings_error!('the store already holds different content for this commit')
            end
            reuse = true
            FileUtils.rm_rf(stage)
            stage = nil
          elsif plans.none? { |plan| plan[:requires] }
            check_stage_owner_only!(target, owner_only)
            unless target_matches_plans?(source, plans, target, recovery_files)
              settings_error!('the store already holds different content for this commit')
            end
            reuse = true
          else
            stage = build_stage!(source, plans, old_commit, owner_only, recovery_files)
            @tree_hash = tree_digest(stage)
            unless same_tree?(stage, target)
              if legacy_release?(commit, plans)
                legacy_release = true
              else
                settings_error!('the store already holds different content for this commit')
              end
            end
            unless legacy_release
              reuse = true
              FileUtils.rm_rf(stage)
              stage = nil
            end
          end
        elsif stage.nil?
          stage = build_stage!(source, plans, old_commit, owner_only, recovery_files)
        end
        if legacy_release
          commit = Digest::SHA256.hexdigest("ug-generation\n#{@real_commit}\n#{@tree_hash}")
          target = File.join(@store, commit)
          if exists_lstat?(target)
            check_plain_target!(target)
            unless same_tree?(stage, target)
              settings_error!('the store already holds different content for this commit')
            end
            reuse = true
            FileUtils.rm_rf(stage)
            stage = nil
          end
        end
        @tree_hash = tree_digest(stage || target) if @tree_hash.nil?
        validate_native_entries!(stage || target, plans, source)

        keys_dir = File.join(@store, KEYS_DIR)
        snapshot_keys!(keys_dir, stale_keys, prepare_keys.keys, key_snapshot)
        mpath = manifest_path(commit)
        services_manifest_path = File.join(@data, SERVICES_DIR, "#{commit}.json")
        if exists_lstat?(mpath)
          st = File.lstat(mpath)
          unless st.file? && !st.symlink? && st.uid == Process.euid
            unsafe!('the places manifest path is not a plain owner file')
          end
          manifest_existed = true
          manifest_old = File.open(mpath, 'rb') { |f| f.read }
        end
        if exists_lstat?(services_manifest_path)
          st = File.lstat(services_manifest_path)
          unless st.file? && !st.symlink? && st.uid == Process.euid
            unsafe!('the services manifest path is not a plain owner file')
          end
          services_manifest_existed = true
          services_manifest_old = File.open(services_manifest_path, 'rb') { |f| f.read }
        end
        owner_copy_existed = exists_lstat?(File.join(@data, COMMITS_DIR, commit))
        keys_before = {}
        key_snapshot.each do |name, bytes|
          keys_before[name] = bytes.nil? ? nil : Base64.strict_encode64(bytes)
        end
        journal = {
          'format' => 1,
          'kind' => approved_withdrawal ? 'withdrawal' : 'delivery',
          'phase' => 'prepared',
          'plan_id' => approved_withdrawal ? withdrawal['plan_id'] :
            Digest::SHA256.hexdigest(JSON.generate(['delivery', old_commit, commit, new_links, keep_keys, stale_keys])),
          'old' => old_commit,
          'new' => commit,
          'remove_approval' => approved_withdrawal ? true : false,
          'removals' => withdrawal ? withdrawal['removals'] : [],
          'missing' => withdrawal ? withdrawal['missing'] : [],
          'old_links' => old_links || {},
          'new_links' => new_links,
          'keep_keys' => keep_keys,
          'stale_keys' => stale_keys,
          'keys_before' => keys_before,
          'old_drop' => old_drop || [],
          'target_reused' => reuse == true,
          'owner_copy_existed' => owner_copy_existed,
          'places_existed' => manifest_existed,
          'places_backup' => manifest_existed ? Base64.strict_encode64(manifest_old) : nil,
          'services_existed' => services_manifest_existed,
          'services_backup' => services_manifest_existed ? Base64.strict_encode64(services_manifest_old) : nil
        }
        write_journal(journal)
        journal_written = true
        advance_journal!(journal, 'links')

        UG::Secrets.record_grants!(@data, @secret_grants, prepare_keys.keys) unless check
        make_link_readable(File.join(@store, 'current')) if old_commit
        moved = call_links(old_links, new_links, false)
        links_applied = true
        advance_journal!(journal, 'keys')

        ensure_keys_dir!(keys_dir)
        prepare_keys.keys.sort.each do |name|
          UG::Secrets.ensure_not_revoked!(@data, name)
          path = File.join(keys_dir, name)
          next if key_snapshot[name] == prepare_keys[name] && key_acl_safe?(path)
          write_key_file!(path, prepare_keys[name])
        end
        advance_journal!(journal, 'manifest')

        write_manifest!(mpath, commit, new_links, keep_keys, stale_keys, placements, writable_doc)
        manifest_written = true
        advance_journal!(journal, 'owner')

        commit_copy_created = stage_owner_only!(source, owner_only, commit)
        advance_journal!(journal, 'services')
        write_services_manifest!(services_manifest_path, commit, services, owner_only, tools, writable_doc, protected_paths)
        services_manifest_written = true
        advance_journal!(journal, 'target')

        if reuse
          target = nil
        else
          File.rename(stage, target)
          stage = nil
          created_target = target
        end
        advance_journal!(journal, 'switched')

        switch_current(commit)
        switched = true
        verify_pair!(commit, plans)
        advance_journal!(journal, 'cleanup')

        remove_stale_keys!(keys_dir, stale_keys)
        unless stale_keys.empty? && old_drop.empty?
          write_manifest!(mpath, commit, new_links, keep_keys, [], placements, writable_doc)
        end
        prune_commits(commit, [old_commit])
        if approved_withdrawal
          UG::Places.remove_approval(@data) rescue nil
        end
        begin
          clear_journal!
        rescue StandardError
          nil
        end
        journal_written = false
        begin
          prune_commits(commit)
        rescue StandardError
          nil
        end
        links_applied = false
        result = { 'placed' => placed_names, 'held' => held_names, 'moved' => moved }
        result['writable'] = Writable.report(writable_doc) unless Writable.empty?(writable_doc)
        result
      rescue StandardError
        rollback_failed = false
        if switched
          begin
            switch_current(old_commit)
          rescue StandardError
            rollback_failed = true
          end
        end
        if links_applied
          begin
            call_links(new_links, old_links, false)
          rescue StandardError
            rollback_failed = true
          end
        end
        unless key_snapshot.empty?
          begin
            restore_keys!(key_snapshot)
          rescue StandardError
            rollback_failed = true
          end
        end
        if manifest_written
          begin
            restore_manifest!(mpath, manifest_existed, manifest_old)
          rescue StandardError
            rollback_failed = true
          end
        end
        if services_manifest_written
          begin
            restore_manifest!(services_manifest_path, services_manifest_existed, services_manifest_old)
          rescue StandardError
            rollback_failed = true
          end
        end
        if commit_copy_created
          begin
            FileUtils.rm_rf(commit_copy_created)
          rescue StandardError
            rollback_failed = true
          end
        end
        if created_target
          begin
            FileUtils.rm_rf(created_target)
          rescue StandardError
            rollback_failed = true
          end
        end
        if journal_written && !rollback_failed
          clear_journal! rescue nil
        end
        if rollback_failed
          raise UG::Error.new(70, 'places-rollback',
                              'the places step failed and could not be rolled back',
                              'read the log and check the agent home links')
        end
        raise
      ensure
        if stage && exists_lstat?(stage)
          FileUtils.rm_rf(stage) rescue nil
        end
      end
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(70, 'places-failed',
                          'the places step failed',
                          'read the log and fix the program')
    end

    def source_id(commit = nil)
      return nil if commit.nil? || commit.to_s.empty?
      commit = commit.to_s
      unless COMMIT_RE =~ commit
        settings_error!('the active commit is not valid')
      end
      dir = File.join(@store, commit)
      begin
        st = File.lstat(dir)
      rescue Errno::ENOENT, Errno::ENOTDIR
        settings_error!('the active commit folder is missing')
      end
      unless st.directory? && !st.symlink?
        unsafe!('the active commit folder is not a plain folder')
      end
      load_manifest(commit)['source_id']
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(70, 'places-source-id', 'the source id could not be read',
                          'check the config store')
    end

    def source_commit(commit = nil)
      return nil if commit.nil? || commit.to_s.empty?
      commit = commit.to_s
      unless COMMIT_RE =~ commit
        settings_error!('the active commit is not valid')
      end
      dir = File.join(@store, commit)
      begin
        st = File.lstat(dir)
      rescue Errno::ENOENT, Errno::ENOTDIR
        settings_error!('the active commit folder is missing')
      end
      unless st.directory? && !st.symlink?
        unsafe!('the active commit folder is not a plain folder')
      end
      load_manifest(commit)['real_commit']
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(70, 'places-source-commit', 'the source commit could not be read',
                          'check the config store')
    end

    def clear_wish_pending
      target = current_commit
      return if target.nil?
      path = manifest_path(target)
      st = begin
        File.lstat(path)
      rescue SystemCallError
        return
      end
      return unless st.file? && !st.symlink? && st.uid == Process.euid
      doc = begin
        JSON.parse(File.open(path, 'rb') { |f| f.read })
      rescue SystemCallError, JSON::ParserError
        return
      end
      return unless doc.is_a?(Hash) && doc['wish_pending'] == true
      doc['wish_pending'] = false
      begin
        UG.atomic(path, JSON.generate(doc), 0o600)
      rescue UG::Error, SystemCallError
        nil
      end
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

    def withdrawal_unsafe!(text)
      raise UG::Error.new(77, 'withdrawal-unsafe', text, 'fix what the message names')
    end

    def journal_invalid!
      withdrawal_unsafe!('the withdrawal journal is not valid')
    end

    def valid_journal_link_map?(map)
      return false unless map.is_a?(Hash) && map.length <= 10_000
      folded = {}
      map.each do |target, value|
        return false unless relative_name?(target) && valid_link_value?(value)
        folded_target = fold_path(target)
        return false if folded.key?(folded_target)
        folded[folded_target] = true
      end
      folded.each_key do |folded_target|
        parts = folded_target.split('/')
        acc = ''
        parts[0...-1].each do |part|
          acc = acc.empty? ? part : "#{acc}/#{part}"
          return false if folded.key?(acc)
        end
      end
      true
    end

    def valid_journal_key_list?(list)
      list.is_a?(Array) && list.length <= 10_000 &&
        list.all? { |name| name.is_a?(String) && KEY_RE =~ name } &&
        list.map { |name| fold_path(name) }.uniq.length == list.length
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

    def validate_journal_doc!(doc)
      journal_invalid! unless doc.is_a?(Hash) && doc.keys.sort == JOURNAL_FIELDS.sort
      journal_invalid! unless doc['format'] == 1
      journal_invalid! unless %w[delivery withdrawal].include?(doc['kind'])
      journal_invalid! unless JOURNAL_PHASES.include?(doc['phase'])
      journal_invalid! unless doc['plan_id'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(doc['plan_id'])
      journal_invalid! unless doc['old'].nil? ||
                              (doc['old'].is_a?(String) && COMMIT_RE =~ doc['old'])
      journal_invalid! unless doc['new'].is_a?(String) && COMMIT_RE =~ doc['new']
      journal_invalid! unless doc['remove_approval'] == true || doc['remove_approval'] == false
      removals = doc['removals']
      journal_invalid! unless removals.is_a?(Array) && removals.length <= 10_000 &&
                              removals.uniq.length == removals.length &&
                              removals.all? { |r| r.is_a?(String) && r.match?(/\A(?:place|service|tool):[^\x00-\x1f\x7f]{1,500}\z/) }
      missing = doc['missing']
      journal_invalid! unless missing.is_a?(Array) && missing.uniq.length == missing.length &&
                              missing.all? { |m| %w[places.yml services.yml].include?(m) }
      journal_invalid! unless valid_journal_link_map?(doc['old_links'])
      journal_invalid! unless valid_journal_link_map?(doc['new_links'])
      journal_invalid! unless valid_journal_key_list?(doc['keep_keys'])
      journal_invalid! unless valid_journal_key_list?(doc['stale_keys'])
      journal_invalid! unless valid_journal_key_list?(doc['old_drop'])
      keys_before = doc['keys_before']
      journal_invalid! unless keys_before.is_a?(Hash) && keys_before.length <= 10_000
      allowed_keys = (doc['keep_keys'] + doc['stale_keys']).map { |name| fold_path(name) }
      keys_before.each do |name, value|
        journal_invalid! unless name.is_a?(String) && KEY_RE =~ name && allowed_keys.include?(fold_path(name))
        journal_bytes(value, 4_194_304) unless value.nil?
      end
      %w[target_reused owner_copy_existed places_existed services_existed].each do |field|
        journal_invalid! unless doc[field] == true || doc[field] == false
      end
      [['places_existed', 'places_backup', 1_048_576],
       ['services_existed', 'services_backup', 2_097_152]].each do |existed, backup, max|
        if doc[existed]
          journal_bytes(doc[backup], max)
        else
          journal_invalid! unless doc[backup].nil?
        end
      end
      true
    end

    def read_journal(path)
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return nil
      rescue SystemCallError
        withdrawal_unsafe!('the withdrawal journal cannot be read')
      end
      return nil unless st
      unless st.file? && !st.symlink? && st.uid == Process.euid &&
             (st.mode & 0o777) == 0o600 && st.size <= JOURNAL_MAX
        withdrawal_unsafe!('the withdrawal journal is not a plain owner file')
      end
      raw = begin
        File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(JOURNAL_MAX + 1) }
      rescue SystemCallError
        withdrawal_unsafe!('the withdrawal journal cannot be read')
      end
      journal_invalid! unless raw.is_a?(String) && raw.bytesize <= JOURNAL_MAX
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
        unless old_manifest['links'] == doc['old_links']
          withdrawal_unsafe!('the withdrawal journal does not match the stored manifest')
        end
      end
      if doc['remove_approval']
        apath = UG::Places.approval_path(@data)
        ast = begin
          File.lstat(apath)
        rescue Errno::ENOENT, Errno::ENOTDIR
          nil
        rescue SystemCallError
          withdrawal_unsafe!('the withdrawal approval cannot be read')
        end
        if ast
          approval = UG::Places.read_approval(@data)
          unless approval['plan_id'] == doc['plan_id'] &&
                 approval['removals'] == doc['removals'] && approval['missing'] == doc['missing']
            withdrawal_unsafe!('the withdrawal journal does not match the approval')
          end
        end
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
      if journal_finalize?(doc, current)
        finalize_journal!(doc, path)
      else
        rollback_journal!(doc, path)
      end
    end

    def journal_finalize?(doc, current)
      return false unless current == doc['new']
      return true unless doc['old'] == doc['new']
      %w[switched cleanup].include?(doc['phase'])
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
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return nil
      rescue SystemCallError
        withdrawal_unsafe!("the #{label} cannot be read")
      end
      unless st.file? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o600
        withdrawal_unsafe!("the #{label} is not a plain owner file")
      end
      st
    end

    def remove_owner_file!(path, label)
      st = check_owner_file_path!(path, label)
      return if st.nil?
      File.unlink(path)
    rescue SystemCallError
      withdrawal_unsafe!("the #{label} cannot be removed")
    end

    def restore_journal_keys!(doc)
      keys_dir = File.join(@store, KEYS_DIR)
      effective = UG::Secrets.reconcile!(@config, @data, check: true)
      entries = doc['keys_before']
      needs_dir = entries.any? { |_name, value| !value.nil? }
      keys_st = begin
        File.lstat(keys_dir)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue SystemCallError
        withdrawal_unsafe!('the store keys path cannot be read')
      end
      if keys_st
        unless keys_st.directory? && !keys_st.symlink? && keys_st.uid == Process.euid
          withdrawal_unsafe!('the store keys path is not a plain folder owned by the owner')
        end
      elsif needs_dir
        ensure_keys_dir!(keys_dir)
      end
      entries.each do |name, encoded|
        if UG::Secrets.revoked?(effective, name)
          path = File.join(keys_dir, name)
          st = begin
            File.lstat(path)
          rescue Errno::ENOENT, Errno::ENOTDIR
            nil
          rescue SystemCallError
            withdrawal_unsafe!('a store key file cannot be read')
          end
          if st
            unless st.file? && !st.symlink? && st.uid == Process.euid
              withdrawal_unsafe!('a store key file is not a plain owner file')
            end
            File.unlink(path)
          end
          next
        end
        next if encoded.nil? && !exists_lstat?(keys_dir)
        path = File.join(keys_dir, name)
        st = begin
          File.lstat(path)
        rescue Errno::ENOENT, Errno::ENOTDIR
          nil
        rescue SystemCallError
          withdrawal_unsafe!('a store key file cannot be read')
        end
        if encoded.nil?
          next unless st
          unless st.file? && !st.symlink? && st.uid == Process.euid
            withdrawal_unsafe!('a store key file is not a plain owner file')
          end
          File.unlink(path)
        else
          if st && !(st.file? && !st.symlink? && st.uid == Process.euid)
            withdrawal_unsafe!('a store key file is not a plain owner file')
          end
          bytes = journal_bytes(encoded, 4_194_304)
          if st && (st.mode & 0o777) == 0o600 && key_acl_safe?(path) &&
             File.open(path, 'rb') { |f| f.read } == bytes
            next
          end
          write_key_file!(path, bytes)
        end
      end
    end

    def restore_journal_manifest!(path, existed, encoded, label)
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue SystemCallError
        withdrawal_unsafe!("the #{label} cannot be read")
      end
      if existed
        if st && !(st.file? && !st.symlink? && st.uid == Process.euid)
          withdrawal_unsafe!("the #{label} is not a plain owner file")
        end
        bytes = journal_bytes(encoded, label == 'places manifest' ? 1_048_576 : 2_097_152)
        if st && (st.mode & 0o777) == 0o600 &&
           File.open(path, 'rb') { |f| f.read } == bytes
          return
        end
        UG.atomic(path, bytes, 0o600)
      else
        return if st.nil?
        unless st.file? && !st.symlink? && st.uid == Process.euid
          withdrawal_unsafe!("the #{label} is not a plain owner file")
        end
        File.unlink(path)
      end
    end

    def read_journal_target_manifest!(commit)
      mpath = manifest_path(commit)
      load_manifest(commit)
      raw = File.open(mpath, 'rb') { |f| f.read }
      doc = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        settings_error!('the places manifest is unreadable')
      end
      unless doc.is_a?(Hash) && doc['format'] == 1 && doc['commit'] == commit
        settings_error!('the places manifest is invalid')
      end
      doc
    end

    def validate_journal_target_services!(commit)
      path = File.join(@data, SERVICES_DIR, "#{commit}.json")
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        settings_error!('the services manifest for the current commit is missing')
      rescue SystemCallError
        withdrawal_unsafe!('the services manifest cannot be read')
      end
      unless st.file? && !st.symlink? && st.uid == Process.euid && st.size <= 2_097_152
        unsafe!('the services manifest is not a plain owner file')
      end
      raw = File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(2_097_153) }
      doc = begin
        JSON.parse(raw)
      rescue JSON::ParserError, SystemCallError
        settings_error!('the services manifest for the current commit is invalid')
      end
      unless doc.is_a?(Hash) && doc['format'] == 1 && doc['commit'] == commit && doc['services'].is_a?(Array)
        settings_error!('the services manifest for the current commit is invalid')
      end
      true
    end

    def finalize_journal!(doc, path)
      commit = doc['new']
      target = File.join(@store, commit)
      tst = begin
        File.lstat(target)
      rescue Errno::ENOENT, Errno::ENOTDIR
        withdrawal_unsafe!('the withdrawal journal target is missing')
      rescue SystemCallError
        withdrawal_unsafe!('the withdrawal journal target cannot be read')
      end
      unless tst.directory? && !tst.symlink? && tst.uid == Process.euid
        withdrawal_unsafe!('the withdrawal journal target is not a plain folder')
      end
      raw = read_journal_target_manifest!(commit)
      unless raw['links'] == doc['new_links'] && raw['keys'] == doc['keep_keys'].sort.uniq
        withdrawal_unsafe!('the withdrawal journal does not match the stored manifest')
      end
      drops = doc['stale_keys'].sort.uniq
      stored_drop = raw.key?('drop') ? raw['drop'] : []
      unless stored_drop == [] || stored_drop == drops
        withdrawal_unsafe!('the withdrawal journal does not match the stored manifest')
      end
      validate_journal_target_services!(commit)
      if doc['remove_approval']
        check_owner_file_path!(UG::Places.approval_path(@data), 'withdrawal approval')
      end

      call_links(doc['old_links'], doc['new_links'], false)
      keys_dir = File.join(@store, KEYS_DIR)
      ensure_keys_dir!(keys_dir)
      remove_stale_keys!(keys_dir, doc['stale_keys'])
      if stored_drop != []
        raw['drop'] = []
        UG.atomic(manifest_path(commit), JSON.generate(raw), 0o600)
      end
      prune_commits(commit)
      remove_owner_file!(UG::Places.approval_path(@data), 'withdrawal approval') if doc['remove_approval']
      clear_journal!
    end

    def rollback_journal!(doc, path)
      if doc['remove_approval']
        check_owner_file_path!(UG::Places.approval_path(@data), 'withdrawal approval')
      end

      call_links(doc['new_links'], doc['old_links'], false)
      restore_journal_keys!(doc)
      restore_journal_manifest!(manifest_path(doc['new']), doc['places_existed'],
                                doc['places_backup'], 'places manifest')
      restore_journal_manifest!(File.join(@data, SERVICES_DIR, "#{doc['new']}.json"),
                                doc['services_existed'], doc['services_backup'], 'services manifest')
      if !doc['owner_copy_existed']
        copy = File.join(@data, COMMITS_DIR, doc['new'])
        st = begin
          File.lstat(copy)
        rescue Errno::ENOENT, Errno::ENOTDIR
          nil
        rescue SystemCallError
          withdrawal_unsafe!('the owner commit copy cannot be read')
        end
        if st
          unless st.directory? && !st.symlink? && st.uid == Process.euid
            withdrawal_unsafe!('the owner commit copy is not a plain folder')
          end
          FileUtils.rm_rf(copy)
        end
      end
      if !doc['target_reused'] && doc['new'] != doc['old']
        target = File.join(@store, doc['new'])
        st = begin
          File.lstat(target)
        rescue Errno::ENOENT, Errno::ENOTDIR
          nil
        rescue SystemCallError
          withdrawal_unsafe!('the new commit folder cannot be read')
        end
        if st
          unless st.directory? && !st.symlink? && st.uid == Process.euid
            withdrawal_unsafe!('the new commit folder is not a plain folder')
          end
          FileUtils.rm_rf(target)
        end
      end
      clear_journal!
    end

    def load_old_services(old_commit)
      return [[], true] if old_commit.nil?
      path = File.join(@data, SERVICES_DIR, "#{old_commit}.json")
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return [[], false]
      rescue SystemCallError
        unsafe!('the previous services manifest cannot be read')
      end
      unless st.file? && !st.symlink? && st.uid == Process.euid && st.size <= 2_097_152
        unsafe!('the previous services manifest is not a plain owner file')
      end
      raw = File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(2_097_153) }
      doc = JSON.parse(raw)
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
      if placement['kind'] == 'key'
        "key:#{store}"
      elsif store.is_a?(String) && store.start_with?('tool/')
        "tool:#{store[5..-1]}"
      else
        store
      end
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
      stores = []
      old['placements'].each do |p|
        next unless removals.include?("place:#{placement_token(p)}")
        stores << p['store'] if p['kind'] == 'path' && p['store'].is_a?(String)
      end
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
          hit = entry[:tool_name] == name ||
                (entry[:requires].is_a?(Hash) && entry[:requires][:name] == name)
          next unless hit
          token = if entry[:to]
                    entry[:to]
                  elsif entry[:kind] == :tool
                    entry[:display_from]
                  else
                    entry[:from_rel]
                  end
          deps << "place:#{token}" if token
        end
        Array(services).each do |svc|
          next unless svc.is_a?(Hash)
          hit = (svc['requires'].is_a?(Hash) && svc['requires']['name'] == name) ||
                Array(svc['run']).any? { |token| token.is_a?(String) && token.start_with?("tool:#{name}/") }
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
      doc['plan_id'] == plan['plan_id'] && doc['removals'] == plan['removals'] &&
        doc['source_id'] == plan['source_id'] &&
        doc['branch'] == plan['branch'] && doc['active'] == plan['active'] &&
        doc['candidate'] == plan['candidate'] && doc['installation'] == plan['installation'] &&
        doc['missing'] == plan['missing'] && doc['dependents'] == []
    end

    def write_journal(doc)
      validate_journal_doc!(doc)
      raw = JSON.generate(doc) + "\n"
      withdrawal_unsafe!('the withdrawal journal is too large') if raw.bytesize > JOURNAL_MAX
      path = UG::Places.journal_path(@data)
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue SystemCallError
        withdrawal_unsafe!('the withdrawal journal cannot be read')
      end
      if st && !(st.file? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o600)
        withdrawal_unsafe!('the withdrawal journal is not a plain owner file')
      end
      UG.atomic(path, raw, 0o600)
    end

    def advance_journal!(doc, phase)
      journal_invalid! unless JOURNAL_PHASES.include?(phase)
      doc['phase'] = phase
      write_journal(doc)
    end

    def clear_journal!
      path = UG::Places.journal_path(@data)
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return nil
      rescue SystemCallError
        withdrawal_unsafe!('the withdrawal journal cannot be read')
      end
      return nil unless st
      unless st.file? && !st.symlink? && st.uid == Process.euid
        withdrawal_unsafe!('the withdrawal journal is not a plain owner file')
      end
      File.unlink(path)
    rescue Errno::ENOENT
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
      unless value.is_a?(String) && PRINTABLE_RE =~ value
        settings_error!("#{field} must be an absolute path")
      end
      unless value.start_with?('/') && value.length > 1 && !value.end_with?('/')
        settings_error!("#{field} must be an absolute path without a trailing slash")
      end
      value.split('/').each do |part|
        if part == '.' || part == '..'
          settings_error!("#{field} has a . or .. part")
        end
      end
      value
    end

    def existing_directory(path, what)
      unless path.is_a?(String) && path.start_with?('/')
        settings_error!("#{what} is not an absolute folder")
      end
      begin
        st = File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        settings_error!("#{what} is missing")
      end
      unless st.directory? && !st.symlink?
        unsafe!("#{what} is not a plain folder")
      end
      path
    end

    def exists_lstat?(path)
      File.lstat(path)
      true
    rescue Errno::ENOENT, Errno::ENOTDIR
      false
    end

    def validate_store!(create)
      validate_owner_dir!(@data, 0o077, 'the owner data folder', create, 0o700)
      validate_owner_dir!(@store, 0o022, 'the config store', create, 0o755)
      manifest_dir = File.join(@data, MANIFEST_DIR)
      validate_owner_dir!(manifest_dir, 0o077, 'the places manifest folder', create, 0o700)
      validate_owner_dir!(File.join(@data, SERVICES_DIR), 0o077, 'the services manifest folder', create, 0o700)
      validate_owner_dir!(File.join(@data, COMMITS_DIR), 0o077, 'the owner commit copy folder', false, 0o700)
      keys = File.join(@store, KEYS_DIR)
      if exists_lstat?(keys)
        st = File.lstat(keys)
        unless st.directory? && !st.symlink? && st.uid == Process.euid
          unsafe!('the store keys path is not a plain folder owned by the owner')
        end
        if (st.mode & 0o022) != 0
          unsafe!('the store keys folder is writable by group or others')
        end
      elsif create
        Dir.mkdir(keys, 0o755)
        File.chmod(0o755, keys)
      end
      current_commit
    end

    def validate_owner_dir!(path, forbidden_mask, what, create, mode)
      if exists_lstat?(path)
        st = File.lstat(path)
        unless st.directory? && !st.symlink?
          unsafe!("#{what} is not a plain folder")
        end
        unless st.uid == Process.euid
          unsafe!("#{what} is not owned by the owner")
        end
        if (st.mode & forbidden_mask) != 0
          unsafe!("#{what} is open to group or others")
        end
      elsif create
        begin
          Dir.mkdir(path, mode)
          File.chmod(mode, path)
        rescue Errno::EACCES, Errno::ENOENT
          unsafe!("#{what} cannot be made")
        end
      end
    end

    def current_commit
      current = File.join(@store, 'current')
      begin
        st = File.lstat(current)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return nil
      end
      unless st.symlink?
        unsafe!('the config store current path is not a symlink')
      end
      target = File.readlink(current)
      unless COMMIT_RE =~ target
        unsafe!('the config store current link points to an unexpected name')
      end
      dir = File.join(@store, target)
      begin
        dst = File.lstat(dir)
      rescue Errno::ENOENT, Errno::ENOTDIR
        unsafe!('the config store current link points to a missing folder')
      end
      unless dst.directory? && !dst.symlink?
        unsafe!('the config store current link points to a non-folder')
      end
      target
    end

    def manifest_path(commit)
      File.join(@data, MANIFEST_DIR, "#{commit}.json")
    end

    def load_manifest(commit)
      empty = { 'links' => {}, 'keys' => [], 'drop' => [], 'placements' => [], 'source_id' => nil,
                'had_tools' => false, 'had_places' => false, 'had_services' => false,
                'wish_pending' => false, 'real_commit' => nil, 'tree_hash' => nil,
                'writable' => Writable.empty_doc, 'tools' => [] }
      return empty if commit.nil?
      path = manifest_path(commit)
      unless exists_lstat?(path)
        settings_error!('the places manifest for the current commit is missing')
      end
      st = File.lstat(path)
      unless st.file? && !st.symlink? && st.uid == Process.euid
        unsafe!('the places manifest is not a plain owner file')
      end
      if st.size > 1_048_576
        settings_error!('the places manifest is too large')
      end
      begin
        doc = JSON.parse(File.open(path, 'rb') { |f| f.read })
      rescue JSON::ParserError
        settings_error!('the places manifest is unreadable')
      end
      unless doc.is_a?(Hash) && doc['format'] == 1 && doc['commit'] == commit &&
             doc['links'].is_a?(Hash) && doc['keys'].is_a?(Array)
        settings_error!('the places manifest is invalid')
      end
      links = {}
      doc['links'].each do |k, v|
        unless relative_name?(k) && valid_link_value?(v)
          settings_error!('the places manifest holds an invalid link')
        end
        links[k] = v
      end
      keys = []
      doc['keys'].each do |name|
        unless name.is_a?(String) && KEY_RE =~ name && keys.none? { |k| fold_path(k) == fold_path(name) }
          settings_error!('the places manifest holds an invalid key name')
        end
        keys << name
      end
      drop = []
      raw_drop = doc.key?('drop') ? doc['drop'] : []
      unless raw_drop.is_a?(Array)
        settings_error!('the places manifest holds an invalid drop list')
      end
      raw_drop.each do |name|
        unless name.is_a?(String) && KEY_RE =~ name && drop.none? { |k| fold_path(k) == fold_path(name) }
          settings_error!('the places manifest holds an invalid drop key name')
        end
        drop << name
      end
      tools = []
      if doc.key?('tools')
        raw_tools = doc['tools']
        unless raw_tools.is_a?(Array) && raw_tools.length <= UG::Tools::MAX_TOOLS
          settings_error!('the places manifest holds an invalid tools list')
        end
        raw_tools.each do |item|
          unless item.is_a?(Hash) && UG::Tools.valid_name?(item['name']) &&
                 item['version'].is_a?(String) && VERSION_RE =~ item['version']
            settings_error!('the places manifest holds an invalid tool entry')
          end
          state = item.key?('state') ? item['state'] : 'active'
          unless state.is_a?(String) && UG::Tools::LIFECYCLE_STATES.include?(state)
            settings_error!('the places manifest holds an invalid tool state')
          end
          tools << { 'name' => item['name'], 'version' => item['version'], 'state' => state }
        end
      end
      source = doc.key?('source_id') ? doc['source_id'] : nil
      unless source.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(source)
        settings_error!('the places manifest holds an invalid source id')
      end
      placements = load_placements(doc, links, keys)
      had_tools = false
      if doc.key?('had_tools')
        unless doc['had_tools'] == true || doc['had_tools'] == false
          settings_error!('the places manifest holds an invalid tools flag')
        end
        had_tools = doc['had_tools']
      end
      wish_pending = false
      if doc.key?('wish_pending')
        unless doc['wish_pending'] == true || doc['wish_pending'] == false
          settings_error!('the places manifest holds an invalid wish flag')
        end
        wish_pending = doc['wish_pending']
      end
      had_places = false
      if doc.key?('had_places')
        unless doc['had_places'] == true || doc['had_places'] == false
          settings_error!('the places manifest holds an invalid places flag')
        end
        had_places = doc['had_places']
      end
      had_services = nil
      if doc.key?('had_services')
        unless doc['had_services'] == true || doc['had_services'] == false
          settings_error!('the places manifest holds an invalid services flag')
        end
        had_services = doc['had_services']
      end
      real_commit = commit
      if doc.key?('real_commit')
        unless doc['real_commit'].is_a?(String) && COMMIT_RE =~ doc['real_commit']
          settings_error!('the places manifest holds an invalid real commit')
        end
        real_commit = doc['real_commit']
      end
      tree_hash = nil
      if doc.key?('tree_hash') && !doc['tree_hash'].nil?
        unless doc['tree_hash'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(doc['tree_hash'])
          settings_error!('the places manifest holds an invalid tree hash')
        end
        tree_hash = doc['tree_hash']
      end
      writable = Writable.empty_doc
      if doc.key?('writable')
        writable = Writable.load(doc['writable'])
      end
      { 'links' => links, 'keys' => keys, 'drop' => drop, 'placements' => placements, 'source_id' => source,
        'had_tools' => had_tools, 'had_places' => had_places, 'had_services' => had_services,
        'wish_pending' => wish_pending, 'real_commit' => real_commit, 'tree_hash' => tree_hash,
        'writable' => writable, 'tools' => tools }
    end

    def load_placements(doc, links, keys)
      raw = doc.key?('placements') ? doc['placements'] : legacy_placements(links, keys)
      unless raw.is_a?(Array) && raw.length <= 10_000
        settings_error!('the places manifest holds invalid placements')
      end
      out = []
      raw.each do |p|
        settings_error!('the places manifest holds an invalid placement') unless p.is_a?(Hash)
        p.each_key do |k|
          unless %w[kind store to].include?(k)
            settings_error!('the places manifest holds an invalid placement field')
          end
        end
        kind = p['kind']
        store = p['store']
        to = p['to']
        ok_store = if kind == 'path'
                     store.is_a?(String) && relative_name?(store)
                   elsif kind == 'key'
                     store.is_a?(String) && KEY_RE =~ store
                   else
                     false
                   end
        unless ok_store && (to.nil? || (to.is_a?(String) && relative_name?(to)))
          settings_error!('the places manifest holds an invalid placement')
        end
        out << { 'kind' => kind, 'store' => store, 'to' => to }
      end
      out
    end

    def legacy_placements(links, keys)
      out = []
      linked_keys = {}
      current_prefix = "#{@store}/current/"
      keys_prefix = "#{@store}/#{KEYS_DIR}/"
      links.each do |to, value|
        if value.start_with?(current_prefix)
          out << { 'kind' => 'path', 'store' => value[current_prefix.length..-1], 'to' => to }
        elsif value.start_with?(keys_prefix)
          name = value[keys_prefix.length..-1]
          linked_keys[name] = true
          out << { 'kind' => 'key', 'store' => name, 'to' => to }
        end
      end
      keys.each do |name|
        out << { 'kind' => 'key', 'store' => name, 'to' => nil } unless linked_keys[name]
      end
      out
    end

    def write_manifest!(path, commit, links, keys, drop, placements, writable = nil)
      doc = { 'format' => 1, 'commit' => commit, 'source_id' => configured_source_id,
              'links' => links, 'keys' => keys.sort.uniq, 'drop' => drop.sort.uniq,
              'placements' => placements, 'had_tools' => @had_tools == true,
              'had_places' => @had_places == true, 'had_services' => @had_services == true,
              'wish_pending' => @wish_pending == true, 'real_commit' => @real_commit,
              'tree_hash' => @tree_hash, 'tools' => @tools_manifest || [] }
      doc['writable'] = Writable.normalize(writable) unless Writable.empty?(writable)
      payload = JSON.generate(doc)
      scan_bytes_for_secrets!(payload, 'move secret to host grant')
      UG.atomic(path, payload, 0o600)
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(1, 'places-manifest', 'the places manifest cannot be written',
                          'check the owner data folder and run the sync again')
    end

    def configured_source_id
      unless UG.respond_to?(:source_id)
        settings_error!('the host settings have no source id helper')
      end
      value = UG.source_id(@config)
      unless value.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(value)
        settings_error!('the host settings have no valid source id')
      end
      value
    end

    def restore_manifest!(path, existed, bytes)
      if existed
        UG.atomic(path, bytes, 0o600)
      elsif exists_lstat?(path)
        File.unlink(path)
      end
    end

    def fold_path(value)
      value.downcase.unicode_normalize(:nfc)
    end

    def reserved_segment?(name)
      folded = fold_path(name)
      folded == '.git' || folded.start_with?('.ug-')
    end

    def relative_name?(value)
      return false unless value.is_a?(String) && !value.empty?
      return false unless PRINTABLE_RE =~ value
      return false if value.start_with?('/') || value.end_with?('/')
      return false if value.start_with?(' ') || value.end_with?(' ')
      parts = value.split('/', -1)
      return false if parts.any? { |p| p.empty? || p == '.' || p == '..' }
      return false if parts.any? { |p| reserved_segment?(p) }
      true
    end

    def valid_link_value?(value)
      return false unless value.is_a?(String) && PRINTABLE_RE =~ value
      prefix = nil
      if value.start_with?("#{@store}/current/")
        prefix = "#{@store}/current/"
      elsif value.start_with?("#{@store}/#{KEYS_DIR}/")
        prefix = "#{@store}/#{KEYS_DIR}/"
      else
        return false
      end
      rel = value[prefix.length..-1]
      relative_name?(rel)
    end

    def parse_tools(source)
      path = File.join(source, 'tools.yml')
      unless exists_lstat?(path)
        needed = @previous_had_tools == true || @previous_wish_pending == true ||
                 exists_lstat?(File.join(@root, 'wish', 'tools.json'))
        @tools_info = { present: false, list: [], needed: needed }
        return {}
      end
      st = File.lstat(path)
      unsafe!('tools.yml is not a plain file') unless st.file? && !st.symlink?
      begin
        doc = UG.yaml(path)
        normalized = UG::Tools.validate_list(doc, source: 'tools.yml')
      rescue UG::Error => e
        raise e if e.code != 78 || e.id == 'tools-invalid'
        raise UG::Error.new(78, 'tools-invalid', "tools.yml: #{e.message}", 'correct tools.yml and push it again')
      end
      list = normalized['tools']
      @tools_info = { present: true, list: list, needed: true }
      map = {}
      list.each { |entry| map[entry['name']] = entry['version'] }
      map
    end

    def parse_services(source, tools = nil, owner_only = nil)
      UG::Services.parse_services(source, tools, owner_only)
    end

    def stage_owner_only!(source, owner_only, commit)
      root = File.join(@data, COMMITS_DIR)
      items = owner_only.reject do |rel|
        owner_only.any? { |other| other != rel && under_any?(rel, [other]) }
      end
      return nil if items.empty?
      unless exists_lstat?(root)
        Dir.mkdir(root, 0o700)
        File.chmod(0o700, root)
      end
      target = File.join(root, commit)
      if exists_lstat?(target)
        st = File.lstat(target)
        unless st.directory? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o700
          unsafe!('the owner commit copy is not a plain owner folder')
        end
        verify_private_tree!(target)
        return nil
      end
      stage = Dir.mktmpdir('.owner-', root)
      File.chmod(0o700, stage)
      begin
        items.each do |rel|
          src = File.join(source, rel)
          next unless exists_lstat?(src)
          st = File.lstat(src)
          if st.symlink? || !(st.file? || st.directory?)
            unsafe!("owner_only #{rel} holds a link or special file")
          end
          copy_private_item(source, rel, stage, rel)
        end
        scan_tree_for_secrets!(stage, 'exclude secret from bundle')
        verify_private_tree!(stage)
        File.chmod(0o700, stage)
        File.rename(stage, target)
        stage = nil
        target
      ensure
        FileUtils.rm_rf(stage) if stage && exists_lstat?(stage)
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
      UG.atomic(path, payload, 0o600)
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(70, 'places-services', 'the services manifest cannot be written',
                          'check the owner data folder and run the sync again')
    end

    def selected_tool_version(tool)
      entry = @tools_info[:list].find do |item|
        item.is_a?(Hash) && item['name'] == tool && (item['state'] || 'active') == 'active'
      end
      entry && entry['version']
    end

    def validate_native_entries!(content_root, plans, source)
      specs = []
      seen = {}
      plans.each do |plan|
        next if plan[:held]
        plan[:entries].each do |entry|
          next unless entry[:validator]
          key = [entry[:from_rel], entry[:validator]['name']]
          next if seen[key]
          seen[key] = true
          staged = File.join(content_root, plan[:name])
          unless exists_lstat?(staged)
            settings_error!("places.yml: validator input for #{entry[:display_from]} is missing")
          end
          specs << [entry, staged]
        end
      end
      return if specs.empty?
      specs.each { |entry, staged| run_native_validator!(entry, staged, source) }
    end

    def validator_sandbox!
      unsafe!('validator not isolated', 'hold change or approve isolated validator') if Process.euid == 0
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
        begin
          real = File.realpath(path)
          paths << real if real != path
        rescue SystemCallError
          nil
        end
      end
      paths.uniq
    end

    def sandbox_under?(path, roots)
      roots.any? { |root| path == root || path.start_with?("#{root}/") }
    end

    def validator_profile(source)
      sensitive = sandbox_paths([source, @data, @key_dir])
      deny = [source, @data, @key_dir]
      begin
        deny << Etc.getpwuid(Process.euid).dir
      rescue ArgumentError, SystemCallError
        nil
      end
      paths = sandbox_paths(deny)
      allowed = sandbox_paths(@validator_allow_paths || []).reject do |path|
        sandbox_under?(path, sensitive)
      end
      lines = ['(version 1)', '(allow default)', '(deny network*)', '(deny file-write*)',
               '(allow file-write*', '  (literal "/dev/null")', ')']
      paths.each do |path|
        lines << "(deny file-read* (subpath #{sandbox_quote(path)}))"
      end
      allowed.each do |path|
        next unless sandbox_under?(path, paths)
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
      pid = Process.spawn(env, *argv, in: File::NULL, out: File::NULL, err: File::NULL,
                          unsetenv_others: true, pgroup: true, chdir: '/')
      status = nil
      begin
        Timeout.timeout(seconds) do
          _, status = Process.waitpid2(pid)
        end
      rescue Timeout::Error
        begin
          Process.kill('KILL', -pid)
        rescue SystemCallError
          nil
        end
        begin
          Process.waitpid2(pid)
        rescue SystemCallError
          nil
        end
        return :timeout
      end
      status.exitstatus.nil? ? :failed : status.exitstatus
    rescue SystemCallError
      :unavailable
    end

    def run_native_validator!(entry, staged, source)
      if Process.euid == 0
        unsafe!('validator not isolated', 'hold change or approve isolated validator')
      end
      spec = entry[:validator]
      if spec['harness']
        sandbox = validator_sandbox!
        script = File.join(__dir__, 'harness-validator.rb')
        code = begin
          File.read(script)
        rescue SystemCallError
          unsafe!('validator not isolated', 'hold change or approve isolated validator')
        end
        @validator_allow_paths = [staged]
        argv = [[sandbox, sandbox], '-p', validator_profile(source),
                RbConfig.ruby, '-e', code, spec['harness'], staged]
        result = run_bounded_command(argv, validator_env, spec['seconds'])
        if result == :timeout
          raise UG::Error.new(124, 'validator-timeout',
                              "validator timed out for #{entry[:display_from]}",
                              'hold change')
        elsif result == :unavailable
          unsafe!('validator not isolated', 'hold change or approve isolated validator')
        elsif result != 0
          raise UG::Error.new(78, 'places-invalid',
                              "invalid native setting for #{entry[:display_from]}",
                              'correct the named setting')
        end
        return
      end
      version = selected_tool_version(spec['tool'])
      unless version
        settings_error!("places.yml: validator #{spec['name']} needs #{spec['tool']} listed in tools.yml")
      end
      info = UG::Tools.inspect_installed_release(@root, spec['tool'], id: 'places-unsafe')
      unless info['status'] == 'ok' && info['version'] == version
        settings_error!("places.yml: validator #{spec['name']} needs #{spec['tool']}@#{version} installed")
      end
      program = UG::Tools.release_program!(@root, spec['tool'], version, spec['program'], id: 'places-unsafe')
      unless program
        unsafe!('validator not isolated', 'hold change or approve isolated validator')
      end
      sandbox = validator_sandbox!
      @validator_allow_paths = [staged, program]
      argv = [[sandbox, sandbox], '-p', validator_profile(source), program, *spec['args'], staged]
      result = run_bounded_command(argv, validator_env, spec['seconds'])
      if result == :timeout
        raise UG::Error.new(124, 'validator-timeout',
                            "validator timed out for #{entry[:display_from]}",
                            'hold change')
      elsif result == :unavailable
        unsafe!('validator not isolated', 'hold change or approve isolated validator')
      elsif result != 0
        raise UG::Error.new(78, 'places-invalid',
                            "validation failed for #{entry[:display_from]}",
                            'fix setting or hold change')
      end
    end

    def parse_places(source, tools)
      path = File.join(source, 'places.yml')
      if !exists_lstat?(path)
        return { entries: [], owner_only: [], writable: Writable.empty_doc, recovery_files: [] }
      end
      st = File.lstat(path)
      unless st.file? && !st.symlink?
        unsafe!('places.yml is not a plain file')
      end
      doc = UG.yaml(path)
      unless doc.is_a?(Hash)
        settings_error!('places.yml must hold a map')
      end
      if doc.keys.any? { |k| REPO_GRANT_TOP_FIELDS.include?(k.to_s) }
        unsafe!('places.yml: repo cannot grant', 'grant only in host policy')
      end
      if doc.keys.any? { |k| REPO_OVERRIDE_FIELDS.include?(k.to_s) }
        host_override_unsafe!
      end
      doc.each_key do |k|
        unless %w[places owner_only writes recovery].include?(k) || DATA_ROOTS.key?(k)
          settings_error!("places.yml: unknown field #{safe_field(k)}")
        end
      end
      validate_recovery!(doc['recovery'], tools) if doc.key?('recovery')
      owner_only = []
      if doc.key?('owner_only')
        raw_owner = doc['owner_only']
        unless raw_owner.is_a?(Array)
          settings_error!('places.yml: owner_only must be a list')
        end
        raw_owner.each do |item|
          unless item.is_a?(String) && relative_name?(item)
            settings_error!('places.yml: owner_only entries must be plain relative names')
          end
          owner_only << item
        end
        owner_only = owner_only.uniq.sort
      end
      raw_places = doc.key?('places') ? doc['places'] : []
      unless raw_places.is_a?(Array)
        settings_error!('places.yml: places must be a list')
      end
      entries = []
      raw_places.each_with_index do |item, index|
        where = "places.yml item #{index + 1}"
        unless item.is_a?(Hash)
          settings_error!("#{where} must be a map")
        end
        if item.keys.any? { |k| REPO_GRANT_ENTRY_FIELDS.include?(k.to_s) }
          unsafe!('places.yml: repo cannot grant', 'grant only in host policy')
        end
        if item.keys.any? { |k| REPO_OVERRIDE_FIELDS.include?(k.to_s) }
          host_override_unsafe!
        end
        item.each_key do |k|
          unless PLACE_FIELDS.include?(k) && k.is_a?(String)
            settings_error!("#{where}: unknown field #{safe_field(k)}")
          end
        end
        if item.key?('prepare')
          refused!("#{where}: prepare is not supported in this step")
        end
        from_raw = item['from']
        unless from_raw.is_a?(String) && !from_raw.empty? && PRINTABLE_RE =~ from_raw
          settings_error!("#{where}: from must be given as text")
        end
        kind = :path
        from_rel = nil
        key_name = nil
        tool_name = nil
        tool_path = nil
        display_from = from_raw
        if from_raw.start_with?('key:')
          kind = :key
          key_name = from_raw['key:'.length..-1]
          unless KEY_RE =~ key_name
            settings_error!("#{where}: key name is not valid")
          end
          display_from = "key:#{key_name}"
        elsif from_raw.start_with?('tool:')
          kind = :tool
          rest = from_raw['tool:'.length..-1]
          tool_name, tool_path = rest.split('/', 2)
          unless tool_name && tool_path && UG::Tools.valid_name?(tool_name) && relative_name?(tool_path)
            settings_error!("#{where}: a tool place must be tool:<name>/<path>")
          end
          display_from = "tool:#{tool_name}/#{tool_path}"
          from_rel = "tool/#{tool_name}/#{tool_path}"
        else
          if from_raw.start_with?('/', '~/')
            settings_error!("places.yml: from #{safe_field(from_raw)} is not an owner config file", 'place it from the owner config repository')
          end
          unless relative_name?(from_raw)
            settings_error!("#{where}: from must be a plain relative path")
          end
          from_rel = from_raw
        end
        to = nil
        if item.key?('to')
          to = item['to']
          unless relative_name?(to)
            reserved = to.is_a?(String) && !to.empty? && PRINTABLE_RE =~ to &&
                       !to.start_with?('/', ' ') && !to.end_with?('/', ' ') &&
                       !to.split('/', -1).any? { |p| p.empty? || p == '.' || p == '..' }
            if reserved
              settings_error!("#{where}: to must be a plain relative path inside the agent home")
            else
              unsafe!("#{where}: to must be a plain relative path inside the agent home", 'correct places.yml')
            end
          end
        end
        requires = nil
        if item.key?('requires_tool')
          requires = parse_requires(item['requires_tool'], tools, where)
        end
        if kind == :tool && requires.nil?
          requires = { name: tool_name, version: tools[tool_name] }
        end
        validator = nil
        if item.key?('validator')
          if kind == :key
            settings_error!("#{where}: validator cannot be used with a key place")
          end
          vname = item['validator']
          unless vname.is_a?(String) && UG::VALIDATOR_NAME_RE.match?(vname)
            unsafe!('validator not isolated', 'hold change or approve isolated validator')
          end
          unless @validators.key?(vname)
            unsafe!('validator not isolated', 'hold change or approve isolated validator')
          end
          if Process.euid == 0
            unsafe!('validator not isolated', 'hold change or approve isolated validator')
          end
          spec = @validators[vname]
          if spec['harness']
            validator = {
              'name' => vname, 'harness' => spec['harness'], 'seconds' => spec['seconds']
            }
          else
            unless tools.key?(spec['tool'])
              settings_error!("#{where}: validator #{vname} tool is not listed in tools.yml")
            end
            validator = {
              'name' => vname, 'tool' => spec['tool'], 'program' => spec['program'],
              'args' => spec['args'], 'seconds' => spec['seconds']
            }
          end
        end
        entries << {
          from: from_raw,
          display_from: display_from,
          kind: kind,
          from_rel: from_rel,
          key: key_name,
          tool_name: tool_name,
          tool_path: tool_path,
          to: to,
          requires: requires,
          validator: validator
        }
      end
      check_owner_only!(entries, owner_only)
      check_entry_conflicts!(entries)
      entries.each do |entry|
        host_override_unsafe! if entry[:to] && host_rule_conflict?(entry[:to])
        authorize_key!(entry[:key], owner_only) if entry[:kind] == :key
      end
      writable = validate_writable_paths(doc, tools)
      declared_writable_paths(writable).each do |path|
        host_override_unsafe! if host_rule_conflict?(path)
      end
      Array(writable['writes']).each do |write|
        host_override_unsafe! if write.is_a?(Hash) && write['path'].is_a?(String) && host_rule_conflict?(write['path'])
      end
      spec = doc.key?('recovery') ? doc['recovery'] : nil
      recovery_files = []
      if spec.is_a?(Hash)
        recovery_files << 'places.yml'
        if spec['trial'].is_a?(Hash)
          spec['trial'].each_value do |value|
            recovery_files << value if value.is_a?(String)
          end
        end
        if spec['external'].is_a?(Hash)
          spec['external'].each_value do |value|
            recovery_files << value if value.is_a?(String) && !value.empty?
          end
        end
        recovery_files = recovery_files.uniq
        Array(@tools_manifest).each do |choice|
          choice['stateless'] = true if Array(spec['stateless']).include?(choice['name'])
        end
        if spec['stateless'].is_a?(Array)
          spec['stateless'].each do |tool|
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
      end
      { entries: entries, owner_only: owner_only, writable: writable, recovery_files: recovery_files }
    end

    def validate_recovery!(spec, tools)
      return if spec.nil?
      settings_error!('places.yml: recovery must be a map') unless spec.is_a?(Hash)
      spec.each_key do |key|
        unless key.is_a?(String) && RECOVERY_FIELDS.include?(key)
          settings_error!("places.yml: unknown recovery field #{safe_field(key)}")
        end
      end
      if spec.key?('stateless')
        list = spec['stateless']
        settings_error!('places.yml: recovery.stateless must be a list') unless list.is_a?(Array)
        list.each do |name|
          unless name.is_a?(String) && tools.key?(name)
            settings_error!('places.yml: recovery.stateless must name tools listed in tools.yml')
          end
        end
      end
      if spec.key?('trial')
        map = spec['trial']
        settings_error!('places.yml: recovery.trial must be a map') unless map.is_a?(Hash)
        map.each do |name, path|
          unless name.is_a?(String) && tools.key?(name)
            settings_error!('places.yml: recovery.trial must name tools listed in tools.yml')
          end
          unless relative_name?(path)
            settings_error!('places.yml: recovery.trial paths must be plain relative paths')
          end
        end
      end
      if spec.key?('external')
        map = spec['external']
        settings_error!('places.yml: recovery.external must be a map') unless map.is_a?(Hash)
        map.each do |name, path|
          unless name.is_a?(String) && tools.key?(name)
            settings_error!('places.yml: recovery.external must name tools listed in tools.yml')
          end
          unless path.nil? || path == '' || relative_name?(path)
            settings_error!('places.yml: recovery.external paths must be plain relative paths or empty')
          end
        end
      end
      if spec.key?('shared')
        groups = spec['shared']
        settings_error!('places.yml: recovery.shared must be a list of tool groups') unless groups.is_a?(Array)
        groups.each do |group|
          unless group.is_a?(Array) && group.length >= 2 && group.all? { |n| n.is_a?(String) && tools.key?(n) }
            settings_error!('places.yml: recovery.shared groups must list at least two tools from tools.yml')
          end
        end
      end
      if spec.key?('dependencies')
        map = spec['dependencies']
        settings_error!('places.yml: recovery.dependencies must be a map') unless map.is_a?(Hash)
        map.each do |name, deps|
          unless name.is_a?(String) && tools.key?(name)
            settings_error!('places.yml: recovery.dependencies must name tools listed in tools.yml')
          end
          unless deps.is_a?(Array) && deps.all? { |n| n.is_a?(String) && tools.key?(n) }
            settings_error!('places.yml: recovery.dependencies must name tools listed in tools.yml')
          end
        end
      end
    end

    def host_override_unsafe!
      unsafe!('host rule overrides user', 'remove conflicting override')
    end

    def host_rule_conflict?(path)
      return false if @security_rules.empty?
      folded = fold_path(path)
      @security_rules.any? do |rule|
        other = fold_path(rule)
        folded == other || folded.start_with?(other + '/') || other.start_with?(folded + '/')
      end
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
        if req
          mixed_pair! unless installed_version(req[:name]) == req[:version]
        end
        next unless plan[:kind] == :tool
        entry = plan[:entries].first
        info = UG::Tools.inspect_installed_release(@root, entry[:tool_name], id: 'places-unsafe')
        version = req && req[:version]
        mixed_pair! unless info['status'] == 'ok' && version && info['version'] == version
        source = File.join(info['dir'], entry[:tool_path])
        stored = File.join(@store, commit, plan[:name])
        mixed_pair! unless same_item?(source, stored, true)
      end
      true
    end

    def validate_writable_paths(doc, tools)
      directories = {}
      declared = { 'state' => [], 'cache' => [] }
      DATA_ROOTS.each do |kind, root|
        paths = doc.fetch(kind, [])
        settings_error!("places.yml: #{kind} must be a list") unless paths.is_a?(Array)
        paths.each do |path|
          if relative_name?(path) && path.start_with?(root)
            tool, child = path.delete_prefix(root).split('/', 2)
            if child && tools.key?(tool)
              settings_error!("places.yml: duplicate #{kind} directory") if directories.key?(path)
              directories[path] = [kind, tool]
              declared[kind] << path
              next
            end
          end
          settings_error!("places.yml: #{kind} must name a directory below #{root}<tool>/ for a listed tool")
        end
      end
      writes = doc.fetch('writes', [])
      settings_error!('places.yml: writes must be a list') unless writes.is_a?(Array)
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
      Array(writable['state']).select { |p| p.is_a?(String) } +
        Array(writable['cache']).select { |p| p.is_a?(String) }
    end

    def require_declared_write(write, directories, where)
      unless write.is_a?(Hash) && write.size == 3 && DATA_ROOTS.key?(write['kind']) &&
             write['tool'].is_a?(String) && write['path'].is_a?(String)
        settings_error!("#{where} must specify tool, kind (state or cache) and path")
      end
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
        if entry[:kind] == :path && under_any?(entry[:from_rel], owner_only)
          unsafe!('places.yml: a place names an owner_only item')
        end
      end
    end

    def under_any?(rel, names)
      folded = fold_path(rel)
      names.any? do |name|
        other = fold_path(name)
        folded == other || folded.start_with?(other + '/')
      end
    end

    def check_path_set!(values, message, allow_exact_duplicate, action = nil)
      exact = {}
      chosen = values.select do |value|
        next false if allow_exact_duplicate && exact[value]
        exact[value] = true
        true
      end
      seen = {}
      chosen.map { |value| fold_path(value) }.sort.each do |folded|
        parts = folded.split('/')
        bad = seen[folded]
        (1...parts.length).each { |i| bad ||= seen[parts[0...i].join('/')] }
        if bad
          action ? settings_error!(message, action) : settings_error!(message)
        end
        seen[folded] = true
      end
    end

    def check_entry_conflicts!(entries)
      check_path_set!(entries.map { |e| e[:to] }.compact, 'places.yml: two entries share or nest a to path', false)
      seen_store = {}
      entries.each do |entry|
        next unless entry[:kind] == :path || entry[:kind] == :tool
        folded = fold_path(entry[:from_rel])
        if seen_store[folded] && seen_store[folded] != entry[:kind]
          settings_error!('places.yml: two places overlap in the store')
        end
        seen_store[folded] = entry[:kind]
      end
      check_path_set!(entries.select { |e| e[:kind] == :path || e[:kind] == :tool }.map { |e| e[:from_rel] },
                      'places.yml: two places overlap in the store', true)
      key_names = entries.select { |e| e[:kind] == :key }.map { |e| e[:key] }.uniq
      seen = {}
      key_names.each do |name|
        folded = fold_path(name)
        settings_error!('places.yml: two key names differ only by case or normalization') if seen[folded]
        seen[folded] = true
      end
    end

    def parse_requires(value, tools, where)
      unless value.is_a?(String) && PRINTABLE_RE =~ value
        settings_error!("#{where}: requires_tool must be given as text")
      end
      match = /\A([a-z0-9][a-z0-9._-]{0,63})(?:@([A-Za-z0-9][A-Za-z0-9._+-]{0,63}))?\z/.match(value)
      unless match
        settings_error!("#{where}: requires_tool must be name or name@version")
      end
      name = match[1]
      version = match[2]
      if version.nil?
        unless tools.key?(name)
          settings_error!("#{where}: requires_tool without a version needs a tools.yml entry")
        end
        version = tools[name]
      elsif version == 'latest' || version == 'current'
        settings_error!("#{where}: requires_tool version is not exact")
      end
      { name: name, version: version }
    end

    def group_entries(entries)
      groups = {}
      entries.each do |entry|
        key = if entry[:kind] == :key
                [:key, entry[:key]]
              elsif entry[:kind] == :tool
                [:tool, entry[:from_rel]]
              else
                [:path, entry[:from_rel]]
              end
        groups[key] ||= []
        groups[key] << entry
      end
      groups
    end

    def validate_store_groups!(groups)
      groups.each_value do |list|
        first = list.first
        list.each do |entry|
          if entry[:requires] != first[:requires]
            settings_error!('places.yml: two entries for the same source differ in requires_tool')
          end
          if entry[:validator] != first[:validator]
            settings_error!('places.yml: two entries for the same source differ in validator')
          end
        end
      end
    end

    def owner_config_file!(st, rel)
      unless [0, Process.euid].include?(st.uid) && (st.mode & 0o022) == 0
        settings_error!("places.yml: from #{rel} is not an owner config file", 'place it from the owner config repository')
      end
    end

    def validate_sources!(source, groups, owner_only, owner_real)
      source_st = begin
        File.lstat(source)
      rescue SystemCallError
        nil
      end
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
      unless info['status'] == 'ok'
        settings_error!("places.yml: from #{entry[:display_from]} needs the tool #{entry[:tool_name]} installed")
      end
      if entry[:requires].is_a?(Hash) && entry[:requires][:version] &&
         info['version'] != entry[:requires][:version]
        settings_error!("places.yml: from #{entry[:display_from]} needs the tool #{entry[:tool_name]} installed")
      end
      info['dir']
    end

    def check_tool_source!(entry)
      root = tool_source_dir(entry)
      rel = entry[:tool_path]
      parts = rel.split('/')
      current = root
      parts.each_with_index do |part, index|
        current = File.join(current, part)
        begin
          st = File.lstat(current)
        rescue Errno::ENOENT, Errno::ENOTDIR
          settings_error!("places.yml: from #{entry[:display_from]} is missing in the tool")
        end
        if st.symlink?
          unsafe!("places.yml: from #{entry[:display_from]} holds a link")
        end
        if ![0, Process.euid].include?(st.uid) || (st.mode & 0o022) != 0
          unsafe!("places.yml: from #{entry[:display_from]} is not protected")
        end
        last = index == parts.length - 1
        if !last
          unless st.directory?
            settings_error!("places.yml: from #{entry[:display_from]} is not a plain path")
          end
          next
        end
        unless st.directory? || st.file?
          unsafe!("places.yml: from #{entry[:display_from]} is not a plain file or folder")
        end
        if st.directory?
          walk_check_tree(current, rel, [], [], true)
        elsif st.file? && st.nlink > 1
          unsafe!("places.yml: from #{entry[:display_from]} holds a hard-linked file")
        end
      end
    end

    def owner_only_realpaths(source, owner_only)
      result = []
      owner_only.each do |name|
        path = File.join(source, name)
        next unless exists_lstat?(path)
        begin
          result << File.realpath(path)
        rescue SystemCallError
          next
        end
      end
      result
    end

    def check_source_tree(source, rel, owner_only, owner_real)
      parts = rel.split('/')
      current = source
      parts.each_with_index do |part, index|
        current = File.join(current, part)
        begin
          st = File.lstat(current)
        rescue Errno::ENOENT, Errno::ENOTDIR
          settings_error!("places.yml: from #{rel} is missing in the commit")
        end
        if st.symlink?
          unsafe!("places.yml: from #{rel} holds a link")
        end
        owner_config_file!(st, rel)
        last = index == parts.length - 1
        if !last
          unless st.directory?
            settings_error!("places.yml: from #{rel} is not a plain path")
          end
          next
        end
        unless st.directory? || st.file?
          unsafe!("places.yml: from #{rel} is not a plain file or folder")
        end
        check_real_under_owner!(current, owner_real)
        if st.directory?
          walk_check_tree(current, rel, owner_only, owner_real)
        elsif st.file? && st.nlink > 1
          unsafe!("places.yml: from #{rel} holds a hard-linked file")
        end
      end
      true
    end

    def walk_check_tree(dir, rel, owner_only, owner_real, tool_release = false)
      Dir.entries(dir).sort.each do |name|
        next if name == '.' || name == '..'
        if CONTROL_RE.match?(name)
          unsafe!("places.yml: from #{rel} holds a name with a control character")
        end
        if reserved_segment?(name)
          unsafe!("places.yml: from #{rel} holds a reserved name")
        end
        path = File.join(dir, name)
        child_rel = "#{rel}/#{name}"
        if under_any?(child_rel, owner_only)
          unsafe!("places.yml: from #{rel} contains an owner_only item")
        end
        st = File.lstat(path)
        if st.symlink?
          unsafe!("places.yml: from #{rel} holds a link")
        end
        owner_config_file!(st, child_rel) unless tool_release
        if st.directory?
          if tool_release && (![0, Process.euid].include?(st.uid) || (st.mode & 0o022) != 0)
            unsafe!("places.yml: from #{rel} is not protected")
          end
          check_real_under_owner!(path, owner_real)
          walk_check_tree(path, child_rel, owner_only, owner_real, tool_release)
        elsif st.file?
          if tool_release && (![0, Process.euid].include?(st.uid) || (st.mode & 0o022) != 0)
            unsafe!("places.yml: from #{rel} is not protected")
          end
          check_real_under_owner!(path, owner_real)
          if st.nlink > 1
            unsafe!("places.yml: from #{rel} holds a hard-linked file")
          end
        else
          unsafe!("places.yml: from #{rel} holds a special file")
        end
      end
    end

    def check_real_under_owner!(path, owner_real)
      return if owner_real.empty?
      real = File.realpath(path)
      owner_real.each do |owner|
        if real == owner || real.start_with?(owner + '/')
          unsafe!('places.yml: a place reaches an owner_only item')
        end
      end
    end

    def secret_state
      @secret_state ||= UG::Secrets.load_state(@data)
    end

    def authorize_key!(name, owner_only)
      state = secret_state
      if UG::Secrets.revoked?(state, name)
        unsafe!('grant revoked', 'request explicit owner grant')
      end
      grant = @secret_grants[name]
      mediated = @owner_secret_names.include?(name) ||
                 (grant && (grant['access'] != 'readable' || %w[owner mediated mediated_access owner_only].include?(grant['audience'].to_s))) ||
                 owner_only.any? { |item|
                   folded = fold_path(item)
                   folded == fold_path(name) || File.basename(folded) == fold_path(name)
                 }
      if mediated
        unsafe!('places.yml: owner_only cannot be placed', 'use mediated operation')
      end
      if grant.nil?
        if state['grants'].is_a?(Hash) && state['grants'].key?(name)
          unsafe!('grant revoked', 'request explicit owner grant')
        end
        unsafe!('places.yml: key not granted', 'ask owner to grant opaque key')
      end
      if UG::Secrets.grant_expired?(grant)
        unsafe!('grant revoked', 'request explicit owner grant')
      end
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
      unless audience == @agent || audience == 'agent'
        unsafe!('places.yml: mismatched audience', 'bind key to consumer')
      end
      if grant['file'].nil? && @key_dir.nil?
        settings_error!('places.yml: a key place needs key_dir in the host settings')
      end
      grant
    end

    def key_file(name)
      grant = @secret_grants[name]
      path = grant && grant['file']
      if path.nil?
        if @key_dir.nil?
          settings_error!('places.yml: a key place needs key_dir in the host settings')
        end
        begin
          dir_st = File.lstat(@key_dir)
        rescue Errno::ENOENT, Errno::ENOTDIR
          settings_error!('key_dir is missing')
        end
        unless dir_st.directory? && !dir_st.symlink?
          unsafe!('key_dir is not a plain folder')
        end
        if (dir_st.mode & 0o077) != 0
          unsafe!('key_dir is open to group or others')
        end
        path = File.join(@key_dir, name)
      end
      begin
        st = File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        settings_error!("places.yml: key #{name} is missing in key_dir")
      end
      unless st.file? && !st.symlink?
        unsafe!('a key file is not a plain file')
      end
      unless st.uid == Process.euid
        unsafe!('a key file belongs to another user')
      end
      if (st.mode & 0o077) != 0
        unsafe!('a key file is open to group or others')
      end
      unless grant && grant['file']
        real_dir = File.realpath(@key_dir)
        real = File.realpath(path)
        unless File.dirname(real) == real_dir
          unsafe!('a key file escapes key_dir')
        end
      end
      path
    end

    def read_key(name)
      UG::Secrets.ensure_not_revoked!(@data, name)
      path = key_file(name)
      bytes = File.open(path, 'rb') { |f| f.read }
      if bytes.empty?
        settings_error!('places.yml: a key file is empty')
      end
      bytes
    end

    def secret_scan_values
      return @secret_scan_values if defined?(@secret_scan_values) && @secret_scan_values
      paths = []
      if @config['secrets'].is_a?(Hash)
        paths.concat(@config['secrets'].values.select { |p| p.is_a?(String) })
      end
      @secret_grants.each do |name, grant|
        path = grant['file']
        path = File.join(@key_dir, name) if path.nil? && @key_dir
        paths << path if path
      end
      values = []
      paths.uniq.each do |path|
        begin
          st = File.lstat(path)
          next unless st.file? && !st.symlink? && st.size <= 4_194_304 && st.uid == Process.euid
          raw = File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read }
          raw = raw.to_s.chomp
          values << raw.dup.force_encoding(Encoding::BINARY) if raw.bytesize >= MIN_SECRET_SCAN
        rescue SystemCallError
          nil
        end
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
        return
      end
      return unless st.file? && !st.symlink?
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
          next
        end
        if st.directory? && !st.symlink?
          scan_tree_for_secrets!(root, action, child, chooser)
        elsif st.file? && !st.symlink?
          file_action = chooser ? chooser.call(child) : action
          scan_file_for_secrets!(path, file_action)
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
      source_real = begin
        File.realpath(source)
      rescue SystemCallError
        return
      end
      paths = []
      paths.concat(@config['secrets'].values.select { |p| p.is_a?(String) }) if @config['secrets'].is_a?(Hash)
      @secret_grants.each do |name, grant|
        path = grant['file']
        path = File.join(@key_dir, name) if path.nil? && @key_dir
        paths << path if path
      end
      paths.uniq.each do |path|
        real = begin
          File.realpath(path)
        rescue SystemCallError
          next
        end
        if real == source_real || real.start_with?(source_real + '/')
          unsafe!('secret value not allowed', 'move secret to host grant')
        end
      end
    end

    def installed_version(name)
      info = UG::Tools.inspect_installed_release(@root, name, id: 'places-unsafe')
      info['status'] == 'ok' ? info['version'] : nil
    end

    def held?(entry)
      return false unless entry[:requires]
      if entry[:requires][:version].nil?
        return installed_version(entry[:requires][:name]).nil?
      end
      installed_version(entry[:requires][:name]) != entry[:requires][:version]
    end

    def plan_groups(groups)
      groups.map do |key, list|
        first = list.first
        {
          kind: key[0],
          name: key[1],
          entries: list,
          requires: first[:requires],
          held: held?(first)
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
      plans.each do |plan|
        next if plan[:held]
        old_placements.each_with_index do |p, i|
          claimed[i] = true if !claimed[i] && placement_matches?(p, plan)
        end
      end
      pending = []
      plans.each do |plan|
        next unless plan[:held]
        candidates = []
        old_placements.each_with_index do |p, i|
          candidates << [i, p] if placement_matches?(p, plan)
        end
        if candidates.empty?
          pending << plan
          next
        end
        if candidates.map { |_i, p| fold_path(p['store']) }.uniq.length > 1
          settings_error!('places.yml: a held entry matches more than one previous placement')
        end
        candidates.each do |i, p|
          if claimed[i]
            settings_error!('places.yml: a held entry matches a previous placement already in use')
          end
          claimed[i] = true
        end
        plan[:preserved] = candidates.map { |_i, p| p }
        plan[:preserved].each do |p|
          if p['kind'] == 'key' && old_keys.none? { |k| fold_path(k) == fold_path(p['store']) }
            settings_error!('places.yml: a held key is not in the previous manifest')
          end
          if p['to'] && !old_links.key?(p['to'])
            settings_error!('places.yml: a held link is not in the previous manifest')
          end
        end
      end
      unless pending.empty?
        if old_placements.each_with_index.any? { |_p, i| !claimed[i] }
          settings_error!('places.yml: a held entry cannot be matched to its previous placement')
        end
        pending.each { |plan| plan[:preserved] = [] }
      end
    end

    def build_links(plans, old_links)
      links = {}
      plans.each do |plan|
        if plan[:held]
          plan[:preserved].each do |p|
            next unless p['to']
            value = old_links[p['to']]
            unless value
              settings_error!('a held link is not in the previous manifest')
            end
            prefix = p['kind'] == 'key' ? "#{@store}/#{KEYS_DIR}/" : "#{@store}/current/"
            unless value.start_with?(prefix)
              settings_error!('a held entry does not match its previous link')
            end
            links[p['to']] = value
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
      out = []
      plans.each do |plan|
        if plan[:held]
          plan[:preserved].each do |p|
            out << { 'kind' => p['kind'], 'store' => p['store'], 'to' => p['to'] }
          end
        else
          plan[:entries].each do |entry|
            out << {
              'kind' => plan[:kind] == :key ? 'key' : 'path',
              'store' => plan[:name],
              'to' => entry[:to]
            }
          end
        end
      end
      out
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
        low = fold_path(other)
        if folded == low || folded.start_with?(low + '/') || low.start_with?(folded + '/')
          settings_error!('places.yml: two placed paths overlap in the store')
        end
      end
      dests << rel
    end

    def add_recovery_files!(source, stage, dests, recovery_files)
      recovery_files.each do |rel|
        folded = fold_path(rel)
        covered = dests.any? do |dest|
          other = fold_path(dest)
          folded == other || folded.start_with?(other + '/')
        end
        next if covered
        next unless exists_lstat?(File.join(source, rel))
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
        FileUtils.rm_rf(stage) rescue nil
        raise
      end
      stage
    end

    def target_matches_plans?(source, plans, target, recovery_files = [])
      allowed = {}
      leaf_dirs = {}
      checks = []
      planned = []
      plans.each do |plan|
        next unless plan[:kind] == :path || plan[:kind] == :tool
        rel = plan[:name]
        planned << fold_path(rel)
        parts = rel.split('/')
        parts.each_index { |i| allowed[fold_path(parts[0..i].join('/'))] = true }
        if plan[:kind] == :path
          src = File.join(source, rel)
        else
          entry = plan[:entries].first
          src = File.join(tool_source_dir(entry), entry[:tool_path])
        end
        st = File.lstat(src) rescue nil
        leaf_dirs[fold_path(rel)] = true if st && st.directory?
        checks << [rel, src]
      end
      recovery_files.each do |rel|
        folded = fold_path(rel)
        next if planned.any? { |name| folded == name || folded.start_with?(name + '/') }
        next unless exists_lstat?(File.join(source, rel))
        parts = rel.split('/')
        parts.each_index { |i| allowed[fold_path(parts[0..i].join('/'))] = true }
        src = File.join(source, rel)
        st = File.lstat(src) rescue nil
        leaf_dirs[folded] = true if st && st.directory?
        checks << [rel, src]
      end
      return false unless tree_allowed?(target, '', allowed, leaf_dirs)
      checks.all? { |rel, src| same_stored_item?(src, File.join(target, rel)) }
    end

    def tree_allowed?(dir, prefix, allowed, leaf_dirs)
      Dir.entries(dir).sort.each do |name|
        next if name == '.' || name == '..'
        rel = prefix.empty? ? name : "#{prefix}/#{name}"
        folded = fold_path(rel)
        return false unless allowed[folded]
        path = File.join(dir, name)
        st = File.lstat(path) rescue nil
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

    def same_stored_item?(src, dst)
      same_item?(src, dst, true)
    end

    def preserve_held(plan, stage, dests, old_commit)
      return if plan[:kind] == :key
      rels = plan[:preserved].select { |p| p['kind'] == 'path' }.map { |p| p['store'] }.uniq
      rels.each do |old_rel|
        unless old_commit
          settings_error!('places.yml: a held entry has no previous commit')
        end
        old_path = File.join(@store, old_commit, old_rel)
        unless exists_lstat?(old_path)
          settings_error!('places.yml: the previous content for a held entry is missing')
        end
        add_dest!(dests, old_rel)
        copy_tree_item(File.join(@store, old_commit), old_rel, stage, old_rel)
      end
    end

    def copy_private_item(root, rel, dest_root, dest_rel)
      src_abs = File.join(root, rel)
      st = File.lstat(src_abs)
      dst_abs = File.join(dest_root, dest_rel)
      make_private_parent_dirs(dest_root, dest_rel)
      if st.directory?
        Dir.mkdir(dst_abs, 0o700) unless exists_lstat?(dst_abs)
        File.chmod(0o700, dst_abs)
        copy_private_children(src_abs, dst_abs)
      elsif st.file?
        if st.symlink? || st.nlink > 1
          unsafe!('places.yml: a source holds a link or hard link')
        end
        copy_private_file(src_abs, dst_abs, (st.mode & 0o111) != 0)
      else
        unsafe!('places.yml: a source is not a plain file or folder')
      end
    end
    def make_private_parent_dirs(root, rel)
      parts = rel.split('/')
      parts[0...-1].each_with_index do |part, index|
        path = File.join(root, parts[0..index].join('/'))
        if exists_lstat?(path)
          st = File.lstat(path)
          unless st.directory? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o700
            unsafe!('places.yml: a private parent path is not a closed folder')
          end
        else
          Dir.mkdir(path, 0o700)
          File.chmod(0o700, path)
        end
      end
    end
    def copy_private_children(src_dir, dst_dir)
      Dir.entries(src_dir).sort.each do |name|
        next if name == '.' || name == '..'
        if CONTROL_RE.match?(name)
          unsafe!('places.yml: a source holds a name with a control character')
        end
        if reserved_segment?(name)
          unsafe!('places.yml: a source holds a reserved name')
        end
        src = File.join(src_dir, name)
        dst = File.join(dst_dir, name)
        st = File.lstat(src)
        if st.symlink?
          unsafe!('places.yml: a source holds a link')
        elsif st.directory?
          Dir.mkdir(dst, 0o700) unless exists_lstat?(dst)
          File.chmod(0o700, dst)
          copy_private_children(src, dst)
        elsif st.file?
          if st.nlink > 1
            unsafe!('places.yml: a source holds a hard-linked file')
          end
          copy_private_file(src, dst, (st.mode & 0o111) != 0)
        else
          unsafe!('places.yml: a source holds a special file')
        end
      end
    end
    def copy_private_file(src, dst, executable)
      File.open(src, 'rb') do |input|
        File.open(dst, 'wb', 0o600) do |out|
          IO.copy_stream(input, out)
          out.flush
          out.fsync
        end
      end
      File.chmod(executable ? 0o500 : 0o400, dst)
    end
    def private_acl?(path)
      out = nil
      ok = false
      begin
        IO.popen([{ 'LC_ALL' => 'C' }, '/bin/ls', '-lde', path], err: File::NULL) { |io| out = io.read }
        ok = $?.nil? || $?.success?
      rescue StandardError
        ok = false
      end
      return false unless ok && out
      lines = out.split("\n")
      return false if lines.length <= 1
      lines[1..-1].any? { |line| line =~ /\A\s*\d+:/ && line =~ /\ballow\b/ }
    end
    def verify_private_tree!(root)
      st = File.lstat(root)
      unless st.directory? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o700 && !private_acl?(root)
        unsafe!('the owner commit copy is not a closed folder')
      end
      Dir.entries(root).sort.each do |name|
        next if name == '.' || name == '..'
        if CONTROL_RE.match?(name) || reserved_segment?(name)
          unsafe!('the owner commit copy holds an unsafe name')
        end
        path = File.join(root, name)
        child = File.lstat(path)
        if child.symlink?
          unsafe!('the owner commit copy holds a link')
        elsif child.directory?
          verify_private_tree!(path)
        elsif child.file?
          mode = child.mode & 0o777
          unless child.uid == Process.euid && child.nlink == 1 && (child.mode & 0o7000) == 0 &&
                 [0o400, 0o500].include?(mode) && !private_acl?(path)
            unsafe!('the owner commit copy holds a file that is not a closed private file')
          end
        else
          unsafe!('the owner commit copy holds a special file')
        end
      end
    end
    def copy_tree_item(root, rel, dest_root, dest_rel)
      src_abs = File.join(root, rel)
      st = File.lstat(src_abs)
      dst_abs = File.join(dest_root, dest_rel)
      make_parent_dirs(dest_root, dest_rel)
      if st.directory?
        Dir.mkdir(dst_abs, 0o755) unless exists_lstat?(dst_abs)
        File.chmod(0o755, dst_abs)
        copy_children(src_abs, dst_abs)
      elsif st.file?
        if st.symlink? || st.nlink > 1
          unsafe!('places.yml: a source holds a link or hard link')
        end
        copy_file(src_abs, dst_abs, (st.mode & 0o111) != 0)
      else
        unsafe!('places.yml: a source is not a plain file or folder')
      end
    end

    def copy_children(src_dir, dst_dir)
      Dir.entries(src_dir).sort.each do |name|
        next if name == '.' || name == '..'
        if CONTROL_RE.match?(name)
          unsafe!('places.yml: a source holds a name with a control character')
        end
        if reserved_segment?(name)
          unsafe!('places.yml: a source holds a reserved name')
        end
        src = File.join(src_dir, name)
        dst = File.join(dst_dir, name)
        st = File.lstat(src)
        if st.symlink?
          unsafe!('places.yml: a source holds a link')
        elsif st.directory?
          Dir.mkdir(dst, 0o755) unless exists_lstat?(dst)
          File.chmod(0o755, dst)
          copy_children(src, dst)
        elsif st.file?
          if st.nlink > 1
            unsafe!('places.yml: a source holds a hard-linked file')
          end
          copy_file(src, dst, (st.mode & 0o111) != 0)
        else
          unsafe!('places.yml: a source holds a special file')
        end
      end
    end

    def copy_file(src, dst, executable)
      File.open(src, 'rb') do |input|
        File.open(dst, 'wb', 0o600) do |out|
          IO.copy_stream(input, out)
          out.flush
          out.fsync
        end
      end
      File.chmod(executable ? 0o555 : 0o444, dst)
    end

    def make_parent_dirs(root, rel)
      parts = rel.split('/')
      parts[0...-1].each_with_index do |part, index|
        path = File.join(root, parts[0..index].join('/'))
        if exists_lstat?(path)
          st = File.lstat(path)
          unless st.directory? && !st.symlink?
            unsafe!('places.yml: a placed parent path is not a folder')
          end
        else
          Dir.mkdir(path, 0o755)
          File.chmod(0o755, path)
        end
      end
    end

    def check_stage_owner_only!(stage, owner_only)
      return if owner_only.empty?
      walk_stage(stage, '', owner_only)
    end

    def walk_stage(dir, rel, owner_only)
      Dir.entries(dir).sort.each do |name|
        next if name == '.' || name == '..'
        child = rel.empty? ? name : "#{rel}/#{name}"
        if under_any?(child, owner_only)
          unsafe!('the prepared package contains an owner_only item')
        end
        path = File.join(dir, name)
        st = File.lstat(path)
        if st.symlink?
          unsafe!('the prepared package contains a link')
        elsif st.directory?
          walk_stage(path, child, owner_only)
        elsif !st.file?
          unsafe!('the prepared package contains a special file')
        end
      end
    end

    def check_plain_target!(target)
      st = File.lstat(target)
      unless st.directory? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o755
        unsafe!('the store commit path is not a plain folder')
      end
    end

    def legacy_target?(target_id)
      return false unless target_id == @real_commit
      path = manifest_path(target_id)
      return false unless exists_lstat?(path)
      st = File.lstat(path)
      return false unless st.file? && !st.symlink? && st.uid == Process.euid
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
      digest = Digest::SHA256.new
      feed_tree_digest(digest, root, '')
      digest.hexdigest
    end

    def feed_tree_digest(digest, dir, rel)
      Dir.entries(dir).sort.each do |name|
        next if name == '.' || name == '..'
        child = rel.empty? ? name : "#{rel}/#{name}"
        path = File.join(dir, name)
        st = File.lstat(path)
        if st.symlink?
          unsafe!('the store stage holds a link')
        elsif st.directory?
          digest.update("d #{child.bytesize}:#{child} #{st.mode & 0o777}\n")
          feed_tree_digest(digest, path, child)
        elsif st.file?
          file_digest = Digest::SHA256.new
          File.open(path, 'rb') do |file|
            buffer = ''
            file_digest.update(buffer) while file.read(65_536, buffer)
          end
          digest.update("f #{child.bytesize}:#{child} #{st.mode & 0o777} #{st.size} #{file_digest.hexdigest}\n")
        else
          unsafe!('the store stage holds a special file')
        end
      end
    end

    def same_tree?(a, b)
      same_item?(a, b, false)
    end

    def same_item?(a, b, from_source)
      sa = File.lstat(a) rescue nil
      sb = File.lstat(b) rescue nil
      return false unless sa && sb
      if sa.directory?
        return false unless sb.directory?
        expected = from_source ? 0o755 : (sa.mode & 0o777)
        return false unless (sb.mode & 0o777) == expected
        ea = Dir.entries(a).sort.reject { |n| n == '.' || n == '..' }
        eb = Dir.entries(b).sort.reject { |n| n == '.' || n == '..' }
        return false unless ea == eb
        ea.all? { |n| same_item?(File.join(a, n), File.join(b, n), from_source) }
      elsif sa.file?
        return false unless sb.file?
        expected = if from_source
                     (sa.mode & 0o111) != 0 ? 0o555 : 0o444
                   else
                     sa.mode & 0o777
                   end
        return false unless (sb.mode & 0o777) == expected
        File.open(a, 'rb') { |f| f.read } == File.open(b, 'rb') { |f| f.read }
      else
        false
      end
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
      unless exists_lstat?(keys)
        Dir.mkdir(keys, 0o755)
        File.chmod(0o755, keys)
      end
    end

    def write_key_file!(path, bytes)
      dir = File.dirname(path)
      tmp = File.join(dir, ".key-#{Process.pid}-#{rand(1_000_000)}")
      begin
        File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |f|
          f.binmode
          f.write(bytes)
          f.flush
          f.fsync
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
        if tmp && exists_lstat?(tmp)
          File.unlink(tmp) rescue nil
        end
      end
    end

    def secure_key_file!(path)
      ok = begin
        system(CHMOD_BIN, '+a', "user:#{@agent} allow read", path, out: File::NULL, err: File::NULL)
      rescue SystemCallError
        false
      end
      unless ok && key_acl_safe?(path)
        unsafe!('the key read grant failed')
      end
    end

    def key_acl_safe?(path)
      st = File.lstat(path) rescue nil
      return false unless st && st.file? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o600
      out = nil
      status = nil
      begin
        IO.popen([LS_BIN, '-led', path], 'rb') { |io| out = io.read }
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
      names = (new_names + stale_keys).uniq
      names.each do |name|
        path = File.join(keys_dir, name)
        if exists_lstat?(path)
          st = File.lstat(path)
          if st.symlink?
            unsafe!('the store keys folder holds a link')
          end
          snapshot[name] = File.open(path, 'rb') { |f| f.read } if st.file?
        else
          snapshot[name] = nil
        end
      end
    end

    def restore_keys!(snapshot)
      keys_dir = File.join(@store, KEYS_DIR)
      state = UG::Secrets.load_state(@data)
      snapshot.each do |name, bytes|
        path = File.join(keys_dir, name)
        if bytes.nil? || UG::Secrets.revoked?(state, name)
          File.unlink(path) if exists_lstat?(path)
        else
          ensure_keys_dir!(keys_dir)
          write_key_file!(path, bytes)
        end
      end
    end

    def remove_stale_keys!(keys_dir, stale_names)
      stale_names.sort.each do |name|
        path = File.join(keys_dir, name)
        next unless exists_lstat?(path)
        st = File.lstat(path)
        if st.symlink?
          unsafe!('the store keys folder holds a link')
        end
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
        File.unlink(current) if exists_lstat?(current)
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
        File.unlink(tmp) if exists_lstat?(tmp)
      end
    end

    def prune_commits(keep_commit, also_keep = [])
      cutoff = Time.now - PRIOR_SECONDS
      referenced = applied_service_commits
      mdir = File.join(@data, MANIFEST_DIR)
      return unless exists_lstat?(mdir)
      keep = Array(also_keep)
      Dir.entries(mdir).sort.each do |name|
        match = /\A([0-9a-f]{40}(?:[0-9a-f]{24})?|local-[0-9a-f]{64})\.json\z/.match(name)
        next unless match
        old = match[1]
        next if keep.include?(old)
        next if old == keep_commit || referenced.nil? || referenced.include?(old)
        mpath = File.join(mdir, name)
        begin
          mst = File.lstat(mpath)
          next unless mst.file? && !mst.symlink?
        rescue SystemCallError
          next
        end
        cdir = File.join(@store, old)
        if exists_lstat?(cdir)
          begin
            cst = File.lstat(cdir)
            next unless cst.directory? && !cst.symlink?
            next unless cst.mtime < cutoff
          rescue SystemCallError
            next
          end
          unsafe!('generation in use', 'retain until reader finishes') if active_reader?(old)
          begin
            FileUtils.rm_rf(cdir)
          rescue SystemCallError
            next
          end
          File.unlink(mpath) rescue nil
          prune_commit_private!(old)
        elsif mst.mtime < cutoff
          unsafe!('generation in use', 'retain until reader finishes') if active_reader?(old)
          File.unlink(mpath) rescue nil
          prune_commit_private!(old)
        end
      end
    end

    def active_reader?(commit)
      targets = [File.join(@store, commit), File.join(@data, COMMITS_DIR, commit),
                 manifest_path(commit), File.join(@data, SERVICES_DIR, "#{commit}.json")]
      targets = targets.select { |path| exists_lstat?(path) }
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
        begin
          st = File.lstat(path)
          st.file? && !st.symlink? && (st.mode & 0o022) == 0 && File.executable?(path)
        rescue SystemCallError
          false
        end
      end
      return true if lsof.nil?
      targets.each do |target|
        cmd = [lsof, '-nP', '-F', 'p']
        if File.directory?(target)
          cmd += ['+D', target]
        else
          cmd += [target]
        end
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
      begin
        cst = File.lstat(copy)
        FileUtils.rm_rf(copy) if cst.directory? && !cst.symlink? && cst.uid == Process.euid
      rescue SystemCallError
        nil
      end
      manifest = File.join(@data, SERVICES_DIR, "#{commit}.json")
      begin
        mst = File.lstat(manifest)
        File.unlink(manifest) if mst.file? && !mst.symlink? && mst.uid == Process.euid
      rescue SystemCallError
        nil
      end
    end

    def applied_service_commits
      path = File.join(@data, 'services.applied.json')
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return []
      end
      unless st.file? && !st.symlink? && st.uid == Process.euid && st.size <= 1_048_576
        return nil
      end
      doc = Services.read_json(path, 1_048_576)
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
              next unless item.start_with?(prefix)
              add.call(item[prefix.length..-1].split('/', 2).first)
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
