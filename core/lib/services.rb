require 'fileutils'
require 'json'
require 'digest'
require 'etc'
require 'yaml'
require 'shellwords'
require 'securerandom'
require_relative 'sync'
require_relative 'links'
require_relative 'tools'
require_relative 'paths'
require_relative 'schema'
require_relative 'launchd'
require_relative 'process'
require_relative 'schedule'
require_relative 'secrets'

module UG
  module Services
    FORMAT = 1
    NAME_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze
    CONTROL_RE = /[\x00-\x1f\x7f]/.freeze
    PRINTABLE_RE = /\A[^\x00-\x1f\x7f]+\z/.freeze
    DIGEST_RE = /\A[0-9a-f]{64}\z/.freeze
    FIELDS = %w[name run as when requires_tool route upstream allowed_args limit env secret_env missed sandbox].freeze
    LABEL_PREFIX = 'underground.svc.'.freeze
    PLIST_HEADER = [
      '<?xml version="1.0" encoding="UTF-8"?>',
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
      '<plist version="1.0">',
      '<dict>'
    ].freeze
    LOG_PATH = '.local/state/underground/log.jsonl'.freeze
    STATE_DIR = '.local/state/underground/services'.freeze
    MAX_LIMIT = Schedule::MAX_LIMIT
    MAX_LIST = 200
    NAME_SPEC = { type: 'string', pattern: NAME_RE, required: true }.freeze
    COMMIT_SPEC = { type: 'string', pattern: COMMIT_RE, required: true }.freeze
    INTERVAL_SPEC = { type: 'integer', allow_nil: true, pattern: ->(v) { v.between?(1, 86_400) } }.freeze
    CALENDAR_SPEC = {
      type: 'array', allow_nil: true,
      pattern: lambda do |v|
        v.length == 2 && v[0].is_a?(Integer) && v[0].between?(0, 23) &&
          v[1].is_a?(Integer) && v[1].between?(0, 59)
      end
    }.freeze
    CODE_SEARCH = begin
      doc = Files.read_json(File.join(__dir__, 'code_search.json'), 65_536)
      list = ->(v) { v.is_a?(Array) && v.all? { |x| x.is_a?(String) } }
      keys = %w[env_containers native_keys system_path option_flags letter_flags option_prefixes]
      ok = doc.is_a?(Hash) && keys.all? { |k| list.call(doc[k]) } &&
           doc['env_keys'].is_a?(Hash) && doc['env_keys'].values.all?(&list)
      unless ok
        raise UG::Error.new(77, 'service-confinement', 'the code search rules are not available', 'run ug-setup')
      end
      doc
    end

    def self.public_result(program, facts, message)
      { 'format' => FORMAT, 'program' => program, 'state' => message ? 'attention' : 'ok',
        'facts' => facts.map { |name, text| { 'name' => name, 'text' => text } },
        'messages' => message ? [message] : [] }
    end

    def self.text?(value, max = nil)
      value.is_a?(String) && PRINTABLE_RE.match?(value) && (max.nil? || value.length <= max)
    end

    def self.error!(code, id, text, action = nil)
      raise UG::Error.new(code, id, text, action)
    end

    def self.invalid!(text)
      raise UG::Error.new(78, 'services-invalid', text, 'correct services.yml and run the sync again')
    end

    def self.unsafe!(text, action = 'fix what the message names; nothing was changed')
      raise UG::Error.new(77, 'services-unsafe', text, action)
    end

    def self.guard_class!
      require_relative 'guard'
      raise UG::Error.new(77, 'guard-missing', 'required guard is missing', 'run ug-setup') unless defined?(UG::Guard)
      UG::Guard
    rescue LoadError
      raise UG::Error.new(77, 'guard-missing', 'required guard is missing', 'run ug-setup')
    end

    def self.owner_unsafe!(label, text)
      unsafe!(text, "restore #{label} from a known good copy in the owner folder, then run ug-sync again")
    end

    READ_ERRORS = {
      not_plain: 'is not a plain file', unsafe: 'is not a plain file', unreadable_mode: 'is not readable',
      large: 'is too large', disappeared: 'disappeared while reading', unreadable: 'could not be read'
    }.freeze

    def self.read_state(path, max, uid: Process.uid)
      st = Files.lstat(path)
      return [:missing, nil] unless st
      return [:not_plain, nil] if st.symlink? || !st.file?
      return [:unsafe, nil] unless st.uid == uid && (st.mode & 0o022) == 0
      return [:unreadable_mode, nil] if (st.mode & 0o444) == 0
      return [:large, nil] if st.size > max
      raw = Files.read(path, max, uid: uid)
      unless raw
        after = Files.lstat(path)
        return [:disappeared, nil] unless after
        return [after.size > max ? :large : :unreadable, nil]
      end
      [:ok, Files.strict_json(raw)]
    rescue JSON::ParserError, EncodingError
      [:invalid, nil]
    rescue SystemCallError
      [:unreadable, nil]
    end

    def self.receipt_problem(st, max, uids, owner_only, hardlink)
      return :not_plain if st.symlink? || !st.file?
      return :hardlink if hardlink && st.nlink != 1
      return :owner unless Array(uids).include?(st.uid)
      return :owner_only if owner_only && (st.mode & 0o077) != 0
      return :mode if (st.mode & 0o022) != 0 || (st.mode & 0o444) == 0
      max && st.size > max ? :large : nil
    end

    def self.read_protected(path, max, uids:, owner_only: false, hardlink: true)
      st = Files.lstat(path)
      return [:missing, nil, nil] unless st
      reason = receipt_problem(st, max, uids, owner_only, hardlink)
      return [reason, nil, st] if reason
      raw = Files.read(path, max)
      return [:unreadable, nil, st] unless raw
      after = Files.lstat(path)
      return [:changed, nil, st] unless after && after.dev == st.dev && after.ino == st.ino
      reason = receipt_problem(after, max, uids, owner_only, hardlink)
      return [reason || :changed, nil, st] if reason
      [:ok, raw, st]
    rescue SystemCallError
      [:unreadable, nil, nil]
    end

    def self.read_owner_json!(path, max, label)
      status, doc = read_state(path, max)
      case status
      when :ok then doc
      when :missing then :missing
      when :invalid then owner_unsafe!(label, "#{label} is not valid JSON")
      else
        text = READ_ERRORS[status]
        owner_unsafe!(label, "#{label} #{text || 'is not valid JSON'}")
      end
    end

    def self.pick_tools(source)
      path = File.join(source, 'tools.yml')
      return {} unless Files.lstat(path)
      doc = UG.yaml(path)
      return {} unless doc.is_a?(Hash) && doc['tools'].is_a?(Array)
      doc['tools'].each_with_object({}) do |entry, out|
        next unless entry.is_a?(Hash) && entry['name'].is_a?(String) && entry['version'].is_a?(String)
        out[entry['name']] = entry['version']
      end
    rescue UG::Error
      {}
    end

    def self.parse_services(source, tools = nil, owner_only = nil)
      path = File.join(source, 'services.yml')
      st = Files.lstat(path)
      return [] unless st
      unsafe!('services.yml is not a plain file') unless st.file? && !st.symlink?
      doc = UG.yaml(path)
      doc = {} if doc.nil?
      invalid!('services.yml must hold a map') unless doc.is_a?(Hash)
      doc.each_key do |k|
        invalid!("services.yml: unknown field #{safe_field(k)}") unless %w[format services].include?(k)
      end
      invalid!('services.yml: format must be 1') if doc.key?('format') && doc['format'] != 1
      list = doc.key?('services') ? doc['services'] : []
      invalid!('services.yml: services must be a list') unless list.is_a?(Array)
      invalid!('services.yml: too many services') if list.length > MAX_LIST
      tools = pick_tools(source) if tools.nil?
      tools = {} unless tools.is_a?(Hash)
      owner_only = read_places_owner_only(source) if owner_only.nil?
      names = {}
      routes = {}
      list.each_with_index.map do |raw, index|
        where = "services.yml item #{index + 1}"
        bad = ->(text) { invalid!("#{where}: #{text}") }
        invalid!("#{where} must be a map") unless raw.is_a?(Hash)
        raw.each_key do |k|
          invalid!("#{where}: unknown field #{safe_field(k)}") unless FIELDS.include?(k) && k.is_a?(String)
        end
        name = raw['name']
        unless name.is_a?(String) && NAME_RE =~ name
          bad.call('name must be lowercase letters, digits, dot, dash or underscore')
        end
        folded = Files.fold(name)
        bad.call("name #{name} repeats") if names.key?(folded)
        names[folded] = true
        as = raw.key?('as') ? raw['as'] : 'agent'
        bad.call('as must be agent or owner') unless %w[agent owner].include?(as)
        run = raw['run']
        unless run.is_a?(Array) && run.length.between?(1, 101)
          bad.call('run must be a list of the program and its arguments')
        end
        run.each { |t| bad.call('run tokens must be short text without control characters') unless text?(t, 500) }
        check_run!(run, as, owner_only, source, where)
        when_raw = raw['when']
        schedule = Schedule.parse_when(when_raw, where)
        missed = nil
        if raw.key?('missed')
          bad.call('missed needs when every or at') unless %w[every at].include?(schedule['kind'])
          missed = raw['missed']
          bad.call('missed must be skip or coalesce') unless %w[skip coalesce].include?(missed)
        end
        missed = 'skip' if missed.nil? && %w[every at].include?(schedule['kind'])
        requires = raw.key?('requires_tool') ? parse_requires(raw['requires_tool'], tools, where) : nil
        route = upstream = nil
        if raw.key?('route')
          route = raw['route']
          unless route.is_a?(String) && valid_route?(route)
            invalid!("#{where}: route must be a plain subpath such as /example")
          end
          froute = Files.fold(route)
          bad.call("route #{route} repeats") if routes.key?(froute)
          routes[froute] = true
          bad.call('route needs upstream') unless raw.key?('upstream')
          upstream = parse_upstream(raw['upstream'], where)
        elsif raw.key?('upstream')
          bad.call('upstream needs route')
        end
        allowed = []
        if raw.key?('allowed_args')
          bad.call('allowed_args needs when: on call') unless schedule['kind'] == 'on_call'
          list_args = raw['allowed_args']
          unless list_args.is_a?(Array) && list_args.length <= 50
            bad.call('allowed_args must be a list of words or regular expressions')
          end
          list_args.each do |pat|
            bad.call('allowed_args entries must be text without control characters') unless text?(pat, 200)
            begin
              Regexp.new(pat)
            rescue RegexpError
              invalid!("#{where}: allowed_args holds an invalid regular expression")
            end
            allowed << pat
          end
        end
        limit = Schedule.parse_limit(raw.key?('limit') ? raw['limit'] : (schedule['kind'] == 'always' ? 'none' : '30m'), where)
        env = nil
        if raw.key?('env')
          env_raw = raw['env']
          unless env_raw.is_a?(Hash) && env_raw.length <= 100
            bad.call('env must be a map of at most 100 environment variables')
          end
          env = {}
          env_raw.each do |key, value|
            ok = key.is_a?(String) && /\A[A-Za-z_][A-Za-z0-9_]*\z/.match?(key) && text?(value, 500)
            bad.call('env entries must be short text without control characters') unless ok
            env[key] = value
          end
        end
        secret_env = nil
        if raw.key?('secret_env')
          secret_raw = raw['secret_env']
          unless secret_raw.is_a?(Hash) && secret_raw.length <= 100
            bad.call('secret_env must be a map of at most 100 environment variables')
          end
          secret_env = {}
          secret_raw.each do |key, name|
            ok = key.is_a?(String) && /\A[A-Za-z_][A-Za-z0-9_]*\z/.match?(key) &&
                 name.is_a?(String) && UG::KEY_NAME_RE.match?(name)
            bad.call('secret_env entries must name an environment variable and a granted key') unless ok
            bad.call("secret_env #{key} repeats env") if env && env.key?(key)
            secret_env[key] = name
          end
        end
        if raw.key?('sandbox')
          bad.call('sandbox must be true or false') unless [true, false].include?(raw['sandbox'])
          bad.call('sandbox is only for as: agent') unless as == 'agent'
        end
        entry = {
          'name' => name, 'run' => run, 'as' => as, 'when' => when_raw, 'when_kind' => schedule['kind'],
          'interval' => schedule['interval'], 'calendar' => schedule['calendar'], 'requires' => requires,
          'route' => route, 'upstream' => upstream, 'allowed_args' => allowed, 'limit' => limit
        }
        entry['missed'] = missed if missed
        entry['sandbox'] = false if raw['sandbox'] == false
        entry['env'] = env if env
        entry['secret_env'] = secret_env if secret_env
        entry
      end
    end

    def self.read_places_owner_only(source)
      path = File.join(source, 'places.yml')
      return [] unless Files.lstat(path)
      doc = UG.yaml(path)
      return [] unless doc.is_a?(Hash) && doc['owner_only'].is_a?(Array)
      doc['owner_only'].select { |x| x.is_a?(String) }
    rescue UG::Error
      []
    end

    def self.safe_field(key)
      text = key.to_s.gsub(CONTROL_RE, '?')
      text.length > 60 ? text[0, 60] + '...' : text
    end

    def self.parse_requires(value, tools, where)
      name, version = Tools.requirement(value, tools, where) { |message| invalid!(message) }
      { 'name' => name, 'version' => version }
    end

    def self.valid_route?(route)
      route.is_a?(String) && route.length <= 200 && Paths.safe_root?(route)
    end

    def self.unix_path_shape?(path)
      path.start_with?('/') && path.length.between?(2, 300) && text?(path) &&
        !path.include?(' ') && !path.include?(':')
    end

    def self.unix_upstream_path?(path)
      unix_path_shape?(path) && path.split('/').none? { |part| part == '.' || part == '..' }
    end

    def self.parse_upstream(value, where)
      port = nil
      if value.is_a?(Integer)
        port = value
      elsif text?(value)
        if (m = /\A(?:#{Regexp.escape(LOOPBACK)}|localhost):([1-9][0-9]{0,4})\z/o.match(value))
          port = m[1].to_i
        elsif /\A[1-9][0-9]{0,4}\z/.match?(value)
          port = value.to_i
        elsif value.start_with?('unix:')
          path = value[5..-1]
          invalid!("#{where}: upstream must be a local port or a unix:/absolute/path") unless unix_path_shape?(path)
          invalid!("#{where}: upstream unix path has a . or .. part") unless unix_upstream_path?(path)
          return "unix:#{path}"
        end
      end
      invalid!("#{where}: upstream must be a local port or a unix:/absolute/path") if port.nil?
      invalid!("#{where}: upstream port must be between 1 and 65535") unless port.between?(1, 65_535)
      "http://#{LOOPBACK}:#{port}"
    end

    def self.valid_upstream?(value)
      return false unless text?(value, 310)
      if (m = /\Ahttp:\/\/#{Regexp.escape(LOOPBACK)}:([1-9][0-9]{0,4})\z/o.match(value))
        return m[1].to_i.between?(1, 65_535)
      end
      value.start_with?('unix:') && unix_upstream_path?(value[5..-1].to_s)
    end

    def self.token_kind(token, where)
      if token.start_with?('store:')
        rel = token[6..-1]
        invalid!("#{where}: store: needs a plain relative path") unless Paths.plain_relative?(rel)
        [:store, rel]
      elsif token.start_with?('tool:')
        parts = token[5..-1].split('/', 2)
        invalid!("#{where}: tool: needs <name>/<plain path>") unless parts.length == 2 && NAME_RE =~ parts[0] && Paths.plain_relative?(parts[1])
        [:tool, parts[0], parts[1]]
      elsif token.start_with?('source:')
        rel = token[7..-1]
        invalid!("#{where}: source: needs a plain relative path") unless Paths.plain_relative?(rel)
        [:source, rel]
      else
        [:literal, token]
      end
    end

    def self.check_run!(run, as, owner_only, source, where)
      first = token_kind(run[0], where)
      invalid!("#{where}: run must start with store:, tool: or source:") if first[0] == :literal
      check_source_token!(first[1], as, owner_only, source, where) if first[0] == :source
      run.drop(1).each do |token|
        next unless token.start_with?('store:', 'tool:', 'source:')
        kind = token_kind(token, where)
        check_source_token!(kind[1], as, owner_only, source, where) if kind[0] == :source
      end
      has_store_config = false
      run.each_with_index do |token, index|
        next unless token == '--config'
        nxt = run[index + 1]
        ok = nxt.is_a?(String) && if nxt.start_with?('store:')
                                    has_store_config = Paths.plain_relative?(nxt[6..-1])
                                  elsif nxt.start_with?('source:')
                                    as == 'owner' && owner_only.is_a?(Array) && Paths.under_any?(nxt[7..-1], owner_only)
                                  end
        invalid!("#{where}: --config must name a store file") unless ok
      end
      invalid!("#{where}: a tool run needs --config with a store file") if first[0] == :tool && !has_store_config
    end

    def self.check_source_token!(rel, as, owner_only, source, where)
      invalid!("#{where}: source: is only for as: owner") unless as == 'owner'
      unless owner_only.is_a?(Array) && Paths.under_any?(rel, owner_only)
        invalid!("#{where}: source:#{rel} is not inside an owner_only item")
      end
      return if source.nil? || !source.is_a?(String)
      path = File.join(source, rel)
      st = Files.lstat(path)
      invalid!("#{where}: source:#{rel} is missing in the commit") unless st
      unsafe!("#{where}: source:#{rel} is a link or special file") if st.symlink? || !(st.file? || st.directory?)
    end

    def self.resolve_argv(run, root, store, data, commit)
      run.map do |token|
        kind = token_kind(token, 'run')
        case kind[0]
        when :store then File.join(store, commit, kind[1])
        when :tool then File.join(root, 'tools', kind[1], 'current', kind[2])
        when :source then File.join(data, 'commits', commit, kind[1])
        else token
        end
      end
    end

    def self.definition_payload(entry, fields, job = nil)
      data = fields.map { |key| [key, entry[key]] }.reject { |_key, value| value.nil? }
      job_ok = job.is_a?(String) && DIGEST_RE.match?(job)
      payload = job_ok ? { 'definition' => data, 'job' => job } : data
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    def self.service_definition_digest(entry, job_digest = nil)
      return nil unless entry.is_a?(Hash)
      fields = %w[name run as when when_kind interval calendar requires route upstream
                  allowed_args limit env secret_env missed sandbox]
      definition_payload(entry, fields, job_digest)
    end

    def self.tool_parts(root, arg)
      prefix = File.join(root.to_s, 'tools') + '/'
      return nil unless arg.is_a?(String) && arg.start_with?(prefix)
      name, child = arg[prefix.length..-1].split('/', 2)
      return nil unless name && child && !child.empty? && NAME_RE.match?(name)
      [name, child]
    end

    def self.tool_name(root, arg)
      tool_parts(root, arg)&.first
    end

    def self.job_digest(spec, root = nil)
      tools = {}
      if root.is_a?(String) && spec['argv'].is_a?(Array)
        spec['argv'].each do |arg|
          parts = tool_parts(root, arg)
          next unless parts && (parts[1] == 'current' || parts[1].start_with?('current/'))
          version = installed_version(root, parts[0])
          tools[parts[0]] = version if version
        end
      end
      requires = spec['requires'].is_a?(Hash) ? [spec['requires']['name'], spec['requires']['version']] : nil
      data = {
        'name' => spec['name'], 'as' => spec['as'], 'commit' => spec['commit'], 'argv' => spec['argv'],
        'paths' => spec['paths'], 'limit' => spec['limit'], 'allowed_args' => spec['allowed_args'],
        'requires' => requires, 'log' => spec['log'], 'tools' => tools.keys.sort.map { |name| [name, tools[name]] }
      }
      data['env'] = spec['env'] if spec['env'].is_a?(Hash) && !spec['env'].empty?
      data['sandbox'] = false if spec['sandbox'] == false
      data['secret_env'] = spec['secret_env'] if spec['secret_env'].is_a?(Hash) && !spec['secret_env'].empty?
      Digest::SHA256.hexdigest(JSON.generate(data))
    end

    def self.iso(time)
      time.utc.strftime('%Y-%m-%dT%H:%M:%SZ')
    end

    def self.now_iso
      iso(Time.now)
    end

    def self.clear_runner_crash_fields(home, name)
      return false unless home.is_a?(String) && NAME_RE.match?(name.to_s)
      path = File.join(home, STATE_DIR, "#{name}.json")
      status, doc = read_state(path, 65_536)
      return false unless status == :ok && doc.is_a?(Hash) && (doc['name'].nil? || doc['name'] == name)
      changed = Schedule.clear_fields!(doc)
      Files.write(path, JSON.generate(doc) + "\n", 0o600) if changed
      changed
    rescue StandardError
      false
    end

    def self.with_lock(path, id, text, action = 'try again later')
      busy = -> { raise UG::Error.new(75, id, text, action) }
      Files.with_lock(path, busy: busy) { yield }
    rescue Files::Unsafe
      raise UG::Error.new(77, 'service-unsafe', 'the service lock file is not safe', 'check the service state folder')
    end

    def self.observe_intent(saved, home, name)
      return saved unless saved.is_a?(Hash) && saved['pending'].is_a?(Hash)
      path = File.join(home, STATE_DIR, "#{name}.lock")
      return saved unless Files.lstat(path)&.file?
      File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |lock|
        return saved if lock.flock(File::LOCK_SH | File::LOCK_NB)
        saved.delete('pending')
        saved['in_progress'] = true
      end
      saved
    rescue SystemCallError
      saved
    end

    def self.append_log(path, block, level, text, run = '0')
      dir = File.dirname(path)
      FileUtils.mkdir_p(dir, mode: 0o700)
      clean = text.to_s.gsub(CONTROL_RE, ' ')[0, 1000]
      entry = {
        'format' => 1, 'time' => now_iso, 'level' => level,
        'run' => run.to_s, 'block' => block.to_s, 'text' => clean
      }
      File.open(path, File::WRONLY | File::CREAT | File::APPEND, 0o600) { |f| f.write(JSON.generate(entry) + "\n") }
      true
    rescue StandardError
      false
    end

    def self.installed_version(root, name)
      Tools.inspect_installed_release(root, name)['version']
    rescue Tools::UnavailableRelease
      nil
    end

    def self.required_tool_installed?(root, entry)
      requires = entry.is_a?(Hash) ? entry['requires'] : nil
      return true unless requires.is_a?(Hash)
      installed_version(root, requires['name'].to_s) == requires['version']
    end

    def self.find_in_path(name, extra = [])
      ENV['PATH'].to_s.split(':').each do |dir|
        next unless dir.start_with?('/')
        candidate = File.join(dir, name)
        return candidate if File.file?(candidate) && File.executable?(candidate)
      end
      extra.each { |c| return c if File.file?(c) && File.executable?(c) }
      nil
    end

    # A login key with a passphrase works for jobs only while the owner's key agent holds it, and the agent is
    # empty after a restart. Returns the first such key the agent does not hold, so the status can say so.
    def self.missing_agent_key(pubs, sock)
      held = nil
      pubs.each do |pub|
        next unless pub.is_a?(String) && pub.end_with?('.pub') && Paths.plain_absolute?(pub)
        priv = pub.delete_suffix('.pub')
        next unless File.file?(pub) && File.file?(priv) && File.readable?(priv)
        open, = ChildProcess.run(['/usr/bin/ssh-keygen', '-y', '-P', '', '-f', priv], env: { 'PATH' => '/usr/bin:/bin' },
                                 timeout: 10, max_output: 65_536, stderr: 0)
        next if open.success?
        listed, out = ChildProcess.run(['/usr/bin/ssh-keygen', '-lf', pub], env: { 'PATH' => '/usr/bin:/bin' },
                                       timeout: 10, max_output: 65_536, stderr: 0)
        print = listed.success? ? out.to_s.split[1] : nil
        next if print.nil?
        if held.nil?
          held = []
          if sock
            ok, list = ChildProcess.run(['/usr/bin/ssh-add', '-l'], env: { 'PATH' => '/usr/bin:/bin', 'SSH_AUTH_SOCK' => sock },
                                        timeout: 10, max_output: 65_536, stderr: 0)
            held = list.to_s.lines.map { |line| line.split[1] }.compact if ok.success?
          end
        end
        return priv unless held.include?(print)
      end
      nil
    rescue SystemCallError, Timeout::Error
      nil
    end

    SSH_ADD = '/usr/bin/ssh-add'

    def self.reload_agent(sock)
      status, = ChildProcess.run([SSH_ADD, '--apple-load-keychain'], env: { 'PATH' => '/usr/bin:/bin', 'SSH_AUTH_SOCK' => sock },
                                 timeout: 20, max_output: 65_536, stderr: 0)
      status.success?
    rescue SystemCallError, Timeout::Error
      false
    end

    class Confinement
      SANDBOX = '/usr/bin/sandbox-exec'.freeze

      def self.check_sandbox!(path = SANDBOX)
        st = Files.lstat(path)
        ok = st && st.file? && !st.symlink? && (st.mode & 0o022) == 0 && File.executable?(path)
        unless ok
          Services.error!(77, 'service-confinement', 'service confinement is not available on this system',
                          'use a supported macOS system or switch the service off')
        end
        path
      end

      def self.quote(value)
        unless Services.text?(value)
          Services.error!(77, 'service-confinement', 'the service confinement path is invalid',
                          'fix the writable path declaration and run ug-sync')
        end
        '"' + value.gsub(/[\\"]/) { |c| "\\#{c}" } + '"'
      end

      # The private temp and cache folders that macOS gives this account (confstr _CS_DARWIN_USER_TEMP_DIR
      # and _CS_DARWIN_USER_CACHE_DIR). The shared /tmp is not one of them.
      def self.temp_dirs
        [65_537, 65_538].map { |key| Etc.confstr(key).to_s.chomp('/') }.select { |path| own_folder?(path) }
      rescue SystemCallError, ArgumentError
        []
      end

      # A service can replace its temp folder with a link to widen the next profile, so a link never counts.
      def self.own_folder?(path, uid = Process.uid)
        return false unless Paths.plain_absolute?(path)
        st = Files.lstat(path, SystemCallError)
        !st.nil? && st.directory? && !st.symlink? && st.uid == uid && (st.mode & 0o022) == 0
      end

      # Narrow tools read everything that the account can read and use the network. They write only in the
      # home and the private temp folders of the account, so the store and the releases stay unchanged.
      def self.profile(home, temp = temp_dirs)
        paths = [home, *temp].flat_map { |path| [path, Paths.real_path(path) || path] }.uniq
        lines = ['(version 1)', '(allow default)', '(deny file-write*)', '(allow file-write*',
                 '  (literal "/dev/null")']
        paths.each { |path| lines << "  (subpath #{quote(path)})" }
        (lines << ')').join("\n") + "\n"
      end

      def self.redirect_env(home, layout, tool)
        env = {}
        return env if tool.nil?
        state_prefix = "#{DATA_ROOTS['state']}#{tool}/"
        cache_prefix = "#{DATA_ROOTS['cache']}#{tool}/"
        state_root = Array(layout['state']).find { |p| p.is_a?(String) && p.start_with?(state_prefix) }
        cache_root = Array(layout['cache']).find { |p| p.is_a?(String) && p.start_with?(cache_prefix) }
        if state_root
          env['HOME'] = File.join(home, state_root)
        end
        env['XDG_CACHE_HOME'] = File.join(home, cache_root) if cache_root
        tmp_root = cache_root || state_root
        if tmp_root
          tmp = File.join(home, tmp_root)
          env['TMPDIR'] = tmp
          env['TMP'] = tmp
        end
        env
      end
    end

    class Engine
      def initialize(config, data, store)
        @config = config.is_a?(Hash) ? config : {}
        account = @config['account'].is_a?(Hash) ? @config['account'] : {}
        @owner, @agent, @root = account.values_at('owner', 'name', 'folder').map(&:to_s)
        @data = data.to_s
        @store = store.to_s
        @proxy_port = @config['proxy_port'].is_a?(Integer) ? @config['proxy_port'] : nil
        UG.validate_proxy_port!(@proxy_port)
      end

      def passwd(name, field)
        pw = Etc.getpwnam(name)
        value = pw.public_send(field)
        value.is_a?(field == :uid ? Integer : String) ? value : nil
      rescue StandardError
        nil
      end

      def owner_home
        passwd(@owner, :dir)
      end

      def owner_uid
        passwd(@owner, :uid)
      end

      def agent_home
        passwd(@agent, :dir)
      end

      def owner_uid_here
        uid = owner_uid
        uid && Process.uid == uid ? uid : nil
      end

      def current_commit
        current = File.join(@store, 'current')
        st = Files.lstat(current)
        return nil unless st && st.symlink?
        target = File.readlink(current)
        return nil unless COMMIT_RE =~ target
        dst = Files.lstat(File.join(@store, target))
        dst && dst.directory? && !dst.symlink? ? target : nil
      rescue StandardError
        nil
      end

      STATE_FIELDS = %w[format enabled].freeze
      APPLIED_FIELDS = %w[format commit jobs routes].freeze
      PRINTABLE_SPEC = { type: 'string', pattern: PRINTABLE_RE }.freeze
      ROUTE_SCHEMA = {
        'name' => NAME_SPEC,
        'path' => { type: 'string', pattern: ->(v) { Services.valid_route?(v) }, required: true },
        'upstream' => { type: 'string', pattern: ->(v) { Services.valid_upstream?(v) }, required: true },
        'port' => { type: 'integer', pattern: ->(v) { v.between?(1, 65_535) }, required: true }
      }.freeze
      JOB_SCHEMA = {
        'name' => NAME_SPEC, 'as' => { type: 'string', value: %w[owner agent], required: true },
        'when_kind' => { type: 'string', value: %w[always every at on_call], required: true },
        'when' => PRINTABLE_SPEC, 'interval' => INTERVAL_SPEC, 'calendar' => CALENDAR_SPEC,
        'argv' => { type: 'array', required: true, min: 1, of: PRINTABLE_SPEC },
        'paths' => { type: 'array', required: true, of: PRINTABLE_SPEC },
        'limit' => { type: 'integer', allow_nil: true, pattern: ->(v) { v.between?(1, Services::MAX_LIMIT) } },
        'missed' => { type: 'string', allow_nil: true, value: %w[skip coalesce] },
        'allowed_args' => { type: 'array', of: PRINTABLE_SPEC.merge(min: 1, max: 200) },
        'tool_versions' => { type: 'map', key: { type: 'string', pattern: ->(key) { UG::Tools.valid_name?(key) } },
                             values: { type: 'string', pattern: ->(version) { Tools.valid_version?(version) } } },
        'env' => { type: 'map', max: 100, key: { type: 'string', pattern: /\A[A-Za-z_][A-Za-z0-9_]*\z/ },
                   values: PRINTABLE_SPEC.merge(max: 500) },
        'secret_env' => { type: 'map', max: 100,
                          key: { type: 'string', pattern: /\A[A-Za-z_][A-Za-z0-9_]*\z/ },
                          values: { type: 'string', pattern: UG::KEY_NAME_RE } },
        'requires' => {
          type: 'map', allow_nil: true,
          fields: {
            'name' => NAME_SPEC,
            'version' => { type: 'string', pattern: ->(version) { Tools.valid_version?(version) }, required: true }
          }
        },
        'route' => { type: 'string', allow_nil: true, pattern: ->(v) { Services.valid_route?(v) } },
        'upstream' => { type: 'string', allow_nil: true, pattern: ->(v) { Services.valid_upstream?(v) } },
        'log' => PRINTABLE_SPEC.merge(allow_nil: true), 'commit' => COMMIT_SPEC,
        'enabled' => { type: 'boolean', value: true, required: true }, 'held' => { type: 'boolean' },
        'error' => PRINTABLE_SPEC.merge(allow_nil: true),
        'job_digest' => { type: 'string', allow_nil: true, pattern: DIGEST_RE },
        'sandbox' => { type: 'boolean' }
      }.freeze

      def load_doc!(path, max, label, fields)
        doc = Services.read_owner_json!(path, max, label)
        return nil if doc == :missing
        unless doc.is_a?(Hash) && doc['format'].eql?(FORMAT) && doc.keys.sort == fields.sort
          Services.owner_unsafe!(label, "#{label} has invalid fields or format")
        end
        doc
      end

      def valid_applied_job?(name, spec)
        spec.is_a?(Hash) && UG::Schema.valid?(spec, JOB_SCHEMA) && spec['name'] == name
      end

      def enabled_names
        label = 'services.state.json'
        doc = load_doc!(File.join(@data, 'services.state.json'), 262_144, label, STATE_FIELDS)
        return [] if doc.nil?
        names = doc['enabled']
        unless names.is_a?(Array) && names.all? { |n| n.is_a?(String) && NAME_RE.match?(n) } && names.uniq == names
          Services.owner_unsafe!(label, "#{label} needs a list of unique service names")
        end
        doc['enabled'].sort
      end

      def set_enabled(names)
        clean = names.select { |n| n.is_a?(String) && Services::NAME_RE =~ n }.uniq.sort
        doc = JSON.generate('format' => FORMAT, 'enabled' => clean) + "\n"
        Files.write(File.join(@data, 'services.state.json'), doc, 0o600)
      end

      def read_applied
        label = 'services.applied.json'
        doc = load_doc!(File.join(@data, 'services.applied.json'), 1_048_576, label, APPLIED_FIELDS)
        return { 'jobs' => {}, 'routes' => [] } unless doc
        unless doc['commit'].is_a?(String) && COMMIT_RE =~ doc['commit']
          Services.owner_unsafe!(label, 'services.applied.json commit must be a commit id')
        end
        jobs = doc['jobs']
        Services.owner_unsafe!(label, 'services.applied.json jobs must be an object') unless jobs.is_a?(Hash)
        jobs.each do |name, spec|
          unless name.is_a?(String) && Services::NAME_RE =~ name
            Services.owner_unsafe!(label, 'services.applied.json has an invalid job name')
          end
          unless spec.is_a?(Hash) && valid_applied_job?(name, spec)
            Services.owner_unsafe!(label, "services.applied.json job #{name} is invalid")
          end
        end
        routes = doc['routes']
        Services.owner_unsafe!(label, 'services.applied.json routes must be a list') unless routes.is_a?(Array)
        routes.each do |route|
          valid = route.is_a?(Hash) && UG::Schema.valid?(route, ROUTE_SCHEMA)
          Services.owner_unsafe!(label, 'services.applied.json has an invalid route') unless valid
        end
        { 'jobs' => jobs, 'routes' => routes, 'commit' => doc['commit'] }
      end

      def manifest_for(commit)
        path = File.join(@data, 'services', "#{commit}.json")
        doc = Files.read_json(path, 2_097_152)
        unless doc.is_a?(Hash) && doc['format'] == FORMAT && doc['commit'] == commit && doc['services'].is_a?(Array)
          raise UG::Error.new(78, 'services-manifest', 'the services manifest for the current commit is missing', 'run ug-sync again')
        end
        doc
      end

      def apply(commit: nil, lock: true, &before_routes)
        return apply_inner(commit: commit, &before_routes) unless lock
        Services.with_lock(File.join(@data, 'services.lock'), 'services-busy', 'another service update is running') do
          apply_inner(commit: commit, &before_routes)
        end
      end

      def apply_inner(commit:)
        enabled = enabled_names
        prev_applied = read_applied
        commit = current_commit if commit.nil?
        raise UG::Error.new(78, 'services-manifest', 'no delivered config for services', 'run ug-sync first') if commit.nil?
        manifest = manifest_for(commit)
        entries = manifest['services']
        prev_jobs = prev_applied['jobs']
        kept_enabled = entries.each_with_object([]) do |entry, kept|
          name = entry['name']
          next unless enabled.include?(name)
          prior = prev_jobs[name]
          next if prior && prior['as'] != entry['as']
          kept << name
        end.sort
        enabled_changed = kept_enabled != enabled
        enabled = kept_enabled
        owner_home = owner_home()
        agent_home = agent_home()
        if !entries.empty? && (owner_home.nil? || agent_home.nil?)
          raise UG::Error.new(78, 'services-settings', 'the account homes cannot be read', 'check the account settings')
        end
        desired = {}
        held = []
        problems = []
        facts = []
        states = {}
        error_names = {}
        routes = []
        owner_services = []
        agent_services = []
        reply = lambda do |reply_routes, reply_problems|
          { 'facts' => facts.sort_by { |f| f['name'] }, 'problems' => reply_problems,
            'held' => held.uniq.sort, 'states' => states, 'routes' => reply_routes }
        end
        mark_error = lambda do |name, text|
          problems << service_problem(name, text)
          error_names[name] = true
          facts.reject! { |f| f['name'] == "service #{name}" }
          facts << { 'name' => "service #{name}", 'text' => "error: #{text}" }
          states[name] = { 'state' => 'error', 'text' => text }
        end
        entries.each do |entry|
          next unless entry.is_a?(Hash) && entry['name'].is_a?(String) && Services::NAME_RE =~ entry['name']
          name = entry['name']
          spec = build_spec(entry, commit, owner_home, agent_home)
          enabled_now = enabled.include?(name)
          if !enabled_now
            facts << { 'name' => "service #{name}", 'text' => 'off' }
            states[name] = { 'state' => 'off' }
          elsif !Services.required_tool_installed?(@root, entry)
            held << name
            facts << { 'name' => "service #{name}", 'text' => "held: needs #{entry['requires']['name']}@#{entry['requires']['version']}" }
            prev = prev_jobs[name]
            desired[name] = kept_spec(prev, entry).merge('held' => true, 'enabled' => true) if prev.is_a?(Hash)
            states[name] = { 'state' => 'held' }
          elsif spec['error']
            prev = prev_jobs[name]
            desired[name] = kept_spec(prev, entry).merge('enabled' => true, 'error' => spec['error']) if prev.is_a?(Hash)
            mark_error.call(name, spec['error'])
          else
            desired[name] = spec
            facts << { 'name' => "service #{name}", 'text' => service_summary(spec) }
            states[name] = { 'state' => 'on', 'when' => spec['when_kind'] }
          end
          if desired[name]
            built = desired[name].dup
            built['enabled'] = enabled.include?(name)
            built['held'] = built['held'] == true
          else
            built = spec
            built['enabled'] = false
            built['held'] = held.include?(name) || !Services.required_tool_installed?(@root, entry)
          end
          item = ITEM_FIELDS.each_with_object({}) { |key, out| out[key] = built[key] }
          item['allowed_args'] ||= []
          item['env'] = built['env'] if built['env'].is_a?(Hash) && !built['env'].empty?
          item['secret_env'] = built['secret_env'] if built['secret_env'].is_a?(Hash) && !built['secret_env'].empty?
          item['tool_versions'] = built['tool_versions'] if built['tool_versions']
          item['sandbox'] = false if built['sandbox'] == false
          if %w[every at].include?(built['when_kind'])
            item['missed'] = %w[skip coalesce].include?(built['missed']) ? built['missed'] : 'skip'
          end
          job_digest = nil
          if built['when_kind'] == 'always'
            job_digest = built['job_digest']
            unless job_digest.is_a?(String) && Services::DIGEST_RE.match?(job_digest)
              job_digest = Services.job_digest(built, @root) if built['argv'].is_a?(Array) && !built['argv'].empty?
            end
            item['job_digest'] = job_digest if job_digest
          end
          item['definition_digest'] = Services.service_definition_digest(entry, job_digest)
          item['error'] = built['error'] if built['error']
          (built['as'] == 'agent' ? agent_services : owner_services) << item
        end
        meta = {
          'format' => FORMAT, 'commit' => commit,
          'account' => { 'name' => @agent, 'owner' => @owner, 'folder' => @root }
        }
        if manifest.is_a?(Hash) && manifest['writable'].is_a?(Hash) && !manifest['writable'].empty?
          meta['writable'] = manifest['writable']
          meta['protected'] = manifest['protected'].is_a?(Array) ? manifest['protected'] : []
        end
        owner_doc = meta.merge('services' => owner_services + agent_services)
        runtime = [owner_doc, meta.merge('services' => agent_services)]
        route_plan_data = plan_routes(desired, error_names, prev_applied['routes'])
        route_state = { 'current' => route_plan_data['previous'].dup, 'withdrawn' => {}, 'failed' => {},
                        'problems' => route_plan_data['problems'].dup }
        prev_keys = route_plan_data['previous']
        initial_keys = route_plan_data['removed'] + route_plan_data['changed'].select { |k| prev_keys.key?(k) }
        withdraw_routes(route_plan_data, initial_keys, route_state)
        unless route_state['failed'].empty?
          abort_routes = route_result(route_plan_data, route_state, {}, route_plan_data['previous'].keys, false)
          unless route_state['withdrawn'].empty?
            prior = prev_applied['commit']
            abort_commit = prior.is_a?(String) && COMMIT_RE =~ prior ? prior : commit
            write_applied(abort_commit, prev_applied['jobs'], abort_routes)
          end
          return reply.call(abort_routes, problems + route_state['problems'])
        end
        set_enabled(kept_enabled) if enabled_changed
        write_runtime_manifests(runtime)
        results = reconcile_role(desired, prev_jobs, 'owner', owner_home).merge(reconcile_role(desired, prev_jobs, 'agent', agent_home))
        retained = {}
        results.each do |name, res|
          next unless res.is_a?(Hash) && res['state'] == 'error'
          text = res['text'].is_a?(String) ? res['text'] : 'the service did not start'
          if name == '@agent'
            problems << { 'id' => 'services-agent', 'text' => text,
                          'do' => 'check the agent login and pinned host key, then run: ug-sync' }
            prev_jobs.each { |n, s| retained[n] = s if scheduled_job?(s, 'agent') }
            next
          end
          retained[name] = prev_jobs[name] if prev_jobs[name].is_a?(Hash)
          mark_error.call(name, text)
        end
        status_problems = collect_job_problems(desired, prev_jobs, owner_home, agent_home, error_names, facts)
        problems.concat(status_problems)
        problems.concat(login_key_problems) if desired.values.any? { |s| s['enabled'] != false }
        final_new_by_key = route_plan_data['new_by_key'].reject { |_k, r| error_names[r['name']] == true }
        final_removed = route_plan_data['previous'].keys.reject { |k| final_new_by_key.key?(k) }.sort
        extra_keys = final_removed.reject do |k|
          route_plan_data['removed'].include?(k) || route_plan_data['changed'].include?(k) ||
            route_state['withdrawn'].key?(k) || route_state['failed'].key?(k)
        end
        withdraw_routes(route_plan_data, extra_keys, route_state) unless extra_keys.empty?
        if block_given? && !yield(desired, states)
          routes = route_result(route_plan_data, route_state, final_new_by_key, final_removed, false)
        else
          routes = route_result(route_plan_data, route_state, final_new_by_key, final_removed, true)
        end
        problems.concat(route_state['problems'])
        write_applied(commit, desired.merge(retained), routes)
        reply.call(routes, problems)
      rescue UG::Error
        raise
      rescue StandardError
        raise UG::Error.new(70, 'services-crashed', 'the services step failed unexpectedly', 'read the log and check the installation')
      end

      def build_spec(entry, commit, owner_home, agent_home)
        name = entry['name']
        as = entry['as']
        home = as == 'owner' ? owner_home : agent_home
        argv = Services.resolve_argv(entry['run'], @root, @store, @data, commit)
        program = argv[0]
        path_ok = Files.lstat(program)
        spec = {
          'name' => name, 'as' => as, 'when_kind' => entry['when_kind'],
          'when' => entry['when'], 'interval' => entry['interval'], 'calendar' => entry['calendar'],
          'argv' => argv, 'paths' => [], 'limit' => entry['limit'],
          'allowed_args' => entry['allowed_args'], 'requires' => entry['requires'],
          'route' => entry['route'], 'upstream' => entry['upstream'],
          'log' => nil, 'commit' => commit, 'enabled' => true, 'held' => false
        }
        fail_spec = ->(error) { spec.merge('argv' => nil, 'paths' => [], 'log' => nil, 'error' => error) }
        unless path_ok && path_ok.file? && !path_ok.symlink? && File.executable?(program)
          return fail_spec.call('the program is missing or cannot be run')
        end
        tools_prefix = File.join(@root, 'tools') + '/'
        prefixes = [@store + '/', tools_prefix, File.join(@data, 'commits') + '/']
        spec['paths'] = argv.select { |arg| prefixes.any? { |prefix| arg.start_with?(prefix) } }
        spec['log'] = File.join(home, STATE_DIR, "#{name}.log")
        versions = {}
        argv.each do |arg|
          next unless arg.start_with?(tools_prefix)
          tool = arg.delete_prefix(tools_prefix).split('/', 2).first
          versions[tool] ||= Services.installed_version(@root, tool)
          return fail_spec.call('the selected tool is missing') unless versions[tool]
        end
        if %w[every at].include?(entry['when_kind'])
          spec['missed'] = %w[skip coalesce].include?(entry['missed']) ? entry['missed'] : 'skip'
        end
        spec['env'] = entry['env'] if entry['env'].is_a?(Hash) && !entry['env'].empty?
        spec['secret_env'] = entry['secret_env'] if entry['secret_env'].is_a?(Hash) && !entry['secret_env'].empty?
        spec['sandbox'] = false if entry['sandbox'] == false
        spec['tool_versions'] = versions unless versions.empty?
        spec['job_digest'] = Services.job_digest(spec, @root) if spec['when_kind'] == 'always'
        spec
      end

      # A held or failing service keeps its last good definition, but not a missing sandbox that the config dropped.
      def kept_spec(prev, entry)
        return prev if prev['sandbox'] != false || entry['sandbox'] == false
        kept = prev.reject { |key, _value| key == 'sandbox' }
        kept['job_digest'] = Services.job_digest(kept, @root) if kept['when_kind'] == 'always'
        kept
      end

      def service_summary(spec)
        return "#{schedule_summary(spec)}, without the sandbox" if spec['sandbox'] == false
        schedule_summary(spec)
      end

      def schedule_summary(spec)
        return 'on (always)' if spec['when_kind'] == 'always'
        return "on (every #{spec['interval']}s)" if spec['when_kind'] == 'every'
        return 'on (on call)' unless spec['when_kind'] == 'at'
        cal = spec['calendar'] || [0, 0]
        format('on (at %02d:%02d)', cal[0].to_i, cal[1].to_i)
      end

      def login_key_problems
        keys = @config['account'].is_a?(Hash) ? @config['account']['login_keys'] : nil
        return [] unless keys.is_a?(Array)
        sock = Links.agent_socket
        key = Services.missing_agent_key(keys, sock)
        return [] unless key
        # After a restart the agent is empty; macOS can refill it from the passphrases in the keychain.
        key = Services.missing_agent_key(keys, sock) if sock && Services.reload_agent(sock)
        return [] unless key
        [{ 'id' => 'login-key',
           'text' => "the key agent does not hold the login key #{key}, so jobs cannot log in to the agent account",
           'do' => "unlock it once with: ssh-add --apple-use-keychain #{key}; later syncs load it again after a restart" }]
      end

      def service_problem(name, text)
        clean = text.to_s.gsub(Services::CONTROL_RE, ' ')[0, 300]
        {
          'id' => "service:#{name}",
          'text' => "service #{name} failed: #{clean}",
          'do' => "read the log with: ug-log #{name}; fix it and run: ug-sync"
        }
      end

      def plist_filter(spec, home)
        out = {
          'name' => spec['name'], 'when_kind' => spec['when_kind'], 'interval' => spec['interval'],
          'calendar' => spec['calendar'], 'log' => spec['log']
        }
        if spec['when_kind'] == 'always'
          digest = spec['job_digest']
          digest = Services.job_digest(spec, @root) unless digest.is_a?(String) && Services::DIGEST_RE.match?(digest)
          out['job_digest'] = digest
        end
        out
      end

      def scheduled_job?(spec, as)
        spec.is_a?(Hash) && spec['as'] == as && spec['when_kind'] != 'on_call'
      end

      ITEM_FIELDS = %w[name as when_kind interval calendar argv paths limit allowed_args requires log
                       enabled held route upstream commit].freeze

      def write_applied(commit, jobs, routes)
        doc = { 'format' => FORMAT, 'commit' => commit, 'jobs' => jobs, 'routes' => routes }
        Files.write(File.join(@data, 'services.applied.json'), JSON.generate(doc) + "\n", 0o600)
      end

      def write_runtime_manifests(runtime)
        owner_doc, agent_doc = runtime
        Files.write(File.join(@store, 'services.json'), JSON.generate(owner_doc) + "\n", 0o600)
        Files.write(File.join(@store, 'services-agent.json'), JSON.generate(agent_doc) + "\n", 0o444)
      end

      def reconcile_role(desired, prev_jobs, role, home)
        jobs = desired.select { |_n, s| scheduled_job?(s, role) }
        return {} unless !jobs.empty? || prev_jobs.values.any? { |s| scheduled_job?(s, role) }
        role == 'owner' ? reconcile_owner(jobs, home) : reconcile_agent(jobs, home)
      end

      def reconcile_owner(jobs, home)
        uid = owner_uid_here
        Services.error!(77, 'services-unsafe', 'the service owner account does not match this process', 'run ug-sync as the account owner') unless uid
        Launchd.install(jobs, home, uid, @root, 'the service plist is not a plain owner file')
      rescue Launchd::Unsafe => e
        raise UG::Error.new(77, 'services-unsafe', e.message, 'check the home folder modes')
      end

      def reconcile_agent(jobs, home)
        request = agent_request(home, 'apply', 'jobs' => {})
        jobs.keys.sort.each do |name|
          spec = jobs[name]
          request['jobs'][name] = plist_filter(spec, home)
        end
        results = {}
        error_all = lambda do |text|
          jobs.each_key { |name| results[name] = { 'state' => 'error', 'text' => text } }
          results['@agent'] = { 'state' => 'error', 'text' => text }
          results
        end
        begin
          data, code = agent_call(request)
        rescue UG::Error => e
          return error_all.call(e.code == 69 ? 'the agent account did not answer' : 'the agent receiver refused the request')
        end
        unless valid_agent_reply?(data, code)
          if data.is_a?(Hash) && data['reason'] == 'job_ownership'
            message = data['message'].is_a?(String) && !data['message'].empty? ? data['message'] : 'job ownership shared'
            action = data['action'].is_a?(String) && !data['action'].empty? ? data['action'] : 'separate managed and agent jobs'
            raise UG::Error.new(77, 'job_ownership', message, action)
          end
          return error_all.call('the agent receiver gave an unexpected answer')
        end
        data['jobs'].each do |name, item|
          next unless name.is_a?(String) && Services::NAME_RE =~ name && jobs.key?(name)
          ok = item.is_a?(Hash) && item['state'] == 'ok'
          results[name] = { 'state' => ok ? 'ok' : 'error', 'text' => ok ? 'loaded' : 'the service did not start' }
        end
        jobs.keys.each do |name|
          results[name] ||= { 'state' => 'error', 'text' => 'the agent receiver gave no answer for the service' }
        end
        results
      end

      def agent_request(home, action, extra = {})
        { 'format' => FORMAT, 'user' => @agent, 'owner' => @owner, 'home' => home,
          'root' => @root, 'store' => @store, 'action' => action }.merge(extra)
      end

      def agent_call(request)
        raw, code = Links.new(@config).call_receiver('ug-service', request)
        data = begin
          Files.strict_json(raw.to_s)
        rescue StandardError
          nil
        end
        [data, code]
      end

      def valid_agent_reply?(data, code)
        code == 0 && data.is_a?(Hash) && data['format'] == FORMAT && data['ok'] == true && data['jobs'].is_a?(Hash)
      end

      def agent_status(names, home)
        data, code = agent_call(agent_request(home, 'status', 'names' => names))
        return nil unless valid_agent_reply?(data, code)
        names.each_with_object({}) do |name, out|
          next unless name.is_a?(String) && Services::NAME_RE =~ name
          item = data['jobs'][name]
          out[name] = Launchd.clean_status(item) if item.is_a?(Hash)
        end
      rescue UG::Error
        nil
      end

      def owner_saved_state(home, name, uid)
        return [nil, false] if home.nil?
        status, doc = Services.read_state(File.join(home, STATE_DIR, "#{name}.json"), 65_536, uid: uid)
        return [nil, false] if status == :missing
        return [nil, true] unless status == :ok && doc.is_a?(Hash) && doc['format'] == FORMAT && doc['name'] == name
        [Services.observe_intent(doc, home, name), false]
      end

      def append_status_facts(name, info, facts)
        return unless facts.is_a?(Array) && info.is_a?(Hash)
        add = ->(label, text) { facts << { 'name' => "service #{name} #{label}", 'text' => text.to_s } }
        if info['missed'].is_a?(Integer) && info['next_run'].is_a?(String) && !info['next_run'].empty?
          add.call('missed slots', info['missed'])
          add.call('next run', info['next_run'])
        end
        add.call('completion', 'in progress') if info['in_progress']
        pending = info['pending']
        if pending.is_a?(Hash)
          last = info['last_confirmed'] if info['last_confirmed'].is_a?(String) && !info['last_confirmed'].empty?
          if last.nil? && info['last_end'].is_a?(String) && !info['last_end'].empty?
            exit_text = info['last_exit'].is_a?(Integer) ? "exit #{info['last_exit']}" : 'result unknown'
            last = "#{exit_text} at #{info['last_end']}"
          end
          last ||= 'none'
          add.call('last confirmed result', last)
          add.call('uncertain effect', pending['effect'].is_a?(String) && !pending['effect'].empty? ? pending['effect'] : "service #{name}")
          add.call('attempts', info['attempts'].is_a?(Integer) ? info['attempts'] : 1)
          add.call('next action', 'reconcile receiver evidence before retrying')
          add.call('completion', 'pending')
        end
        return unless info['unready'] == true || info['crash_loop'] == true
        add.call('unready', info['cause'].is_a?(String) && !info['cause'].empty? ? info['cause'] : 'crash loop: restarts stopped')
        add.call('attempts', info['attempts']) if !pending.is_a?(Hash) && info['attempts'].is_a?(Integer)
        add.call('next action', 'stop restarting, inspect the crash cause and repair before retrying')
      end

      def collect_job_problems(desired, prev_jobs, owner_home, agent_home, known = {}, facts = nil)
        problems = []
        uid = owner_uid_here
        agent_names = desired.select { |_n, s| s['as'] == 'agent' }.keys.sort
        agent_info = agent_names.empty? ? nil : agent_status(agent_names, agent_home)
        desired.keys.sort.each do |name|
          spec = desired[name]
          on_call = spec['when_kind'] == 'on_call'
          next if known.is_a?(Hash) && known[name] == true
          info = if spec['as'] == 'owner'
                   if uid
                     live = on_call ? {} : Launchd.clean_status(Launchd.info(uid, name))
                     saved, saved_bad = owner_saved_state(owner_home, name, uid)
                     saved_bad ? nil : Launchd.with_saved(live, saved, false)
                   end
                 elsif agent_info.is_a?(Hash)
                   agent_info[name]
                 end
          unless info.is_a?(Hash)
            problems << service_problem(name, 'its status could not be read')
            next
          end
          append_status_facts(name, info, facts)
          text = job_problem(info, on_call, spec['when_kind'])
          problems << service_problem(name, text) if text
        end
        problems
      end

      # A daily job reports its first failed run: three in a row would be three days without a word.
      def job_problem(info, on_call, kind = nil)
        return 'effect uncertain; reconcile receiver evidence before retrying' if info['pending'].is_a?(Hash)
        return if on_call
        if info['crash_loop'] == true || info['unready'] == true
          'crash loop: restarts stopped; inspect the crash cause and repair before retrying'
        elsif info['start_failed'] == true
          'the program could not start'
        elsif info['timeout'] == true
          'it timed out'
        elsif info['failures'].is_a?(Integer) && info['failures'] >= 3
          'it keeps crashing'
        elsif kind == 'at' && info['failures'].is_a?(Integer) && info['failures'] >= 1
          "its last run failed (exit #{info['last_exit'].is_a?(Integer) ? info['last_exit'] : 'unknown'})"
        elsif info['loaded'].nil?
          'its status could not be read'
        elsif info['loaded'] == false
          'it could not start'
        end
      end

      def plan_routes(desired, excluded, previous_routes)
        declared = []
        problems = []
        desired.each do |name, spec|
          next if excluded.is_a?(Hash) && excluded[name] == true
          next unless (spec['enabled'] == true || spec['enabled'].nil?) && spec['route'].is_a?(String) && spec['upstream'].is_a?(String)
          unless Services.valid_route?(spec['route']) && Services.valid_upstream?(spec['upstream'])
            problems << route_problem(name.to_s, "the route for #{name} in the manifest is not valid")
            next
          end
          declared << { 'name' => name, 'path' => spec['route'], 'upstream' => spec['upstream'] }
        end
        bin = Services.find_in_path('tailscale', ['/Applications/Tailscale.app/Contents/MacOS/Tailscale',
                                                  '/opt/homebrew/bin/tailscale', '/usr/local/bin/tailscale'])
        routes = []
        if @proxy_port.is_a?(Integer)
          routes = declared.map { |r| r.merge('port' => @proxy_port) }
        else
          declared.each do |r|
            problems << route_problem(r['name'], "no route #{r['path']} was applied: proxy_port is not set in host.yml",
                                      'set proxy_port in host.yml to an explicit port that is not a live port, then run: ug-sync')
          end
        end
        previous = {}
        (previous_routes || read_applied['routes']).each do |r|
          next unless r.is_a?(Hash) && UG::Schema.valid?(r, ROUTE_SCHEMA, allow_extra: true)
          name, path, upstream, port = r.values_at('name', 'path', 'upstream', 'port')
          previous[[port, path]] = { 'name' => name, 'path' => path, 'upstream' => upstream, 'port' => port }
        end
        new_by_key = {}
        routes.each { |r| new_by_key[[r['port'], r['path']]] = r }
        removed = previous.keys.reject { |k| new_by_key.key?(k) }.sort
        changed = routes.map { |r| [r['port'], r['path']] }.reject { |key| same_route?(previous[key], new_by_key[key]) }
        {
          'bin' => bin, 'routes' => routes, 'problems' => problems, 'previous' => previous,
          'new_by_key' => new_by_key, 'removed' => removed, 'changed' => changed
        }
      end

      def same_route?(old, route)
        old.is_a?(Hash) && old['upstream'] == route['upstream'] && old['name'] == route['name']
      end

      def remove_route(bin, state, key, old)
        current = state['current']
        return [:failed, "the route #{old['path']} could not be removed"] if bin.nil?
        checked, conflict = route_port_check(bin, key[0], current)
        return [:failed, conflict] if conflict
        return [:absent, nil] unless route_handler_at(checked, key[1])
        return [:failed, "the route #{old['path']} could not be removed"] unless tailscale_serve(bin, key[0], key[1], 'off')
        post, post_error = read_port_status(bin, key[0])
        return [:failed, "the route #{old['path']} could not be verified: #{post_error}"] if post_error
        return [:failed, "the route #{old['path']} could not be removed"] if route_handler_at(post, key[1])
        current.delete(key)
        [:removed, route_port_conflict(post, key[0], routes_on_port(current, key[0]))]
      end

      def withdraw_routes(plan, keys, state)
        keys.each do |key|
          next if state['withdrawn'].key?(key) || state['failed'].key?(key)
          old = plan['previous'][key]
          next unless old
          outcome, text = remove_route(plan['bin'], state, key, old)
          if outcome == :failed
            state['failed'][key] = old
            state['problems'] << route_problem(old['name'], text)
          else
            state['current'].delete(key)
            state['withdrawn'][key] = old
            state['problems'] << route_problem(old['name'], text) if text
          end
        end
      end

      def route_result(plan, state, new_by_key, removed, apply_sets)
        applied = {}
        set_keys = []
        kept_keys = []
        new_by_key.each do |key, route|
          old = plan['previous'][key]
          if state['failed'].key?(key)
            applied[key] = old if old
          elsif !state['withdrawn'].key?(key) && same_route?(old, route) && state['current'].key?(key)
            applied[key] = route
            kept_keys << key
          else
            set_keys << key
          end
        end
        removed.each do |key|
          old = plan['previous'][key]
          next unless old
          next if state['withdrawn'].key?(key) && !state['failed'].key?(key)
          applied[key] = old if state['failed'].key?(key) || state['current'].key?(key)
        end
        unless kept_keys.empty?
          checked, conflict = route_port_check(plan['bin'], @proxy_port, state['current'])
          kept_keys.each do |key|
            route = new_by_key[key]
            if conflict
              state['problems'] << route_problem(route['name'], conflict)
            elsif !route_handler_at(checked, route['path'])
              set_keys << key
            end
          end
        end
        if apply_sets
          set_keys.each do |key|
            route = new_by_key[key]
            old = plan['previous'][key]
            next if state['failed'].key?(key)
            set_route(plan, state, key, route, old, !old.nil? && state['withdrawn'].key?(key), applied)
          end
        end
        applied.values_at(*new_by_key.keys, *removed).compact
      end

      def set_route(plan, state, key, route, old, old_removed, applied)
        current = state['current']
        fail_set = lambda do |text|
          state['problems'] << route_problem(route['name'], text)
          applied[key] = old if old && !old_removed
        end
        bin = plan['bin']
        return fail_set.call('the tailscale command was not found') if bin.nil?
        _, conflict = route_port_check(bin, route['port'], current)
        return fail_set.call(conflict) if conflict
        ok = tailscale_serve(bin, route['port'], route['path'], route['upstream'])
        post, post_error = read_port_status(bin, route['port'])
        if post_error
          state['problems'] << route_problem(route['name'], "the route #{route['path']} could not be verified: #{post_error}")
          if ok
            applied[key] = route
            current[key] = route
          elsif old && !old_removed
            applied[key] = old
          end
          return
        end
        handler = route_handler_at(post, route['path'])
        unless handler != :ambiguous && proxy_handler_matches?(handler, route['upstream'])
          fail_set.call("the route #{route['path']} could not be set")
          return
        end
        applied[key] = route
        current[key] = route
        state['problems'] << route_problem(route['name'], "the route #{route['path']} could not be set") unless ok
        conflict = route_port_conflict(post, route['port'], routes_on_port(current, route['port']))
        return unless conflict
        if bin && tailscale_serve(bin, route['port'], route['path'], 'off')
          post, error = read_port_status(bin, route['port'])
          if !error && route_handler_at(post, route['path']).nil?
            applied.delete(key)
            current.delete(key)
          end
        end
        state['problems'] << route_problem(route['name'], conflict)
      end

      def routes_on_port(current, port)
        current.select { |key, _route| key[0] == port }.values
      end

      def tailscale_serve(bin, port, path, upstream)
        tailscale_run(bin, ['serve', '--bg', '--yes', "--https=#{port}", "--set-path=#{path}", upstream])
      end

      def route_port_check(bin, port, current)
        state, error = read_port_status(bin, port)
        return [nil, error] if error
        [state, route_port_conflict(state, port, routes_on_port(current, port))]
      end

      def read_port_status(bin, port)
        ok, out = tailscale_run(bin, ['serve', 'status', '--json'], true)
        return [nil, 'the tailscale serve status could not be read'] unless ok
        parse_port_status(out, port)
      end

      def tailscale_run(bin, args, capture = false)
        return capture ? [false, ''] : false if bin.nil?
        env = ENV.to_h.merge('TAILSCALE_BE_CLI' => '1')
        status, out = ChildProcess.run([bin, *args], env: env, timeout: 20,
                                       max_output: capture ? 1_048_577 : 0, stderr: 0)
        ok = status.success? && out.bytesize <= 1_048_576
        capture ? [ok, out] : ok
      rescue Timeout::Error, SystemCallError
        capture ? [false, ''] : false
      end

      def parse_port_status(text, port)
        bad = [nil, 'the tailscale serve status is malformed']
        doc = Files.strict_json(text)
        doc = {} if doc.nil?
        raise 'status' unless doc.is_a?(Hash)
        web, tcp, funnel, services, foreground = %w[Web TCP AllowFunnel Services Foreground].map { |k| doc[k].nil? ? {} : doc[k] }
        raise 'status' unless [web, tcp, funnel, services, foreground].all? { |v| v.is_a?(Hash) }
        funnel.each do |key, value|
          funnel_port = status_port(key, true)
          raise 'status' unless funnel_port && (value == true || value == false)
          return [nil, 'funnel is enabled on this port; refusing to change serve routes'] if value && funnel_port == port
        end
        entries = web.each_with_object([]) do |(hp, cfg), list|
          wp = status_port(hp, true)
          handlers = cfg.is_a?(Hash) ? (cfg['Handlers'] || {}) : nil
          raise 'status' unless wp && handlers.is_a?(Hash) && handlers.all? { |path, handler| status_handler?(path, handler) }
          list << handlers if wp == port
        end
        tcp_map = {}
        tcp.each do |key, handler|
          tcp_port = status_port(key)
          parsed = parse_tcp_handler(handler)
          raise 'status' unless tcp_port && parsed
          tcp_map[tcp_port] = parsed
        end
        foreign = [services, foreground].any? do |group|
          group.values.any? do |cfg|
            cfg.is_a?(Hash) && %w[TCP Web].any? do |field|
              map = cfg[field]
              map.is_a?(Hash) && map.keys.any? { |key| status_port(key, field == 'Web') == port }
            end
          end
        end
        [{ 'web' => entries, 'tcp' => tcp_map, 'foreign' => foreign }, nil]
      rescue StandardError
        bad
      end

      def status_port(value, host = false)
        return nil unless value.is_a?(String)
        if host
          name, sep, port_s = value.rpartition(':')
          return nil if sep.empty? || name.empty?
        else
          port_s = value
        end
        port = port_s.to_i if /\A[1-9][0-9]{0,4}\z/.match?(port_s)
        port && port.between?(1, 65_535) ? port : nil
      end

      def status_handler?(path, handler)
        return false unless path.is_a?(String) && handler.is_a?(Hash)
        return false unless %w[Proxy Path Text Redirect].all? { |f| handler[f].nil? || handler[f].is_a?(String) }
        !handler.key?('AcceptAppCaps') || handler['AcceptAppCaps'].nil? || handler['AcceptAppCaps'].is_a?(Array)
      end

      def parse_tcp_handler(handler)
        return {} if handler.nil?
        return nil unless handler.is_a?(Hash)
        return nil unless %w[HTTPS HTTP].all? { |f| handler[f].nil? || handler[f] == true || handler[f] == false }
        return nil unless %w[TCPForward TerminateTLS].all? { |f| handler[f].nil? || handler[f].is_a?(String) }
        return nil if handler.key?('ProxyProtocol') && !handler['ProxyProtocol'].nil? && !handler['ProxyProtocol'].is_a?(Integer)
        handler
      end

      def route_port_conflict(state, port, old_routes)
        return "port #{port} has other serve handlers" if state['foreign']
        entries = state['web'] || []
        has_tcp = state['tcp'].key?(port)
        return nil if entries.empty? && !has_tcp
        return "port #{port} has other serve handlers" if entries.length != 1 || entries[0].empty?
        old_by_path = {}
        old_routes.each { |r| old_by_path[r['path']] = r['upstream'] }
        entries[0].each do |path, handler|
          expected = old_by_path[path]
          return "port #{port} has other serve handlers" if expected.nil?
          return "the route #{path} was changed outside underground" unless proxy_handler_matches?(handler, expected)
        end
        return "port #{port} has other serve handlers" unless has_tcp && tcp_serves_https?(state['tcp'][port])
        nil
      end

      def route_handler_at(state, path)
        found = (state['web'] || []).map { |handlers| handlers[path] }.compact
        found.length > 1 ? :ambiguous : found.first
      end

      def proxy_handler_matches?(handler, upstream)
        return false unless handler.is_a?(Hash) && handler['Proxy'].is_a?(String) && handler['Proxy'] == upstream
        return false unless (handler.keys - %w[Proxy Path Text Redirect AcceptAppCaps]).empty?
        return false unless %w[Path Text Redirect].all? { |f| handler[f].nil? || handler[f] == '' }
        caps = handler['AcceptAppCaps']
        caps.nil? || (caps.is_a?(Array) && caps.empty?)
      end

      def tcp_serves_https?(handler)
        return false unless handler.is_a?(Hash) && handler['HTTPS'] == true && handler['HTTP'] != true
        return false unless %w[TCPForward TerminateTLS].all? { |f| handler[f].nil? || handler[f] == '' }
        protocol = handler['ProxyProtocol']
        protocol.nil? || protocol == 0
      end

      def route_problem(name, text, action = nil)
        {
          'id' => "service-route:#{name}",
          'text' => text.to_s.gsub(Services::CONTROL_RE, ' ')[0, 300],
          'do' => action || 'check tailscale serve and run ug-sync again'
        }
      end

      def agent_job(name, home)
        status = home ? agent_status([name], home) : nil
        status.is_a?(Hash) && status[name].is_a?(Hash) ? status[name] : nil
      end

      def live_job_loaded?(name, as)
        loaded = live_job_info(name, as)['loaded']
        loaded == true ? true : (loaded == false ? false : nil)
      end

      def live_job_info(name, as)
        return agent_job(name, agent_home) || Launchd.missing(nil) unless as == 'owner'
        uid = owner_uid_here
        uid ? Launchd.clean_status(Launchd.info(uid, name)) : Launchd.missing(nil)
      end

      def saved_job_state(name, as)
        return agent_job(name, agent_home) || {} unless as == 'owner'
        home = owner_home
        doc = home ? Files.read_json(File.join(home, Services::STATE_DIR, "#{name}.json"), 65_536) : nil
        doc.is_a?(Hash) ? doc : {}
      end

      def job_status(name, spec = nil)
        spec ||= read_applied['jobs'][name]
        return { 'state' => 'off' } unless spec.is_a?(Hash)
        if spec['as'] == 'owner'
          uid = owner_uid_here
          info = Launchd.missing(nil)
          saved = nil
          if uid
            info = Launchd.clean_status(Launchd.info(uid, name))
            saved, saved_bad = owner_saved_state(owner_home, name, uid)
            saved = nil if saved_bad
          end
          Launchd.with_saved(info, saved, true)
        else
          agent_job(name, agent_home) || Launchd.missing(nil)
        end
      end
    end

    class Receiver < Links::AgentRequest
      INCLUDE_ID = true
      FAILURES = {
        'bad_request' => [78, 'service_bad_request'],
        'identity' => [2, 'service_identity'],
        'wall' => [77, 'service_wall'],
        'unsafe_store' => [77, 'service_store'],
        'unsafe_home' => [77, 'service_home'],
        'unsafe_job' => [78, 'service_job'],
        'job_ownership' => [77, 'service_job_ownership'],
        'io_error' => [1, 'service_io']
      }.freeze
      MAX_REQUEST = 1_048_576
      PLIST_SPEC = {
        'name' => NAME_SPEC,
        'when_kind' => { type: 'string', value: %w[always every at], required: true },
        'interval' => { allow_nil: true, value: nil },
        'job_digest' => { allow_nil: true, value: nil }
      }.freeze
      PLIST_KIND = {
        'always' => { 'job_digest' => { type: 'string', pattern: DIGEST_RE, required: true } },
        'every' => { 'interval' => INTERVAL_SPEC.merge(required: true, allow_nil: false) },
        'at' => { 'calendar' => CALENDAR_SPEC.merge(required: true, allow_nil: false) }
      }.freeze

      def run
        req = parse_request(@raw)
        raise Refused.new('bad_request') unless %w[apply status].include?(req['action'])
        verify_request(req)
        req['action'] == 'apply' ? apply_jobs(req['jobs']) : status_jobs(req['names'])
      end

      private

      def verify_request(req)
        agent = super
        user, owner, home, root = req.values_at('user', 'owner', 'home', 'root')
        guard = begin
          UG::Services.guard_class!.new('account' => { 'name' => user, 'owner' => owner, 'folder' => root })
        rescue UG::Error
          raise Refused.new('bad_request')
        end
        begin
          guard.check_walls!
        rescue UG::Error
          raise Refused.new('wall')
        end
        begin
          guard.check_path!(File.join(root, 'bin', 'ug-run'), id: 'guard-path')
        rescue UG::Error
          raise Refused.new('unsafe_store')
        end
        @home = home
        @root = root
        @uid = agent.uid
      end

      def valid_spec?(name, spec)
        return false unless name.is_a?(String) && NAME_RE =~ name && spec.is_a?(Hash) && spec['name'] == name
        extra = PLIST_KIND[spec['when_kind']]
        return false unless extra && UG::Schema.valid?(spec, PLIST_SPEC.merge(extra), allow_extra: true)
        log = spec['log']
        base = File.join(@home, STATE_DIR)
        log.is_a?(String) && log.start_with?(base + '/') &&
          Paths.plain_relative?(log[(base.length + 1)..-1]) && log.end_with?('.log')
      end

      def apply_jobs(jobs)
        raise Refused.new('bad_request') unless jobs.is_a?(Hash) && jobs.length <= 200
        jobs.each do |name, spec|
          raise Refused.new('unsafe_job') unless valid_spec?(name, spec)
        end
        begin
          results = Launchd.install(jobs, @home, @uid, @root, 'the service plist is not a plain agent file')
        rescue Launchd::Unsafe
          raise Refused.new('unsafe_home')
        rescue UG::Error => e
          raise Refused.new('job_ownership', e.message, e.action) if e.message == 'job ownership shared'
          raise
        end
        { 'format' => FORMAT, 'ok' => true, 'jobs' => results }
      end

      def status_jobs(names)
        raise Refused.new('bad_request') unless names.is_a?(Array) && names.length <= 200 &&
                                                      names.all? { |n| n.is_a?(String) && NAME_RE =~ n }
        results = names.each_with_object({}) do |name, out|
          info = Launchd.info(@uid, name)
          _, saved = Services.read_state(File.join(@home, STATE_DIR, "#{name}.json"), 65_536, uid: @uid)
          Launchd.with_saved(info, Services.observe_intent(saved, @home, name), true)
          out[name] = info
        end
        { 'format' => FORMAT, 'ok' => true, 'jobs' => results }
      end
    end

    class Runner
      def initialize(root, manifest, role)
        @root = root
        @manifest = manifest
        @role = role
      end

      attr_reader :role, :root

      CODE_SEARCH_ENV = Services::CODE_SEARCH['env_keys'].values.flatten.freeze
      CODE_SEARCH_KEYS = Services::CODE_SEARCH['native_keys'].freeze
      SYSTEM_PATH_DIRS = Services::CODE_SEARCH['system_path'].freeze

      def self.load_manifest(root, role)
        file = role == 'owner' ? 'services.json' : 'services-agent.json'
        doc = Files.read_json(File.join(root, 'config', file), 2_097_152)
        unless doc.is_a?(Hash) && doc['format'] == FORMAT && doc['services'].is_a?(Array) &&
               doc['account'].is_a?(Hash) && doc['account']['folder'] == root
          raise UG::Error.new(78, 'services-manifest', 'the service list is missing or invalid', 'run ug-sync and try again')
        end
        doc
      end

      def find(name)
        entry = NAME_RE =~ name.to_s && @manifest['services'].find { |s| s.is_a?(Hash) && s['name'] == name }
        unless entry
          Services.error!(2, 'service-refused', 'no such service is allowed for this account', 'check the service name')
        end
        entry
      end

      def guard_config
        account = @manifest['account'].is_a?(Hash) ? @manifest['account'] : {}
        account_doc = { 'name' => account['name'].to_s, 'owner' => account['owner'].to_s,
                        'folder' => account['folder'].to_s }
        { 'account' => account_doc, 'modules' => [], 'guard_extra' => nil }
      end

      def guard_check!(entry)
        paths = Array(entry['paths']).select { |p| p.is_a?(String) && p.start_with?(@root + '/') }
        UG::Services.guard_class!.new(guard_config).check_start!(paths: paths)
      end

      def writable_layout!(entry, home)
        empty = { 'state' => [], 'cache' => [], 'writes' => [] }
        doc = @manifest['writable']
        return empty unless doc.is_a?(Hash) && !doc.empty?
        require_relative 'places' unless defined?(UG::Places::Writable)
        boundary = UG::Places::Writable.new(
          doc, home: home, protected: Array(@manifest['protected']).select { |p| p.is_a?(String) },
          protected_roots: %w[config owner tools bin lib wish logs].map { |name| File.join(@root, name) }, uid: Process.uid
        )
        tools = entry_tools(entry)
        check_package_redirects!(doc, home) if @role == 'agent'
        return empty if tools.empty?
        boundary.validate_layout!(tools: tools)
      end

      def check_package_redirects!(doc, home)
        tools_dir = File.join(@root, 'tools')
        roots = begin
          Dir.children(tools_dir).sort.flat_map do |name|
            dir = File.join(tools_dir, name)
            entries = (Dir.children(dir).sort rescue []).reject { |e| e == 'current' || e == '.lifecycle.json' }
            entries.map do |entry|
              path = File.join(dir, entry)
              Paths.real_path(path) if Files.lstat(path)&.directory?
            end.compact
          end
        rescue SystemCallError
          []
        end
        extra = %w[config/current owner].map { |rel| Paths.real_path(File.join(@root, rel)) }
        roots += extra.select { |real| real && File.directory?(real) }
        roots = roots.map { |path| Paths.real_path(path) || path }.uniq
        return if roots.empty?
        paths = Array(doc['state']) + Array(doc['cache'])
        writes = Array(doc['writes']).map { |w| w['path'] if w.is_a?(Hash) && w['path'].is_a?(String) }
        paths += writes.compact
        paths.each do |rel|
          next unless rel.is_a?(String) && !rel.empty?
          real = Paths.real_path(rel.start_with?('/') ? rel : File.join(home, rel))
          next unless real && roots.any? { |root| Paths.under?(real, root) }
          Services.error!(77, 'service-confinement', 'data path inside verified package',
                          'keep agent data outside the verified package')
        end
      end

      def confinement_for(entry, home)
        return nil unless @role == 'agent'
        return nil if entry['sandbox'] == false
        layout = writable_layout!(entry, home)
        tools = entry_tools(entry)
        sandbox = Confinement.check_sandbox!
        profile = Confinement.profile(home)
        tool = tool_name(Array(entry['argv']).first)
        tool ||= tools[0] if tools.length == 1
        env = Confinement.redirect_env(home, layout, tool)
        temp = Confinement.temp_dirs.first
        own = entry['env'].is_a?(Hash) && entry['env'].key?('TMPDIR')
        env = { 'TMPDIR' => temp }.merge(env) if temp && !own
        { 'sandbox' => sandbox, 'profile' => profile, 'env' => env }
      end

      def tool_name(arg)
        Services.tool_name(@root, arg)
      end

      def entry_tools(entry)
        Array(entry['argv']).map { |arg| tool_name(arg) }.compact.uniq
      end

      def check_role!(entry)
        return if entry['as'] == @role
        Services.error!(2, 'service-refused', 'this service runs in another account', 'ask the owner or the other account to run it')
      end

      def check_enabled!(entry)
        return if entry['enabled'] == true
        Services.error!(2, 'service-refused', "service #{entry['name']} is off", "the owner runs: ug-switch --config <host.yml> on #{entry['name']}")
      end

      def check_args!(entry, args)
        raise UG::Error.new(2, 'service-refused', 'too many arguments', 'use at most 50 short arguments') if args.length > 50
        allowed = Array(entry['allowed_args'])
        args.each do |arg|
          ok = Services.text?(arg, 200) && allowed.any? do |pat|
            begin
              Regexp.new("\\A(?:#{pat})\\z").match?(arg)
            rescue RegexpError
              false
            end
          end
          next if ok
          raise UG::Error.new(2, 'service-refused', 'argument is not allowed', 'check the allowed arguments in services.yml')
        end
      end

      def code_search_unsafe!
        raise UG::Error.new(77, 'untrusted-code-search-path', 'untrusted code search path',
                            'remove the untrusted code search path')
      end

      def release_roots(argv)
        roots = []
        Array(argv).each do |arg|
          name = tool_name(arg)
          next unless name
          dir = File.join(@root, 'tools', name)
          version = Services.installed_version(@root, name)
          candidates = [File.join(dir, 'current')]
          candidates << File.join(dir, version) if version
          candidates.each do |candidate|
            real = Paths.real_path(candidate) || candidate
            pair = [File.expand_path(candidate), real]
            roots << pair unless roots.include?(pair)
          end
        end
        roots
      end

      def inside_release?(value, roots, home)
        return false unless value.is_a?(String) && !value.empty?
        return false if value.include?("\0") || value.start_with?('~')
        expanded = value.start_with?('/') ? File.expand_path(value) : File.expand_path(value, home)
        real = Paths.real_path(expanded)
        roots.any? do |lex, root_real|
          Paths.under?(expanded, lex) && (real.nil? || Paths.under?(real, root_real))
        end
      rescue ArgumentError
        false
      end

      def check_code_value!(value, roots, home)
        case value
        when String
          code_search_unsafe! unless inside_release?(value, roots, home)
        when Array
          value.each { |item| check_code_value!(item, roots, home) }
        when Hash
          value.each_value { |item| check_code_value!(item, roots, home) }
        end
      end

      def scan_native_settings!(doc, roots, home)
        case doc
        when Hash
          doc.each do |key, value|
            name = key.to_s.downcase
            if Services::CODE_SEARCH['env_containers'].include?(name) && value.is_a?(Hash)
              value.each do |env_key, env_value|
                token = env_key.to_s.upcase
                next unless CODE_SEARCH_ENV.include?(token)
                check_env_value!(token, env_value.is_a?(String) ? env_value : env_value.to_s, roots, home)
              end
            elsif CODE_SEARCH_KEYS.include?(name)
              check_code_value!(value, roots, home)
            end
            scan_native_settings!(value, roots, home)
          end
        when Array
          doc.each { |item| scan_native_settings!(item, roots, home) }
        end
      end

      def config_paths(argv)
        paths = []
        Array(argv).each_with_index do |arg, index|
          next unless arg.is_a?(String)
          if arg == '--config' && argv[index + 1].is_a?(String)
            paths << argv[index + 1]
          elsif arg.start_with?('--config=')
            paths << arg.split('=', 2)[1]
          end
        end
        paths.uniq
      end

      def check_native_settings!(path, roots, home)
        return unless path.is_a?(String) && path.start_with?('/')
        raw = Files.read(path, 1_048_576)
        return unless raw
        text = raw.dup.force_encoding('UTF-8')
        return unless text.valid_encoding?
        yaml = -> { YAML.safe_load(text, permitted_classes: [], permitted_symbols: [], aliases: false) }
        doc = begin
          text.lstrip.start_with?('{', '[') ? JSON.parse(text, max_nesting: 64) : yaml.call
        rescue StandardError
          yaml.call rescue nil
        end
        scan_native_settings!(doc, roots, home) if doc
      rescue SystemCallError
        nil
      end

      def check_env_value!(name, value, roots, home)
        return unless value.is_a?(String) && !value.empty?
        check = ->(item) { code_search_unsafe! unless inside_release?(item, roots, home) }
        rules = Services::CODE_SEARCH
        keys = rules['env_keys']
        if keys['path'].include?(name)
          value.split(':', -1).each { |part| check.call(part) if !part.empty? && !SYSTEM_PATH_DIRS.include?(part) }
        elsif keys['options'].include?(name)
          tokens = (Shellwords.shellsplit(value) rescue value.split(/\s+/))
          expect = false
          tokens.each do |token|
            if expect
              check.call(token)
              expect = false
            elsif rules['option_flags'].include?(token)
              expect = true
            elsif (flag = rules['letter_flags'].find { |item| token.start_with?(item) && token.length > item.length })
              check.call(token[flag.length..-1])
            elsif rules['option_prefixes'].any? { |prefix| token.start_with?(prefix) }
              check.call(token.split('=', 2)[1].to_s)
            elsif token.start_with?('/', '.', '~') || token.include?('/')
              check.call(token)
            end
          end
        else
          tokens = if keys['preload'].include?(name)
                     value.split(/[\s:]+/)
                   elsif keys['whole'].include?(name)
                     [value]
                   else
                     value.split(':', -1)
                   end
          tokens.each { |token| check.call(token) unless token.empty? }
        end
      end

      def check_launch_code_search!(entry, argv, env, home)
        return true unless @role == 'agent'
        roots = release_roots(argv)
        config_paths(argv).each { |path| check_native_settings!(path, roots, home) }
        (env || {}).each do |key, value|
          name = key.to_s.upcase
          next unless CODE_SEARCH_ENV.include?(name)
          check_env_value!(name, value.to_s, roots, home)
        end
        true
      end

      def secret_environment(entry)
        map = entry['secret_env']
        return {} unless map.is_a?(Hash)
        store = File.join(@root, 'config')
        map.each_with_object({}) do |(key, name), out|
          unless key.is_a?(String) && /\A[A-Za-z_][A-Za-z0-9_]*\z/.match?(key) && name.is_a?(String)
            raise UG::Error.new(78, 'service-settings', 'the service secret declaration is invalid',
                                'run ug-sync and try again')
          end
          out[key] = UG::Secrets.read_store_key(store, name)
        end
      end

      def append_log(home, name, level, text, run)
        path = @role == 'owner' ? File.join(@root, 'owner', 'log.jsonl') : File.join(home, LOG_PATH)
        Services.append_log(path, name, level, text, run)
      end

      def archived_tool_for(program)
        return nil unless program.is_a?(String)
        prefix = File.join(@root, 'tools') + '/'
        return nil unless program.start_with?(prefix)
        name = program[prefix.length..-1].split('/').first
        return nil unless name.is_a?(String) && NAME_RE.match?(name)
        raw = Files.read(UG::Tools.tool_state_path(@root, name), 4096)
        doc = raw ? Files.strict_json(raw) : nil
        doc.is_a?(Hash) && doc['state'] == 'archived' ? name : nil
      rescue SystemCallError, JSON::ParserError
        nil
      end

      def execute(entry, extra, home, capture, job: false)
        with_service_lock(entry, home) do
          execute_locked(entry, extra, home, capture, job: job)
        end
      end

      def execute_locked(entry, extra, home, capture, job: false)
        started = Services.now_iso
        execute_attempt(entry, extra, home, capture, job, started)
      rescue UG::Error => e
        record_start_failure(entry, home, started, e.code) if job && !START_FAILURE_IGNORED_IDS.include?(e.id)
        raise
      end

      def lock_tool_writers(entry, argv, locks)
        names = argv.map { |arg| tool_name(arg) }.compact.uniq
        required = entry['requires']
        if required.is_a?(Hash)
          name = required['name']
          raise UG::Error.new(78, 'service-settings', 'invalid required tool', 'run ug-sync') unless UG::Tools.valid_name?(name)
          names << name unless names.include?(name)
        end
        return argv if names.empty?
        names.each do |name|
          dir = File.open(File.join(@root, 'tools', name), File::RDONLY | File::NOFOLLOW)
          locks << dir
          unless dir.stat.directory? && dir.flock(File::LOCK_SH | File::LOCK_NB)
            raise UG::Error.new(75, 'service-busy', "recovery is changing #{name}", 'wait for recovery to finish')
          end
        end
        require_relative 'recovery'
        metadata = UG::Recovery.read_metadata(@root).fetch('tools')
        names.each do |name|
          item = metadata[name]
          next unless item && (item['blocked'] || item['pending'] || item['stage'] || item['cleanup_pending'])
          raise UG::Error.new(75, 'service-busy', "recovery blocks #{name}", 'finish recovery with ug-recover')
        end
        versions = {}
        names.each do |name|
          expected = entry.dig('tool_versions', name)
          required_version = required && required['name'] == name ? required['version'] : nil
          selected = Services.installed_version(@root, name)
          guard_check!(entry) unless selected
          if (expected && expected != selected) || (required_version && required_version != selected)
            raise UG::Error.new(75, 'service-busy', "tool selection changed for #{name}", 'run ug-sync before starting')
          end
          versions[name] = selected
        end
        argv.map do |arg|
          name = tool_name(arg)
          next arg unless name
          prefix = File.join(@root, 'tools', name, 'current') + '/'
          next arg unless arg.start_with?(prefix)
          raise UG::Error.new(77, 'service-unsafe', 'missing tool selection', 'check the protected tool store') unless versions[name]
          File.join(@root, 'tools', name, versions[name], arg.delete_prefix(prefix))
        end
      rescue SystemCallError
        raise UG::Error.new(77, 'service-unsafe', 'cannot lock the tool directory', 'check the protected tool store')
      end

      def execute_attempt(entry, extra, home, capture, job, started)
        argv = Array(entry['argv'])
        raise UG::Error.new(78, 'service-settings', 'the service command is missing or invalid', 'run ug-sync and try again') if argv.empty? || !argv.all? { |a| Services.text?(a) }
        argv += extra
        program = argv[0]
        archived = archived_tool_for(program)
        if archived
          Services.error!(2, 'archived', "the archived tool #{archived} cannot start; reactivate it before starting",
                          'reactivate the tool and try again')
        end
        unless File.file?(program) && File.executable?(program)
          raise UG::Error.new(2, 'service-start', 'the program could not be started',
                              'check the program path and permissions')
        end
        locks = []
        argv = lock_tool_writers(entry, argv, locks)
        state = load_runner_state(entry, home)
        ensure_no_pending!(entry, state)
        state = clear_or_refuse_crash!(entry, home, state)
        decision = Schedule.decision(entry, state, Time.now.utc)
        if decision && decision['run'] == false
          write_runner_state(entry, home, state.merge(decision['updates']).merge('format' => FORMAT, 'name' => entry['name']))
          missed = decision['updates']['missed'].to_i
          unless decision['quiet']
            append_log(home, entry['name'], 'info',
                       "service #{entry['name']} skipped #{missed} missed scheduled runs",
                       state['runs'].is_a?(Integer) ? state['runs'] : 0)
          end
          return { 'runner_exit' => 0, 'child_exit' => 0, 'stdout' => '', 'stderr' => '',
                   'timed_out' => false, 'skipped' => true }
        end
        guard_check!(entry)
        confine = confinement_for(entry, home)
        limit = entry['limit'].is_a?(Integer) ? entry['limit'] : nil
        env = { 'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME' => home, 'LC_ALL' => 'C', 'LANG' => 'C' }
        if entry['env'].is_a?(Hash)
          entry['env'].each do |key, value|
            env[key] = value if key.is_a?(String) && /\A[A-Za-z_][A-Za-z0-9_]*\z/.match?(key) && Services.text?(value)
          end
        end
        env = env.merge(secret_environment(entry))
        if entry['as'] == 'owner' && !env.key?('SSH_AUTH_SOCK')
          sock = Links.agent_socket
          env['SSH_AUTH_SOCK'] = sock if sock
        end
        env = env.merge(confine['env']) if confine
        check_launch_code_search!(entry, argv, env, home)
        pending = record_intent(entry, home, started, decision ? decision['updates'] : nil)
        env['UG_RUN_ACTION'], env['UG_RUN_GENERATION'] = pending['id'], pending['generation'].to_s if pending
        if decision && decision['updates']['missed'].to_i > 0
          append_log(home, entry['name'], 'info',
                     "service #{entry['name']} coalesced #{decision['updates']['missed']} missed scheduled runs",
                     state['runs'].is_a?(Integer) ? state['runs'] + 1 : 1)
        end
        command = confine ? [confine['sandbox'], '-p', confine['profile'], *argv] : argv
        bound = capture ? 1_048_576 : nil
        launched = false
        begin
          status, out, err, timed_out = ChildProcess.run(command, env: env, chdir: home, timeout: limit,
                                                        max_output: bound, stderr: bound, grace: 2,
                                                        stdin: job ? nil : :inherit) do
            launched = true
            record_start(entry, home, started) if entry['when_kind'] == 'always'
          end
        rescue SystemCallError
          raise if launched
          clear_pending(entry, home)
          raise UG::Error.new(2, 'service-start', 'the program could not be started', 'check the program path and permissions')
        end
        signaled = !!status.termsig
        child_exit = timed_out ? 124 : status.exitstatus || (signaled ? 128 + status.termsig : 1)
        out_text = out.force_encoding('UTF-8').scrub!(' ')
        err_text = err.force_encoding('UTF-8').scrub!(' ')
        record_state(entry, home, started, child_exit, timed_out, limit, signaled: signaled)
        { 'runner_exit' => timed_out ? 124 : 0, 'child_exit' => child_exit, 'stdout' => out_text,
          'stderr' => err_text, 'timed_out' => timed_out }
      ensure
        locks&.each(&:close)
      end

      START_FAILURE_IGNORED_IDS = %w[
        service-busy effect-uncertain crash-loop service-backoff service-state service-unsafe service-refused
      ].freeze
      RECONCILE_ACTION = 'reconcile receiver evidence before retrying'.freeze

      def with_service_lock(entry, home)
        name = entry['name']
        sdir = File.join(home, STATE_DIR)
        FileUtils.mkdir_p(sdir, mode: 0o700)
        path = File.join(sdir, "#{name}.lock")
        Services.with_lock(path, 'service-busy', "service #{name} is busy: already running",
                           'wait for the running service to finish and try again') { yield }
      end

      def load_runner_state(entry, home)
        name = entry['name']
        status, doc = Services.read_state(File.join(home, STATE_DIR, "#{name}.json"), 65_536)
        return {} if status == :missing
        if %i[not_plain unsafe].include?(status)
          raise UG::Error.new(77, 'service-state', 'the service state file is not safe', 'check the service state folder')
        end
        return doc if status == :ok && doc.is_a?(Hash) && (doc['name'].nil? || doc['name'] == name) &&
                      (doc['format'].nil? || doc['format'] == FORMAT)
        raise UG::Error.new(77, 'service-state', 'the service state file is unreadable', 'check the service state folder')
      end

      def write_runner_state(entry, home, state)
        sdir = File.join(home, STATE_DIR)
        FileUtils.mkdir_p(sdir, mode: 0o700)
        path = File.join(sdir, "#{entry['name']}.json")
        st = Files.lstat(path)
        if st && (st.symlink? || !st.file? || st.uid != Process.uid || (st.mode & 0o022) != 0)
          raise UG::Error.new(77, 'service-state', 'the service state file is not safe', 'check the service state folder')
        end
        Files.write(path, JSON.generate(state) + "\n", 0o600)
        true
      rescue UG::Error
        raise
      rescue StandardError
        raise UG::Error.new(1, 'service-state', 'the service state could not be written', 'check the service state folder')
      end

      def ensure_no_pending!(_entry, state)
        return unless state.is_a?(Hash) && state.key?('pending')
        raise UG::Error.new(76, 'effect-uncertain', 'effect uncertain', RECONCILE_ACTION)
      end

      def definition_digest(entry)
        value = entry['definition_digest']
        return value if value.is_a?(String) && DIGEST_RE.match?(value)
        fields = %w[name as when_kind interval calendar argv paths limit allowed_args requires route
                    upstream env secret_env missed].sort
        job = entry['when_kind'] == 'always' ? entry['job_digest'] : nil
        Services.definition_payload(entry, fields, job)
      end

      def clear_or_refuse_crash!(entry, home, state)
        return state unless entry['when_kind'] == 'always'
        cleared = Schedule.crash_guard(entry, state, definition_digest(entry))
        write_runner_state(entry, home, cleared) unless cleared.equal?(state)
        cleared
      end

      def runner_state(entry, prev, started)
        base = {
          'format' => FORMAT, 'name' => entry['name'], 'commit' => entry['commit'], 'last_start' => started,
          'limit' => entry['limit'], 'runs' => prev['runs'].is_a?(Integer) ? prev['runs'] : 0,
          'failures' => prev['failures'].is_a?(Integer) ? prev['failures'] : 0
        }
        prev.merge(base)
      end

      def record_intent(entry, home, started, schedule_updates = nil)
        name = entry['name']
        prev = load_runner_state(entry, home)
        attempts = prev['attempts'].is_a?(Integer) ? prev['attempts'] + 1 : 1
        state = runner_state(entry, prev, started)
        state['last_end'] = prev['last_end'] if prev['last_end'].is_a?(String)
        state['last_exit'] = prev['last_exit'] if prev['last_exit'].is_a?(Integer)
        state['timeout'] = prev['timeout'] == true
        state['start_failed'] = false
        state['attempts'] = attempts
        state['definition'] = definition_digest(entry)
        pending = nil
        if entry['when_kind'] == 'always'
          state.delete('pending')
        else
          id = SecureRandom.hex(16)
          generation = prev['generation'].is_a?(Integer) ? prev['generation'] + 1 : 1
          state['generation'] = generation
          state['pending'] = {
            'state' => 'uncertain', 'id' => id, 'attempt' => attempts, 'generation' => generation,
            'started' => started, 'effect' => "service #{name} started work", 'next' => RECONCILE_ACTION
          }
          pending = { 'id' => id, 'generation' => generation }
        end
        schedule_updates.each { |key, value| state[key] = value } if schedule_updates.is_a?(Hash)
        write_runner_state(entry, home, state)
        pending
      end

      def clear_pending(entry, home)
        state = load_runner_state(entry, home)
        return unless state.key?('pending')
        state = state.dup
        state.delete('pending')
        write_runner_state(entry, home, state)
      rescue StandardError
        nil
      end

      def read_receipt(entry, pending)
        name = entry['name']
        account = @manifest.is_a?(Hash) && @manifest['account'].is_a?(Hash) ? @manifest['account'] : {}
        owner_name = account['owner'].to_s
        owner = begin
          owner_name.empty? ? nil : Etc.getpwnam(owner_name).uid
        rescue StandardError
          nil
        end
        unsafe = ->(text, action) { Services.error!(77, 'service-unsafe', text, action) }
        unsafe.call('the receipt owner account is unknown', 'check the account settings') unless owner
        agent = entry['as'] != 'owner'
        root_path = File.expand_path(@root)
        unless Paths.dir_problem(root_path, Files.lstat(root_path), uids: [0, owner], mask: 0o022).nil?
          unsafe.call('the protected root is not trusted for receipts', 'fix the protected folder ownership and modes')
        end
        uncertain = -> { Services.error!(76, 'effect-uncertain', 'effect uncertain', RECONCILE_ACTION) }
        cur = root_path
        parts = agent ? %w[config receipts] : %w[owner receipts]
        parts.each do |part|
          cur = File.join(cur, part)
          st = Files.lstat(cur)
          uncertain.call unless st
          unless Paths.dir_problem(cur, st, uids: [0, owner], mask: 0o022).nil?
            unsafe.call('the receipt folder is not trusted', 'fix the receipt folder ownership and modes')
          end
          unsafe.call('the owner receipt folder is not owner-only', 'restrict the receipt folder to the owner') if !agent && (st.mode & 0o077) != 0
        end
        path = File.join(cur, "#{name}.receipt.json")
        status, raw, = Services.read_protected(path, 4096, uids: [0, owner], owner_only: !agent, hardlink: true)
        if status == :owner_only
          unsafe.call('the owner receipt is not owner-only', 'restrict the receipt file to the owner')
        elsif status == :changed
          unsafe.call('the receipt changed while reading', 'write one plain receipt file owned by the account owner')
        elsif %i[not_plain hardlink owner mode large].include?(status)
          unsafe.call('the receipt is not a trusted plain owner file', 'write one plain receipt file owned by the account owner')
        elsif status != :ok
          uncertain.call
        end
        real = File.realpath(path) rescue nil
        real_root = File.realpath(root_path) rescue nil
        uncertain.call unless real && real_root
        unsafe.call('the receipt is outside the protected root', 'place the receipt in its fixed trusted folder') unless real.start_with?(real_root + '/')
        doc = begin
          Files.strict_json(raw)
        rescue JSON::ParserError, EncodingError
          uncertain.call
        end
        unless doc.is_a?(Hash) && doc.keys.sort == %w[format service action generation outcome].sort &&
               doc['format'] == FORMAT && doc['service'] == name && doc['action'] == pending['id'] &&
               doc['generation'] == pending['generation'] && %w[confirmed absent].include?(doc['outcome'])
          uncertain.call
        end
        doc['outcome']
      end

      def reconcile(entry, home)
        name = entry['name']
        state = load_runner_state(entry, home)
        pending = state['pending']
        unless pending.is_a?(Hash) && pending['id'].is_a?(String) && !pending['id'].empty? && pending['generation'].is_a?(Integer)
          raise UG::Error.new(2, 'service-refused', "service #{name} has no uncertain effect to reconcile", 'nothing to reconcile')
        end
        outcome = read_receipt(entry, pending)
        state = state.dup
        state.delete('pending')
        state['last_reconcile'] = outcome
        if outcome == 'confirmed'
          state.merge!('last_end' => Services.now_iso, 'last_exit' => 0, 'timeout' => false,
                       'start_failed' => false, 'failures' => 0)
          unless %w[timeout signal].include?(pending['reason'])
            state['runs'] = state['runs'].is_a?(Integer) ? state['runs'] + 1 : 1
          end
          write_runner_state(entry, home, state)
          append_log(home, name, 'info', "service #{name} confirmed the pending effect after restart", state['runs'])
        else
          write_runner_state(entry, home, state)
          append_log(home, name, 'warning',
                     "service #{name} proved the pending effect absent; retry allowed",
                     state['runs'].is_a?(Integer) ? state['runs'] : 0)
        end
        { 'format' => FORMAT, 'service' => name, 'state' => outcome,
          'runs' => (state['runs'].is_a?(Integer) ? state['runs'] : 0) }
      end

      def record_start_failure(entry, home, started, code)
        state = load_runner_state(entry, home)
        return if state.key?('pending')
        record_state(entry, home, started, code, false, entry['limit'], start_failed: true)
      rescue StandardError
        nil
      end

      def record_start(entry, home, _started)
        state = load_runner_state(entry, home).merge('start_pid' => Process.pid)
        write_runner_state(entry, home, state)
        true
      rescue StandardError
        false
      end

      def record_state(entry, home, started, code, timed_out, limit, start_failed: false, signaled: false)
        name = entry['name']
        prev = load_runner_state(entry, home)
        return true if start_failed && prev.key?('pending')
        runs = prev['runs'].is_a?(Integer) ? prev['runs'] + 1 : 1
        failures = code == 0 ? 0 : (prev['failures'].is_a?(Integer) ? prev['failures'] + 1 : 1)
        now = Time.now.utc
        state = runner_state(entry, prev, started)
        state.merge!('timeout' => timed_out, 'limit' => limit, 'runs' => runs, 'failures' => failures,
                     'start_failed' => start_failed, 'definition' => definition_digest(entry))
        uncertain = entry['when_kind'] != 'always' && !start_failed && (timed_out || signaled)
        if uncertain
          pending = prev['pending'].is_a?(Hash) ? prev['pending'].dup : nil
          if pending
            pending['reason'] = timed_out ? 'timeout' : 'signal'
            pending['exit'] = code
            pending['next'] = RECONCILE_ACTION
            state['pending'] = pending
          end
          write_runner_state(entry, home, state)
          append_log(home, name, timed_out ? 'warning' : 'error',
                     timed_out ? "service #{name} timed out" : "service #{name} exited #{code}", runs)
          return true
        end
        state['last_end'] = Services.now_iso
        state['last_exit'] = code
        state.delete('pending')
        Schedule.crash_update(state, prev, code, started, now) if entry['when_kind'] == 'always' && !start_failed
        write_runner_state(entry, home, state)
        text = if start_failed
                 "service #{name} did not start (exit #{code})"
               elsif timed_out
                 "service #{name} timed out"
               elsif code == 0
                 "service #{name} exited 0"
               else
                 "service #{name} exited #{code}"
               end
        append_log(home, name, code == 0 ? 'info' : (timed_out ? 'warning' : 'error'), text, runs)
        true
      rescue StandardError
        nil
      end
    end
  end
end
