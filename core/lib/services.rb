require 'fileutils'
require 'json'
require 'digest'
require 'etc'
require 'time'
require 'date'
require 'tmpdir'
require 'timeout'
require 'yaml'
require 'shellwords'
require 'securerandom'
require_relative 'sync'
require_relative 'links'
require_relative 'tools'

module UG
  module Services
    FORMAT = 1
    NAME_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze
    VERSION_RE = /\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/.freeze
    CONTROL_RE = /[\x00-\x1f\x7f]/.freeze
    PRINTABLE_RE = /\A[^\x00-\x1f\x7f]+\z/.freeze
    FIELDS = %w[name run as when requires_tool route upstream allowed_args limit env missed].freeze
    LABEL_PREFIX = 'underground.svc.'.freeze
    LOG_PATH = '.local/state/underground/log.jsonl'.freeze
    STATE_DIR = '.local/state/underground/services'.freeze
    MAX_LIMIT = 7 * 24 * 60 * 60
    DEFAULT_LIMIT = 30 * 60
    MAX_LIST = 200
    COMMIT_RE = /\A(?:[0-9a-f]{40}(?:[0-9a-f]{24})?|local-[0-9a-f]{64})\z/.freeze

    # Only pass public facts and fixed messages, never the command's raw response.
    def self.public_result(program, facts, message)
      {
        'format' => FORMAT, 'program' => program, 'state' => message ? 'attention' : 'ok',
        'facts' => facts.map { |name, text| { 'name' => name, 'text' => text } },
        'messages' => message ? [message] : []
      }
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

    def self.read_owner_json!(path, max, label)
      st = File.lstat(path)
      owner_unsafe!(label, "#{label} is not a plain file") unless st.file?
      owner_unsafe!(label, "#{label} is not readable") if (st.mode & 0o444) == 0
      raw = File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(max + 1) }
      owner_unsafe!(label, "#{label} is too large") if raw && raw.bytesize > max
      JSON.parse(raw.to_s)
    rescue Errno::ENOENT
      return :missing unless st
      owner_unsafe!(label, "#{label} disappeared while reading")
    rescue SystemCallError, IOError
      owner_unsafe!(label, "#{label} could not be read")
    rescue JSON::ParserError
      owner_unsafe!(label, "#{label} is not valid JSON")
    end

    def self.lstat(path)
      File.lstat(path)
    rescue Errno::ENOENT, Errno::ENOTDIR
      nil
    end

    def self.fold(value)
      value.downcase.unicode_normalize(:nfc)
    end

    def self.relative_name?(value)
      return false unless value.is_a?(String) && !value.empty? && PRINTABLE_RE =~ value
      return false if value.start_with?('/') || value.end_with?('/')
      return false if value.start_with?(' ') || value.end_with?(' ')
      parts = value.split('/', -1)
      return false if parts.any? { |p| p.empty? || p == '.' || p == '..' }
      parts.none? { |p| f = fold(p); f == '.git' || f.start_with?('.ug-') }
    end

    def self.under_any?(rel, names)
      folded = fold(rel)
      names.any? do |name|
        other = fold(name)
        folded == other || folded.start_with?(other + '/')
      end
    end

    def self.pick_tools(source)
      path = File.join(source, 'tools.yml')
      return {} unless lstat(path)
      doc = UG.yaml(path)
      return {} unless doc.is_a?(Hash) && doc['tools'].is_a?(Array)
      out = {}
      doc['tools'].each do |entry|
        next unless entry.is_a?(Hash) && entry['name'].is_a?(String) && entry['version'].is_a?(String)
        out[entry['name']] = entry['version']
      end
      out
    rescue UG::Error
      {}
    end

    def self.parse_services(source, tools = nil, owner_only = nil)
      path = File.join(source, 'services.yml')
      return [] unless lstat(path)
      st = lstat(path)
      unsafe!('services.yml is not a plain file') unless st.file? && !st.symlink?
      doc = UG.yaml(path)
      doc = {} if doc.nil?
      invalid!('services.yml must hold a map') unless doc.is_a?(Hash)
      doc.each_key do |key|
        unless %w[format services].include?(key)
          invalid!("services.yml: unknown field #{safe_field(key)}")
        end
      end
      if doc.key?('format') && doc['format'] != 1
        invalid!('services.yml: format must be 1')
      end
      list = doc.key?('services') ? doc['services'] : []
      invalid!('services.yml: services must be a list') unless list.is_a?(Array)
      invalid!('services.yml: too many services') if list.length > MAX_LIST
      tools = pick_tools(source) if tools.nil?
      tools = {} unless tools.is_a?(Hash)
      owner_only = read_places_owner_only(source) if owner_only.nil?
      names = {}
      routes = {}
      out = []
      list.each_with_index do |raw, index|
        where = "services.yml item #{index + 1}"
        invalid!("#{where} must be a map") unless raw.is_a?(Hash)
        raw.each_key do |key|
          unless FIELDS.include?(key) && key.is_a?(String)
            invalid!("#{where}: unknown field #{safe_field(key)}")
          end
        end
        name = raw['name']
        unless name.is_a?(String) && NAME_RE =~ name
          invalid!("#{where}: name must be lowercase letters, digits, dot, dash or underscore")
        end
        folded = fold(name)
        invalid!("#{where}: name #{name} repeats") if names.key?(folded)
        names[folded] = true
        as = raw.key?('as') ? raw['as'] : 'agent'
        invalid!("#{where}: as must be agent or owner") unless %w[agent owner].include?(as)
        run = raw['run']
        unless run.is_a?(Array) && run.length.between?(1, 101)
          invalid!("#{where}: run must be a list of the program and its arguments")
        end
        run.each do |token|
          unless token.is_a?(String) && PRINTABLE_RE =~ token && token.length <= 500
            invalid!("#{where}: run tokens must be short text without control characters")
          end
        end
        check_run!(run, as, owner_only, source, where)
        when_raw = raw['when']
        schedule = parse_when(when_raw, where)
        missed = nil
        if raw.key?('missed')
          unless %w[every at].include?(schedule['kind'])
            invalid!("#{where}: missed needs when every or at")
          end
          missed = raw['missed']
          unless %w[skip coalesce].include?(missed)
            invalid!("#{where}: missed must be skip or coalesce")
          end
        end
        missed = 'skip' if missed.nil? && %w[every at].include?(schedule['kind'])
        requires = nil
        if raw.key?('requires_tool')
          requires = parse_requires(raw['requires_tool'], tools, where)
        end
        route = nil
        upstream = nil
        if raw.key?('route')
          route = raw['route']
          unless route.is_a?(String) && valid_route?(route)
            invalid!("#{where}: route must be a plain subpath such as /example")
          end
          froute = fold(route)
          invalid!("#{where}: route #{route} repeats") if routes.key?(froute)
          routes[froute] = true
          invalid!("#{where}: route needs upstream") unless raw.key?('upstream')
          upstream = parse_upstream(raw['upstream'], where)
        elsif raw.key?('upstream')
          invalid!("#{where}: upstream needs route")
        end
        allowed = []
        if raw.key?('allowed_args')
          invalid!("#{where}: allowed_args needs when: on call") unless schedule['kind'] == 'on_call'
          list_args = raw['allowed_args']
          unless list_args.is_a?(Array) && list_args.length <= 50
            invalid!("#{where}: allowed_args must be a list of words or regular expressions")
          end
          list_args.each do |pat|
            unless pat.is_a?(String) && PRINTABLE_RE =~ pat && pat.length.between?(1, 200)
              invalid!("#{where}: allowed_args entries must be text without control characters")
            end
            begin
              Regexp.new(pat)
            rescue RegexpError
              invalid!("#{where}: allowed_args holds an invalid regular expression")
            end
            allowed << pat
          end
        end
        limit = parse_limit(raw.key?('limit') ? raw['limit'] : (schedule['kind'] == 'always' ? 'none' : '30m'), where)
        env = nil
        if raw.key?('env')
          env_raw = raw['env']
          unless env_raw.is_a?(Hash) && env_raw.length <= 100
            invalid!("#{where}: env must be a map of at most 100 environment variables")
          end
          env = {}
          env_raw.each do |key, value|
            unless key.is_a?(String) && /\A[A-Za-z_][A-Za-z0-9_]*\z/.match?(key) &&
                   value.is_a?(String) && PRINTABLE_RE =~ value && value.length <= 500
              invalid!("#{where}: env entries must be short text without control characters")
            end
            env[key] = value
          end
        end
        entry = {
          'name' => name,
          'run' => run,
          'as' => as,
          'when' => when_raw,
          'when_kind' => schedule['kind'],
          'interval' => schedule['interval'],
          'calendar' => schedule['calendar'],
          'requires' => requires,
          'route' => route,
          'upstream' => upstream,
          'allowed_args' => allowed,
          'limit' => limit
        }
        entry['missed'] = missed if missed
        entry['env'] = env if env
        out << entry
      end
      out
    end

    def self.read_places_owner_only(source)
      path = File.join(source, 'places.yml')
      return [] unless lstat(path)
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

    def self.parse_when(value, where)
      unless value.is_a?(String) && PRINTABLE_RE =~ value
        invalid!("#{where}: when must be always, every <N>s, at HH:MM or on call")
      end
      return { 'kind' => 'always', 'interval' => nil, 'calendar' => nil } if value == 'always'
      return { 'kind' => 'on_call', 'interval' => nil, 'calendar' => nil } if value == 'on call'
      if (m = /\Aevery ([1-9][0-9]{0,5})s\z/.match(value))
        n = m[1].to_i
        invalid!("#{where}: every must be between 1 and 86400 seconds") unless n.between?(1, 86_400)
        return { 'kind' => 'every', 'interval' => n, 'calendar' => nil }
      end
      if (m = /\Aat ([01][0-9]|2[0-3]):([0-5][0-9])\z/.match(value))
        return { 'kind' => 'at', 'interval' => nil, 'calendar' => [m[1].to_i, m[2].to_i] }
      end
      invalid!("#{where}: when must be always, every <N>s, at HH:MM or on call")
    end

    def self.parse_limit(value, where)
      invalid!("#{where}: limit must be none or a time such as 30m") unless value.is_a?(String)
      return nil if value == 'none'
      match = /\A([1-9][0-9]{0,5})([smh])\z/.match(value)
      invalid!("#{where}: limit must be none or a time such as 30m") unless match
      seconds = match[1].to_i * { 's' => 1, 'm' => 60, 'h' => 3600 }[match[2]]
      invalid!("#{where}: limit is too large") if seconds > MAX_LIMIT
      seconds
    end

    def self.parse_requires(value, tools, where)
      unless value.is_a?(String) && PRINTABLE_RE =~ value
        invalid!("#{where}: requires_tool must be given as text")
      end
      match = /\A([a-z0-9][a-z0-9._-]{0,63})(?:@([A-Za-z0-9][A-Za-z0-9._+-]{0,63}))?\z/.match(value)
      invalid!("#{where}: requires_tool must be name or name@version") unless match
      name = match[1]
      version = match[2]
      if version.nil?
        unless tools.key?(name)
          invalid!("#{where}: requires_tool without a version needs a tools.yml entry")
        end
        version = tools[name]
      elsif version == 'latest' || version == 'current' || !VERSION_RE.match?(version)
        invalid!("#{where}: requires_tool version is not exact")
      end
      { 'name' => name, 'version' => version }
    end

    def self.valid_route?(route)
      return false if route.empty? || route.length > 200 || !route.start_with?('/')
      return false if route.end_with?('/') || route.include?('//')
      return false unless /\A\/[A-Za-z0-9._-]+(?:\/[A-Za-z0-9._-]+)*\z/.match?(route)
      route.split('/').drop(1).none? { |part| part == '.' || part == '..' }
    end

    def self.parse_upstream(value, where)
      port = nil
      if value.is_a?(Integer)
        port = value
      elsif value.is_a?(String) && PRINTABLE_RE =~ value
        if (m = /\A(?:127\.0\.0\.1|localhost):([1-9][0-9]{0,4})\z/.match(value))
          port = m[1].to_i
        elsif /\A[1-9][0-9]{0,4}\z/.match?(value)
          port = value.to_i
        elsif value.start_with?('unix:')
          path = value[5..-1]
          unless path.start_with?('/') && path.length > 1 && path.length <= 300 &&
                 PRINTABLE_RE =~ path && !path.include?(' ') && !path.include?(':')
            invalid!("#{where}: upstream must be a local port or a unix:/absolute/path")
          end
          path.split('/').each do |part|
            invalid!("#{where}: upstream unix path has a . or .. part") if part == '.' || part == '..'
          end
          return "unix:#{path}"
        end
      end
      invalid!("#{where}: upstream must be a local port or a unix:/absolute/path") if port.nil?
      invalid!("#{where}: upstream port must be between 1 and 65535") unless port.between?(1, 65_535)
      "http://127.0.0.1:#{port}"
    end

    def self.valid_upstream?(value)
      return false unless value.is_a?(String) && PRINTABLE_RE =~ value && value.length <= 310
      if (m = /\Ahttp:\/\/127\.0\.0\.1:([1-9][0-9]{0,4})\z/.match(value))
        return m[1].to_i.between?(1, 65_535)
      end
      path = value[5..-1].to_s
      value.start_with?('unix:') && path.start_with?('/') && path.length.between?(2, 300) &&
        !path.include?(' ') && !path.include?(':') && path.split('/').none? { |part| part == '.' || part == '..' }
    end

    def self.token_kind(token, where)
      if token.start_with?('store:')
        rel = token[6..-1]
        invalid!("#{where}: store: needs a plain relative path") unless relative_name?(rel)
        [:store, rel]
      elsif token.start_with?('tool:')
        rest = token[5..-1]
        parts = rest.split('/', 2)
        invalid!("#{where}: tool: needs <name>/<plain path>") unless parts.length == 2 && NAME_RE =~ parts[0] && relative_name?(parts[1])
        [:tool, parts[0], parts[1]]
      elsif token.start_with?('source:')
        rel = token[7..-1]
        invalid!("#{where}: source: needs a plain relative path") unless relative_name?(rel)
        [:source, rel]
      else
        [:literal, token]
      end
    end

    def self.check_run!(run, as, owner_only, source, where)
      first = token_kind(run[0], where)
      invalid!("#{where}: run must start with store:, tool: or source:") if first[0] == :literal
      if first[0] == :source
        check_source_token!(first[1], as, owner_only, source, where)
      end
      run.each_with_index do |token, index|
        next if index == 0
        if token.start_with?('store:', 'tool:', 'source:')
          kind = token_kind(token, where)
          check_source_token!(kind[1], as, owner_only, source, where) if kind[0] == :source
        end
      end
      has_store_config = false
      run.each_with_index do |token, index|
        next unless token == '--config'
        nxt = run[index + 1]
        invalid!("#{where}: --config must name a store file") if nxt.nil?
        if nxt.start_with?('store:')
          rel = nxt[6..-1]
          invalid!("#{where}: --config must name a store file") unless relative_name?(rel)
          has_store_config = true
        elsif nxt.start_with?('source:')
          rel = nxt[7..-1]
          invalid!("#{where}: --config must name a store file") unless as == 'owner' && owner_only.is_a?(Array) && owner_only.any? { |n| fold(rel) == fold(n) || fold(rel).start_with?(fold(n) + '/') }
        else
          invalid!("#{where}: --config must name a store file")
        end
      end
      if first[0] == :tool && !has_store_config
        invalid!("#{where}: a tool run needs --config with a store file")
      end
    end

    def self.check_source_token!(rel, as, owner_only, source, where)
      invalid!("#{where}: source: is only for as: owner") unless as == 'owner'
      unless owner_only.is_a?(Array) && under_any?(rel, owner_only)
        invalid!("#{where}: source:#{rel} is not inside an owner_only item")
      end
      return if source.nil? || !source.is_a?(String)
      path = File.join(source, rel)
      st = lstat(path)
      invalid!("#{where}: source:#{rel} is missing in the commit") unless st
      unsafe!("#{where}: source:#{rel} is a link or special file") if st.symlink? || !(st.file? || st.directory?)
    end

    def self.resolve_token(token, root, store, data, commit)
      kind = token_kind(token, 'run')
      case kind[0]
      when :store then File.join(store, commit, kind[1])
      when :tool then File.join(root, 'tools', kind[1], 'current', kind[2])
      when :source then File.join(data, 'commits', commit, kind[1])
      else token
      end
    end

    def self.resolve_argv(run, root, store, data, commit)
      run.map { |token| resolve_token(token, root, store, data, commit) }
    end

    def self.plist_args(name, root)
      ['/usr/bin/ruby', File.join(root, 'bin', 'ug-run'), '--job', name, '--root', root]
    end

    def self.xml_escape(text)
      text.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;').gsub("'", '&apos;')
    end

    def self.service_definition_digest(entry, job_digest = nil)
      return nil unless entry.is_a?(Hash)
      fields = %w[name run as when when_kind interval calendar requires route upstream allowed_args limit env missed]
      data = fields.map { |key| [key, entry[key]] }.reject { |_key, value| value.nil? }
      payload = if job_digest.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(job_digest)
                  { 'definition' => data, 'job' => job_digest }
                else
                  data
                end
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    def self.job_digest(spec, root = nil)
      tools = {}
      if root.is_a?(String) && spec['argv'].is_a?(Array)
        base = File.join(root, 'tools') + '/'
        spec['argv'].each do |arg|
          next unless arg.is_a?(String) && arg.start_with?(base)
          rest = arg[base.length..-1]
          name, tail = rest.split('/', 2)
          next unless name && tail && (tail == 'current' || tail.start_with?('current/'))
          version = installed_version(root, name)
          tools[name] = version if version
        end
      end
      requires = if spec['requires'].is_a?(Hash)
                   [spec['requires']['name'], spec['requires']['version']]
                 end
      data = {
        'name' => spec['name'], 'as' => spec['as'], 'commit' => spec['commit'],
        'argv' => spec['argv'], 'paths' => spec['paths'], 'limit' => spec['limit'],
        'allowed_args' => spec['allowed_args'], 'requires' => requires, 'log' => spec['log'],
        'tools' => tools.keys.sort.map { |name| [name, tools[name]] }
      }
      data['env'] = spec['env'] if spec['env'].is_a?(Hash) && !spec['env'].empty?
      Digest::SHA256.hexdigest(JSON.generate(data))
    end

    def self.render_plist(spec, root, home)
      label = "#{LABEL_PREFIX}#{spec['name']}"
      args = plist_args(spec['name'], root)
      log = spec['log'] || File.join(home, STATE_DIR, "#{spec['name']}.log")
      line = []
      line << '<?xml version="1.0" encoding="UTF-8"?>'
      line << '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
      line << '<plist version="1.0">'
      line << '<dict>'
      line << '  <key>Label</key>'
      line << "  <string>#{xml_escape(label)}</string>"
      line << '  <key>LimitLoadToSessionType</key>'
      line << '  <string>Background</string>'
      line << '  <key>ProgramArguments</key>'
      line << '  <array>'
      args.each { |arg| line << "    <string>#{xml_escape(arg)}</string>" }
      line << '  </array>'
      line << '  <key>WorkingDirectory</key>'
      line << "  <string>#{xml_escape(home)}</string>"
      kind = spec['when_kind'] || spec['kind']
      if kind == 'always'
        digest = spec['job_digest']
        digest = job_digest(spec, root) unless digest.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(digest)
        line << '  <key>RunAtLoad</key>'
        line << '  <true/>'
        line << '  <key>KeepAlive</key>'
        line << '  <true/>'
        line << '  <key>ThrottleInterval</key>'
        line << '  <integer>10</integer>'
        line << "  <!-- underground job digest: #{digest} -->"
      elsif kind == 'every'
        line << '  <key>RunAtLoad</key>'
        line << '  <true/>'
        line << '  <key>StartInterval</key>'
        line << "  <integer>#{spec['interval'].to_i}</integer>"
      elsif kind == 'at'
        cal = spec['calendar'] || [0, 0]
        line << '  <key>RunAtLoad</key>'
        line << '  <true/>'
        line << '  <key>StartCalendarInterval</key>'
        line << '  <dict>'
        line << '    <key>Hour</key>'
        line << "    <integer>#{cal[0].to_i}</integer>"
        line << '    <key>Minute</key>'
        line << "    <integer>#{cal[1].to_i}</integer>"
        line << '  </dict>'
      else
        line << '  <key>RunAtLoad</key>'
        line << '  <false/>'
      end
      line << '  <key>StandardOutPath</key>'
      line << "  <string>#{xml_escape(log)}</string>"
      line << '  <key>StandardErrorPath</key>'
      line << "  <string>#{xml_escape(log)}</string>"
      line << '  <key>EnvironmentVariables</key>'
      line << '  <dict>'
      line << '    <key>HOME</key>'
      line << "    <string>#{xml_escape(home)}</string>"
      line << '    <key>PATH</key>'
      line << '    <string>/usr/bin:/bin:/usr/sbin:/sbin</string>'
      line << '  </dict>'
      line << '</dict>'
      line << '</plist>'
      line.join("\n") + "\n"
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
      st = lstat(path)
      return false unless st && st.file? && !st.symlink? && st.size <= 65_536 &&
                         st.uid == Process.uid && (st.mode & 0o022) == 0
      raw = File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.read(65_537) }
      return false unless raw && raw.bytesize <= 65_536
      doc = JSON.parse(raw)
      return false unless doc.is_a?(Hash) && (doc['name'].nil? || doc['name'] == name)
      changed = false
      %w[crash_loop unready cause restart_after rapid_exits failures
         schedule next_run missed missed_total missed_policy].each do |key|
        changed = true if doc.key?(key)
        doc.delete(key)
      end
      atomic_write(path, JSON.generate(doc) + "\n", 0o600) if changed
      changed
    rescue StandardError
      false
    end

    def self.atomic_write(path, bytes, mode)
      dir = File.dirname(path)
      tmp = File.join(dir, ".ug-svc-#{Process.pid}-#{rand(1_000_000)}")
      begin
        File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, mode) do |f|
          f.binmode
          f.write(bytes)
          f.flush
          f.fsync
        end
        File.chmod(mode, tmp)
        File.rename(tmp, path)
        tmp = nil
      ensure
        File.unlink(tmp) if tmp && lstat(tmp)
      end
    end

    def self.read_json(path, max = 1_048_576)
      st = lstat(path)
      return nil unless st && st.file? && !st.symlink? && st.size <= max
      raw = File.open(path, 'rb') { |f| f.read(max + 1) }
      return nil unless raw && raw.bytesize <= max
      JSON.parse(raw)
    rescue StandardError
      nil
    end

    def self.observe_intent(saved, home, name)
      return saved unless saved.is_a?(Hash) && saved['pending'].is_a?(Hash)
      path = File.join(home, STATE_DIR, "#{name}.lock")
      return saved unless lstat(path)&.file?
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
      File.open(path, File::WRONLY | File::CREAT | File::APPEND, 0o600) do |f|
        f.write(JSON.generate(entry) + "\n")
      end
      true
    rescue StandardError
      false
    end

    def self.installed_version(root, name)
      return nil unless root.is_a?(String) && root.start_with?('/') && name.is_a?(String) && NAME_RE =~ name
      root_st = lstat(root)
      return nil unless root_st && root_st.directory? && !root_st.symlink? &&
                        (root_st.uid == 0 || root_st.uid == Process.uid) && (root_st.mode & 0o022) == 0
      tools_path = File.join(root, 'tools')
      tools_st = lstat(tools_path)
      return nil unless tools_st && tools_st.directory? && !tools_st.symlink? &&
                        (tools_st.uid == 0 || tools_st.uid == Process.uid) && (tools_st.mode & 0o022) == 0
      name_path = File.join(tools_path, name)
      name_st = lstat(name_path)
      return nil unless name_st && name_st.directory? && !name_st.symlink? &&
                        (name_st.uid == 0 || name_st.uid == Process.uid) && (name_st.mode & 0o022) == 0
      UG::Tools.check_mixed_layout!(name_path, name, 'tools-unsafe')
      path = File.join(name_path, 'current')
      st = lstat(path)
      return nil unless st && st.symlink?
      target = File.readlink(path)
      return nil unless target == File.basename(target) && VERSION_RE =~ target && !%w[latest current].include?(target)
      dir = File.join(name_path, target)
      dst = lstat(dir)
      return nil unless dst && dst.directory? && !dst.symlink? &&
                        (dst.uid == 0 || dst.uid == Process.uid) && (dst.mode & 0o022) == 0
      target
    rescue UG::Error
      raise
    rescue StandardError
      nil
    end

    def self.find_in_path(name, extra = [])
      ENV['PATH'].to_s.split(':').each do |dir|
        next unless dir.start_with?('/')
        candidate = File.join(dir, name)
        return candidate if File.file?(candidate) && File.executable?(candidate)
      end
      extra.each do |candidate|
        return candidate if File.file?(candidate) && File.executable?(candidate)
      end
      nil
    end

    class Confinement
      SANDBOX = '/usr/bin/sandbox-exec'.freeze

      def self.sandbox_path
        SANDBOX
      end

      def self.check_sandbox!(path = sandbox_path)
        st = Services.lstat(path)
        ok = st && st.file? && !st.symlink? && (st.mode & 0o022) == 0 && File.executable?(path)
        unless ok
          raise UG::Error.new(77, 'service-confinement',
                              'service confinement is not available on this system',
                              'use a supported macOS system or switch the service off')
        end
        path
      end

      def self.quote(value)
        unless value.is_a?(String) && PRINTABLE_RE =~ value
          raise UG::Error.new(77, 'service-confinement',
                              'the service confinement path is invalid',
                              'fix the writable path declaration and run ug-sync')
        end
        '"' + value.gsub(/[\\"]/) { |c| "\\#{c}" } + '"'
      end

      def self.profile(home, roots)
        real_home = begin
          File.realpath(home)
        rescue SystemCallError
          home
        end
        paths = []
        Array(roots).each do |rel|
          [File.join(home, rel), File.join(real_home, rel)].each do |path|
            paths << path unless paths.include?(path)
          end
        end
        lines = ['(version 1)', '(allow default)', '(deny network*)', '(deny file-write*)', '(allow file-write*',
                 '  (literal "/dev/null")']
        paths.each { |path| lines << "  (subpath #{quote(path)})" }
        lines << ')'
        lines.join("\n") + "\n"
      end

      def self.redirect_env(home, layout, tool)
        env = {}
        return env if tool.nil?
        state_root = Array(layout['state']).find do |path|
          path.is_a?(String) && path.start_with?(".local/state/ug-data/#{tool}/")
        end
        cache_root = Array(layout['cache']).find do |path|
          path.is_a?(String) && path.start_with?(".cache/ug-data/#{tool}/")
        end
        if state_root
          env['HOME'] = File.join(home, state_root)
        end
        if cache_root
          env['XDG_CACHE_HOME'] = File.join(home, cache_root)
        end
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
        @owner = account['owner'].to_s
        @agent = account['name'].to_s
        @root = account['folder'].to_s
        @data = data.to_s
        @store = store.to_s
        @proxy_port = @config['proxy_port'].is_a?(Integer) ? @config['proxy_port'] : nil
        UG.validate_proxy_port!(@proxy_port)
      end

      attr_reader :root, :data, :store, :owner, :agent

      def owner_home
        pw = Etc.getpwnam(@owner)
        pw && pw.dir.is_a?(String) ? pw.dir : nil
      rescue StandardError
        nil
      end

      def owner_uid
        pw = Etc.getpwnam(@owner)
        pw && pw.uid.is_a?(Integer) ? pw.uid : nil
      rescue StandardError
        nil
      end

      def agent_home
        pw = Etc.getpwnam(@agent)
        pw && pw.dir.is_a?(String) ? pw.dir : nil
      rescue StandardError
        nil
      end

      def current_commit
        current = File.join(@store, 'current')
        st = Services.lstat(current)
        return nil unless st && st.symlink?
        target = File.readlink(current)
        return nil unless COMMIT_RE =~ target
        dst = Services.lstat(File.join(@store, target))
        return nil unless dst && dst.directory? && !dst.symlink?
        target
      rescue StandardError
        nil
      end

      def state_path
        File.join(@data, 'services.state.json')
      end

      def applied_path
        File.join(@data, 'services.applied.json')
      end

      STATE_FIELDS = %w[format enabled].freeze
      APPLIED_FIELDS = %w[format commit jobs routes].freeze
      ROUTE_FIELDS = %w[name path upstream port].freeze
      JOB_FIELDS = %w[
        name as when_kind when interval calendar argv paths limit missed
        allowed_args requires route upstream log commit enabled held error job_digest tool_versions env
      ].freeze

      def load_state!
        label = 'services.state.json'
        doc = Services.read_owner_json!(state_path, 262_144, label)
        return nil if doc == :missing
        validate_header!(doc, label, STATE_FIELDS)
        names = doc['enabled']
        unless names.is_a?(Array) && names.all? { |n| n.is_a?(String) && NAME_RE.match?(n) } && names.uniq == names
          Services.owner_unsafe!(label, "#{label} needs a list of unique service names")
        end
        doc
      end

      def validate_header!(doc, label, fields)
        return if doc.is_a?(Hash) && doc['format'].eql?(FORMAT) && doc.keys.sort == fields.sort
        Services.owner_unsafe!(label, "#{label} has invalid fields or format")
      end

      def load_applied!
        label = 'services.applied.json'
        doc = Services.read_owner_json!(applied_path, 1_048_576, label)
        return nil if doc == :missing
        validate_header!(doc, label, APPLIED_FIELDS)
        unless doc['commit'].is_a?(String) && Services::COMMIT_RE =~ doc['commit']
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
          Services.owner_unsafe!(label, 'services.applied.json has an invalid route') unless valid_applied_route?(route)
        end
        doc
      end

      def valid_applied_job?(name, spec)
        spec.each do |key, value|
          return false unless key.is_a?(String) && JOB_FIELDS.include?(key)
          ok = case key
               when 'name' then value.is_a?(String) && Services::NAME_RE =~ value && value == name
               when 'as' then value == 'owner' || value == 'agent'
               when 'when_kind' then %w[always every at on_call].include?(value)
               when 'when' then value.is_a?(String) && Services::PRINTABLE_RE =~ value
               when 'interval' then value.nil? || (value.is_a?(Integer) && value.between?(1, 86_400))
               when 'calendar'
                 value.nil? || (value.is_a?(Array) && value.length == 2 &&
                   value[0].is_a?(Integer) && value[0].between?(0, 23) &&
                   value[1].is_a?(Integer) && value[1].between?(0, 59))
               when 'argv'
                 value.is_a?(Array) &&
                   value.all? { |x| x.is_a?(String) && Services::PRINTABLE_RE =~ x }
               when 'paths'
                 value.is_a?(Array) && value.all? { |x| x.is_a?(String) && Services::PRINTABLE_RE =~ x }
               when 'limit' then value.nil? || (value.is_a?(Integer) && value.between?(1, Services::MAX_LIMIT))
               when 'missed' then value.nil? || %w[skip coalesce].include?(value)
               when 'allowed_args'
                 value.is_a?(Array) &&
                   value.all? { |x| x.is_a?(String) && Services::PRINTABLE_RE =~ x && x.length.between?(1, 200) }
               when 'tool_versions'
                 value.is_a?(Hash) && value.all? do |tool, version|
                   UG::Tools.valid_name?(tool) && version.is_a?(String) && VERSION_RE.match?(version) &&
                     !%w[latest current].include?(version.downcase)
                 end
               when 'env'
                 value.is_a?(Hash) && value.length <= 100 && value.all? do |var, text|
                   var.is_a?(String) && /\A[A-Za-z_][A-Za-z0-9_]*\z/.match?(var) &&
                     text.is_a?(String) && PRINTABLE_RE.match?(text) && text.length <= 500
                 end
               when 'requires'
                 value.nil? ||
                   (value.is_a?(Hash) &&
                    value.keys.all? { |k| k.is_a?(String) && %w[name version].include?(k) } &&
                    value['name'].is_a?(String) && Services::NAME_RE =~ value['name'] &&
                    value['version'].is_a?(String) && Services::VERSION_RE =~ value['version'])
               when 'route' then value.nil? || (value.is_a?(String) && Services.valid_route?(value))
               when 'upstream' then value.nil? || (value.is_a?(String) && Services.valid_upstream?(value))
               when 'log' then value.nil? || (value.is_a?(String) && Services::PRINTABLE_RE =~ value)
               when 'commit' then value.is_a?(String) && Services::COMMIT_RE =~ value
               when 'enabled', 'held' then value == true || value == false
               when 'error' then value.nil? || (value.is_a?(String) && Services::PRINTABLE_RE =~ value)
               when 'job_digest'
                 value.nil? || (value.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(value))
               else false
               end
          return false unless ok
        end
        spec['name'] == name && spec['as'] && spec['when_kind'] && spec['commit'] &&
          spec['argv'] && !spec['argv'].empty? && spec['paths'] && spec['enabled'] == true
      end

      def valid_applied_route?(route)
        return false unless route.is_a?(Hash)
        return false unless route.keys.all? { |k| k.is_a?(String) && ROUTE_FIELDS.include?(k) }
        name = route['name']
        path = route['path']
        upstream = route['upstream']
        port = route['port']
        name.is_a?(String) && Services::NAME_RE =~ name &&
          path.is_a?(String) && Services.valid_route?(path) &&
          upstream.is_a?(String) && Services.valid_upstream?(upstream) &&
          port.is_a?(Integer) && port.between?(1, 65_535)
      end

      def enabled_names
        doc = load_state!
        return [] unless doc
        doc['enabled'].sort
      end

      def set_enabled(names)
        clean = names.select { |n| n.is_a?(String) && Services::NAME_RE =~ n }.uniq.sort
        Services.atomic_write(state_path, JSON.generate('format' => FORMAT, 'enabled' => clean) + "\n", 0o600)
      end

      def read_applied
        doc = load_applied!
        return { 'jobs' => {}, 'routes' => [] } unless doc
        { 'jobs' => doc['jobs'], 'routes' => doc['routes'], 'commit' => doc['commit'] }
      end

      def manifest_for(commit)
        path = File.join(@data, 'services', "#{commit}.json")
        doc = Services.read_json(path, 2_097_152)
        unless doc.is_a?(Hash) && doc['format'] == FORMAT && doc['commit'] == commit && doc['services'].is_a?(Array)
          raise UG::Error.new(78, 'services-manifest', 'the services manifest for the current commit is missing', 'run ug-sync again')
        end
        doc
      end

      def apply(commit: nil, check: false, lock: true, &before_routes)
        if lock && !check
          File.open(File.join(@data, 'services.lock'), File::CREAT | File::RDWR | File::NOFOLLOW, 0o600) do |f|
            unless f.flock(File::LOCK_EX | File::LOCK_NB)
              raise UG::Error.new(75, 'services-busy', 'another service update is running', 'try again later')
            end
            return apply_inner(commit: commit, check: check, &before_routes)
          end
        end
        apply_inner(commit: commit, check: check, &before_routes)
      end

      def apply_inner(commit:, check:)
        enabled = enabled_names
        prev_applied = read_applied
        commit = current_commit if commit.nil?
        raise UG::Error.new(78, 'services-manifest', 'no delivered config for services', 'run ug-sync first') if commit.nil?
        manifest = manifest_for(commit)
        entries = manifest['services']
        prev_jobs = prev_applied['jobs']
        # Permission to run in one account does not transfer to another.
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
        if !check && !entries.empty? && (owner_home.nil? || agent_home.nil?)
          raise UG::Error.new(78, 'services-settings', 'the account homes cannot be read', 'check the account settings')
        end
        desired = {}
        held = []
        problems = []
        facts = []
        states = {}
        error_names = {}
        routes = []
        entries.each do |entry|
          name = entry['name']
          next unless name.is_a?(String) && Services::NAME_RE =~ name
          enabled_now = enabled.include?(name)
          unless enabled_now
            facts << { 'name' => "service #{name}", 'text' => 'off' }
            states[name] = { 'state' => 'off' }
            next
          end
          if entry['requires'].is_a?(Hash) &&
             Services.installed_version(@root, entry['requires']['name'].to_s) != entry['requires']['version']
            held << name
            prev = prev_jobs[name]
            if prev.is_a?(Hash)
              kept = prev.dup
              kept['held'] = true
              kept['enabled'] = true
              desired[name] = kept
              facts << { 'name' => "service #{name}", 'text' => "held: needs #{entry['requires']['name']}@#{entry['requires']['version']}" }
            else
              facts << { 'name' => "service #{name}", 'text' => "held: needs #{entry['requires']['name']}@#{entry['requires']['version']}" }
            end
            states[name] = { 'state' => 'held' }
            next
          end
          spec = build_spec(entry, commit, owner_home, agent_home)
          if spec['error']
            prev = prev_jobs[name]
            if prev.is_a?(Hash)
              kept = prev.dup
              kept['enabled'] = true
              kept['error'] = spec['error']
              desired[name] = kept
            end
            error_names[name] = true
            problems << service_problem(name, spec['error'])
            facts << { 'name' => "service #{name}", 'text' => "error: #{spec['error']}" }
            states[name] = { 'state' => 'error', 'text' => spec['error'] }
            next
          end
          desired[name] = spec
          facts << { 'name' => "service #{name}", 'text' => service_summary(spec) }
          states[name] = { 'state' => 'on', 'when' => spec['when_kind'] }
        end
        runtime = build_runtime(commit, entries, desired, enabled, manifest, owner_home, agent_home, held)
        route_plan_data = nil
        route_state = nil
        unless check
          route_plan_data = plan_routes(desired, error_names, prev_applied['routes'])
          route_state = initial_route_state(route_plan_data)
          initial_keys = route_plan_data['removed'] + route_plan_data['changed'].select { |k| route_plan_data['previous'].key?(k) }
          withdraw_routes(route_plan_data, initial_keys, route_state)
          unless route_state['failed'].empty?
            abort_routes = route_result(route_plan_data, route_state, {}, route_plan_data['previous'].keys, false)
            unless route_state['withdrawn'].empty?
              abort_commit = prev_applied['commit'].is_a?(String) && Services::COMMIT_RE =~ prev_applied['commit'] ? prev_applied['commit'] : commit
              abort_doc = {
                'format' => FORMAT, 'commit' => abort_commit,
                'jobs' => prev_applied['jobs'], 'routes' => abort_routes
              }
              Services.atomic_write(applied_path, JSON.generate(abort_doc) + "\n", 0o600)
            end
            return {
              'facts' => facts.sort_by { |f| f['name'] }, 'problems' => problems + route_state['problems'],
              'held' => held.uniq.sort, 'states' => states, 'routes' => abort_routes
            }
          end
        end
        if enabled_changed
          set_enabled(kept_enabled) unless check
        end
        unless check
          write_runtime_manifests(runtime, owner_home, agent_home)
          owner_jobs = desired.select { |_n, s| s['as'] == 'owner' && s['when_kind'] != 'on_call' }
          prev_owner = prev_jobs.keys.any? { |n| prev_jobs[n].is_a?(Hash) && prev_jobs[n]['as'] == 'owner' && prev_jobs[n]['when_kind'] != 'on_call' }
          owner_results = {}
          if !owner_jobs.empty? || prev_owner
            owner_results = reconcile_owner(owner_jobs, owner_home)
          end
          agent_jobs = desired.select { |_n, s| s['as'] == 'agent' && s['when_kind'] != 'on_call' }
          prev_agent = prev_jobs.keys.any? { |n| prev_jobs[n].is_a?(Hash) && prev_jobs[n]['as'] == 'agent' && prev_jobs[n]['when_kind'] != 'on_call' }
          agent_results = {}
          if !agent_jobs.empty? || prev_agent
            agent_results = reconcile_agent(agent_jobs, agent_home)
          end
          results = owner_results.merge(agent_results)
          retained = {}
          results.each do |name, res|
            next unless res.is_a?(Hash) && res['state'] == 'error'
            text = res['text'].is_a?(String) ? res['text'] : 'the service did not start'
            if name == '@agent'
              problems << { 'id' => 'services-agent', 'text' => text,
                            'do' => 'check the agent login and pinned host key, then run: ug-sync' }
              prev_jobs.each do |n, s|
                next unless s.is_a?(Hash) && s['as'] == 'agent' && s['when_kind'] != 'on_call'
                retained[n] = s
              end
              next
            end
            error_names[name] = true
            prev = prev_jobs[name]
            retained[name] = prev if prev.is_a?(Hash)
            problems << service_problem(name, text)
            if facts.any? { |f| f['name'] == "service #{name}" }
              facts.map! { |f| f['name'] == "service #{name}" ? { 'name' => f['name'], 'text' => "error: #{text}" } : f }
            else
              facts << { 'name' => "service #{name}", 'text' => "error: #{text}" }
            end
            states[name] = { 'state' => 'error', 'text' => text }
          end
          status_problems = collect_job_problems(desired, prev_jobs, owner_home, agent_home, error_names, facts)
          problems.concat(status_problems)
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
          applied = {
            'format' => FORMAT, 'commit' => commit, 'jobs' => desired.merge(retained), 'routes' => routes
          }
          Services.atomic_write(applied_path, JSON.generate(applied) + "\n", 0o600)
        end
        { 'facts' => facts.sort_by { |f| f['name'] }, 'problems' => problems, 'held' => held.uniq.sort, 'states' => states, 'routes' => routes }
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
        path_ok = Services.lstat(program)
        unless path_ok && path_ok.file? && !path_ok.symlink? && File.executable?(program)
          return { 'error' => 'the program is missing or cannot be run' }
        end
        paths = argv.select do |arg|
          arg.start_with?(@store + '/') || arg.start_with?(File.join(@root, 'tools') + '/') ||
            arg.start_with?(File.join(@data, 'commits') + '/')
        end
        spec = {
          'name' => name, 'as' => as, 'when_kind' => entry['when_kind'],
          'when' => entry['when'], 'interval' => entry['interval'], 'calendar' => entry['calendar'],
          'argv' => argv, 'paths' => paths, 'limit' => entry['limit'],
          'allowed_args' => entry['allowed_args'], 'requires' => entry['requires'],
          'route' => entry['route'], 'upstream' => entry['upstream'],
          'log' => File.join(home, STATE_DIR, "#{name}.log"),
          'commit' => commit, 'enabled' => true, 'held' => false
        }
        if %w[every at].include?(entry['when_kind'])
          spec['missed'] = %w[skip coalesce].include?(entry['missed']) ? entry['missed'] : 'skip'
        end
        spec['env'] = entry['env'] if entry['env'].is_a?(Hash) && !entry['env'].empty?
        versions = {}
        argv.each do |arg|
          next unless arg.start_with?(File.join(@root, 'tools') + '/')
          name = arg.delete_prefix(File.join(@root, 'tools') + '/').split('/', 2).first
          versions[name] ||= Services.installed_version(@root, name)
          return { 'error' => 'the selected tool is missing' } unless versions[name]
        end
        spec['tool_versions'] = versions unless versions.empty?
        spec['job_digest'] = Services.job_digest(spec, @root) if spec['when_kind'] == 'always'
        spec
      end

      def service_summary(spec)
        case spec['when_kind']
        when 'always' then 'on (always)'
        when 'every' then "on (every #{spec['interval']}s)"
        when 'at'
          cal = spec['calendar'] || [0, 0]
          format('on (at %02d:%02d)', cal[0].to_i, cal[1].to_i)
        else 'on (on call)'
        end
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
          'name' => spec['name'], 'when_kind' => spec['when_kind'],
          'interval' => spec['interval'], 'calendar' => spec['calendar'],
          'log' => spec['log']
        }
        if spec['when_kind'] == 'always'
          digest = spec['job_digest']
          digest = Services.job_digest(spec, @root) unless digest.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(digest)
          out['job_digest'] = digest
        end
        out
      end

      def build_runtime(commit, entries, desired, enabled, manifest, owner_home, agent_home, held = [])
        owner_services = []
        agent_services = []
        held_set = {}
        held.each { |n| held_set[n] = true }
        entries.each do |entry|
          next unless entry.is_a?(Hash) && entry['name'].is_a?(String) && Services::NAME_RE =~ entry['name']
          name = entry['name']
          spec = desired[name]
          if spec
            built = spec.dup
            built['enabled'] = enabled.include?(name)
            built['held'] = spec['held'] == true
          else
            built0 = build_spec(entry, commit, owner_home, agent_home)
            built = if built0['error']
                      {
                        'name' => name, 'as' => entry['as'], 'when_kind' => entry['when_kind'],
                        'when' => entry['when'], 'interval' => entry['interval'], 'calendar' => entry['calendar'],
                        'argv' => nil, 'paths' => [], 'limit' => entry['limit'],
                        'allowed_args' => entry['allowed_args'], 'requires' => entry['requires'],
                        'route' => entry['route'], 'upstream' => entry['upstream'],
                        'log' => nil, 'commit' => commit, 'error' => built0['error']
                      }
                    else
                      built0
                    end
            built = built.dup
            built['enabled'] = false
            missing_tool = entry['requires'].is_a?(Hash) &&
                           Services.installed_version(@root, entry['requires']['name'].to_s) != entry['requires']['version']
            built['held'] = held_set[name] == true || missing_tool
          end
          item = {
            'name' => name, 'as' => built['as'], 'when_kind' => built['when_kind'],
            'interval' => built['interval'], 'calendar' => built['calendar'],
            'argv' => built['argv'], 'paths' => built['paths'] || [],
            'limit' => built['limit'], 'allowed_args' => built['allowed_args'] || [],
            'requires' => built['requires'], 'log' => built['log'],
            'enabled' => built['enabled'], 'held' => built['held'] == true,
            'route' => built['route'], 'upstream' => built['upstream'],
            'commit' => built['commit'] || commit
          }
          item['env'] = built['env'] if built['env'].is_a?(Hash) && !built['env'].empty?
          item['tool_versions'] = built['tool_versions'] if built['tool_versions']
          if %w[every at].include?(built['when_kind'])
            item['missed'] = %w[skip coalesce].include?(built['missed']) ? built['missed'] : 'skip'
          end
          job_digest = nil
          if built['when_kind'] == 'always'
            job_digest = built['job_digest']
            unless job_digest.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(job_digest)
              job_digest = Services.job_digest(built, @root) if built['argv'].is_a?(Array) && !built['argv'].empty?
            end
            item['job_digest'] = job_digest if job_digest
          end
          item['definition_digest'] = Services.service_definition_digest(entry, job_digest)
          item['error'] = built['error'] if built['error']
          if built['as'] == 'agent'
            agent_services << item
          else
            owner_services << item
          end
        end
        meta = {
          'format' => FORMAT, 'commit' => commit,
          'account' => { 'name' => @agent, 'owner' => @owner, 'folder' => @root }
        }
        if manifest.is_a?(Hash) && manifest['writable'].is_a?(Hash) && !manifest['writable'].empty?
          meta['writable'] = manifest['writable']
          meta['protected'] = manifest['protected'].is_a?(Array) ? manifest['protected'] : []
        end
        owner = meta.merge('services' => owner_services + agent_services)
        agent = meta.merge('services' => agent_services)
        [owner, agent]
      end

      def write_runtime_manifests(runtime, owner_home, agent_home)
        owner_doc, agent_doc = runtime
        Services.atomic_write(File.join(@store, 'services.json'), JSON.generate(owner_doc) + "\n", 0o600)
        Services.atomic_write(File.join(@store, 'services-agent.json'), JSON.generate(agent_doc) + "\n", 0o444)
      end

      module Launchd
        class Unsafe < StandardError; end

        # Keep the agent receiver wait inside Links::SSH_TIMEOUT (5 seconds).
        BOOTOUT_WAIT = 3.0
        BOOTOUT_POLL = 0.05

        module_function

        def run(*args)
          out = nil
          ok = false
          begin
            IO.popen([ENV['PATH'] ? { 'PATH' => ENV['PATH'] } : {}, 'launchctl', *args], err: [:child, :out]) { |io| out = io.read }
            ok = $?.nil? ? false : $?.success?
          rescue SystemCallError
            ok = false
          end
          [ok, out.to_s]
        end

        def target(uid, name)
          "user/#{uid}/#{Services::LABEL_PREFIX}#{name}"
        end

        def parse(text)
          out = { 'loaded' => true, 'pid' => nil, 'state' => nil, 'runs' => nil, 'last_exit' => nil }
          recognized = false
          text.to_s.each_line do |line|
            if (m = /\A\s*state = (\S+)/.match(line))
              out['state'] = m[1]
              recognized = true
            elsif (m = /\A\s*pid = ([0-9]+)/.match(line))
              out['pid'] = m[1].to_i
              recognized = true
            elsif (m = /\A\s*runs = ([0-9]+)/.match(line))
              out['runs'] = m[1].to_i
              recognized = true
            elsif (m = /\A\s*last exit (?:code|status) = ([0-9]+)/.match(line))
              out['last_exit'] = m[1].to_i
              recognized = true
            elsif (m = /\A\s*path = (.+?)\s*\z/.match(line))
              out['path'] = m[1]
              recognized = true
            elsif (m = /\A\s*program = (.+?)\s*\z/.match(line))
              out['program'] = m[1]
              recognized = true
            end
          end
          recognized ? out : missing(nil)
        end

        def missing(loaded)
          { 'loaded' => loaded, 'pid' => nil, 'state' => nil, 'runs' => nil, 'last_exit' => nil }
        end

        def info(uid, name)
          ok, out = run('print', target(uid, name))
          return parse(out) if ok
          return missing(false) if out =~ /Could not find service\b/i
          missing(nil)
        end

        def state(uid, name)
          loaded = info(uid, name)['loaded']
          return :loaded if loaded == true
          return :absent if loaded == false
          :error
        end

        def wait_until_absent(timeout = BOOTOUT_WAIT)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
          loop do
            current = yield
            return current unless current == :loaded
            return :loaded if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            sleep BOOTOUT_POLL
          end
        end

        def bootout(uid, name, timeout = BOOTOUT_WAIT)
          ok, = run('bootout', target(uid, name))
          after = wait_until_absent(timeout) { state(uid, name) }
          return after unless after == :loaded
          ok ? :loaded : :failed
        end

        def bootout_budget(deadline)
          now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          return [now + BOOTOUT_WAIT, BOOTOUT_WAIT] if deadline.nil?
          left = deadline - now
          [deadline, left > 0 ? left : 0.0]
        end

        def unload_text(status)
          case status
          when :failed then 'the service job could not be unloaded'
          when :loaded then 'the service job is still loaded'
          else 'the launchd state could not be read'
          end
        end

        def clean_status(item)
          out = missing(nil)
          return out unless item.is_a?(Hash)
          out['loaded'] = item['loaded'] == true ? true : (item['loaded'] == false ? false : nil)
          out['pid'] = item['pid'] if item['pid'].is_a?(Integer)
          state = item['state']
          out['state'] = state if state.is_a?(String) && state.length <= 64 && Services::PRINTABLE_RE =~ state
          out['runs'] = item['runs'] if item['runs'].is_a?(Integer)
          out['last_exit'] = item['last_exit'] if item['last_exit'].is_a?(Integer)
          out['failures'] = item['failures'] if item['failures'].is_a?(Integer)
          out['start_failed'] = item['start_failed'] == true if item.key?('start_failed')
          start_pid = item['start_pid']
          out['start_pid'] = start_pid if start_pid.is_a?(Integer) && start_pid > 0
          out['timeout'] = item['timeout'] == true if item.key?('timeout')
          %w[last_start last_end].each do |key|
            value = item[key]
            out[key] = value if value.is_a?(String) && value.length <= 64 && Services::PRINTABLE_RE =~ value
          end
          %w[missed missed_total].each do |key|
            out[key] = item[key] if item[key].is_a?(Integer)
          end
          %w[missed_policy next_run restart_after cause].each do |key|
            value = item[key]
            out[key] = value if value.is_a?(String) && value.length <= 128 && Services::PRINTABLE_RE =~ value
          end
          %w[last_confirmed next_action].each do |key|
            value = item[key]
            out[key] = value if value.is_a?(String) && value.length <= 200 && Services::PRINTABLE_RE =~ value
          end
          %w[attempts rapid_exits].each do |key|
            out[key] = item[key] if item[key].is_a?(Integer)
          end
          out['crash_loop'] = item['crash_loop'] == true if item.key?('crash_loop')
          out['unready'] = item['unready'] == true if item.key?('unready')
          pending = clean_pending(item['pending'])
          out['pending'] = pending if pending
          out['completed'] = item['completed'] == true if item.key?('completed')
          out['in_progress'] = true if item['in_progress'] == true && !pending
          out
        end

        def clean_pending(value)
          return nil unless value.is_a?(Hash)
          out = { 'state' => 'uncertain', 'next' => 'reconcile receiver evidence before retrying' }
          effect = value['effect']
          out['effect'] = effect if effect.is_a?(String) && effect.length <= 200 && Services::PRINTABLE_RE =~ effect
          out['attempt'] = value['attempt'] if value['attempt'].is_a?(Integer)
          started = value['started']
          out['started'] = started if started.is_a?(String) && started.length <= 64 && Services::PRINTABLE_RE =~ started
          reason = value['reason']
          if %w[timeout signal].include?(reason)
            out['reason'] = reason
            out['exit'] = value['exit'] if value['exit'].is_a?(Integer)
          end
          out
        end

        def with_saved(info, saved, stamps = false)
          return info unless saved.is_a?(Hash)
          info['last_exit'] = saved['last_exit'] if saved['last_exit'].is_a?(Integer)
          if stamps
            %w[last_start last_end].each do |key|
              value = saved[key]
              info[key] = value if value.is_a?(String) && value.length <= 64 && Services::PRINTABLE_RE =~ value
            end
          end
          info['runs'] = saved['runs'] if saved['runs'].is_a?(Integer)
          info['failures'] = saved['failures'] if saved['failures'].is_a?(Integer)
          info['start_failed'] = saved['start_failed'] == true
          start_pid = saved['start_pid']
          info['start_pid'] = start_pid if start_pid.is_a?(Integer) && start_pid > 0
          info['timeout'] = saved['timeout'] == true
          %w[missed missed_total].each do |key|
            info[key] = saved[key] if saved[key].is_a?(Integer)
          end
          %w[missed_policy next_run restart_after cause].each do |key|
            value = saved[key]
            info[key] = value if value.is_a?(String) && value.length <= 128 && Services::PRINTABLE_RE =~ value
          end
          %w[attempts rapid_exits].each do |key|
            info[key] = saved[key] if saved[key].is_a?(Integer)
          end
          info['crash_loop'] = saved['crash_loop'] == true if saved.key?('crash_loop')
          info['unready'] = saved['unready'] == true if saved.key?('unready')
          pending = clean_pending(saved['pending'])
          if saved['last_end'].is_a?(String) && !saved['last_end'].empty?
            exit_text = saved['last_exit'].is_a?(Integer) ? "exit #{saved['last_exit']}" : 'result unknown'
            info['last_confirmed'] = "#{exit_text} at #{saved['last_end']}"
          elsif pending
            info['last_confirmed'] = 'none'
          end
          if saved['in_progress'] == true && !pending
            info['in_progress'] = true
            info['completed'] = false
          elsif pending
            info['pending'] = pending
            info['completed'] = false
            info['next_action'] = 'reconcile receiver evidence before retrying'
          else
            info.delete('pending')
            info['completed'] = true if saved['last_end'].is_a?(String)
            if saved['crash_loop'] == true || saved['unready'] == true
              info['next_action'] = 'stop restarting, inspect the crash cause and repair before retrying'
            end
          end
          info
        end

        def prepare_dirs(home, uid, path, mode)
          return :unsafe unless home.is_a?(String) && home.start_with?('/') && path.is_a?(String)
          return :unsafe unless path == home || path.start_with?(home + '/')
          parts = path == home ? [] : path[(home.length + 1)..-1].split('/', -1)
          return :unsafe if parts.any? { |p| p.empty? || p == '.' || p == '..' }
          st = Services.lstat(home)
          return :unsafe unless st && st.directory? && !st.symlink? && st.uid == uid && (st.mode & 0o022) == 0
          cur = home
          parts.each do |part|
            cur = File.join(cur, part)
            st = Services.lstat(cur)
            if st.nil?
              begin
                Dir.mkdir(cur, mode)
                File.chmod(mode, cur)
              rescue Errno::EEXIST
                nil
              rescue SystemCallError
                return :unsafe
              end
              st = Services.lstat(cur)
              return :unsafe if st.nil?
            end
            unless st.directory? && !st.symlink? && st.uid == uid && (st.mode & 0o022) == 0
              return :unsafe
            end
          end
          :ok
        end

        def prepare_launch_dir!(home, uid)
          dir = File.join(home, 'Library', 'LaunchAgents')
          raise Unsafe.new('the LaunchAgents folder is not safe') unless prepare_dirs(home, uid, dir, 0o755) == :ok
          dir
        end

        def ensure_log_parent!(home, uid, log)
          base = File.join(home, Services::STATE_DIR)
          raise Unsafe.new('the service log folder is not safe') unless log.is_a?(String) && log.start_with?(base + '/')
          rel = log[(base.length + 1)..-1]
          unless rel.is_a?(String) && Links.relative_path?(rel) && rel.end_with?('.log')
            raise Unsafe.new('the service log folder is not safe')
          end
          parent = File.dirname(log)
          raise Unsafe.new('the service log folder is not safe') unless prepare_dirs(home, uid, parent, 0o700) == :ok
          st = Services.lstat(log)
          if st && (!st.file? || st.symlink? || st.uid != uid || (st.mode & 0o022) != 0)
            raise Unsafe.new('the service log file is not safe')
          end
          log
        end

        def restore_plist(path, old_bytes, uid, rebootstrap)
          if old_bytes
            Services.atomic_write(path, old_bytes, 0o644)
            run('bootstrap', "user/#{uid}", path) if rebootstrap
          else
            File.unlink(path) if Services.lstat(path)
          end
        rescue StandardError
          nil
        end

        def ownership_shared!
          raise UG::Error.new(77, 'job_ownership', 'job ownership shared', 'separate managed and agent jobs')
        end

        def managed_plist_content?(content, name, root, home)
          return false unless content.is_a?(String)
          label = "#{Services::LABEL_PREFIX}#{name}"
          args = Services.plist_args(name, root)
          [
            "<key>Label</key>\n  <string>#{Services.xml_escape(label)}</string>",
            "<key>LimitLoadToSessionType</key>\n  <string>Background</string>",
            "<key>WorkingDirectory</key>\n  <string>#{Services.xml_escape(home)}</string>"
          ].all? { |needle| content.include?(needle) } &&
            args.all? { |arg| content.include?("<string>#{Services.xml_escape(arg)}</string>") }
        end

        def managed_plist_file?(path, name, root, home)
          st = begin
            Services.lstat(path)
          rescue StandardError
            nil
          end
          return false unless st && st.file? && !st.symlink?
          raw = begin
            File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.read(1_048_577) }
          rescue StandardError
            nil
          end
          raw.is_a?(String) && raw.bytesize <= 1_048_576 &&
            managed_plist_content?(raw, name, root, home)
        end

        def reconcile(jobs, home, uid, root, plist_error)
          dir = prepare_launch_dir!(home, uid)
          results = {}
          desired_names = jobs.keys
          desired_names.sort.each do |name|
            spec = jobs[name]
            log = spec['log'] || File.join(home, Services::STATE_DIR, "#{name}.log")
            ensure_log_parent!(home, uid, log)
          end
          existing = []
          begin
            Dir.entries(dir).sort.each do |entry|
              next unless entry.start_with?(Services::LABEL_PREFIX) && entry.end_with?('.plist')
              existing << entry[Services::LABEL_PREFIX.length...-6]
            end
          rescue SystemCallError
            raise Unsafe.new('the LaunchAgents folder is not safe')
          end
          existing.each do |name|
            next unless Services::NAME_RE =~ name
            path = File.join(dir, "#{Services::LABEL_PREFIX}#{name}.plist")
            ownership_shared! unless managed_plist_file?(path, name, root, home)
          end
          bootout_deadline = nil
          (existing - desired_names).sort.each do |name|
            next unless Services::NAME_RE =~ name
            job_target = target(uid, name)
            bootout_deadline, timeout = bootout_budget(bootout_deadline)
            status = bootout(uid, name, timeout)
            unless status == :absent
              results[name] = { 'state' => 'error', 'text' => unload_text(status) }
              next
            end
            disabled, = run('disable', job_target)
            unless disabled
              results[name] = { 'state' => 'error', 'text' => 'the service job could not be disabled' }
              next
            end
            path = File.join(dir, "#{Services::LABEL_PREFIX}#{name}.plist")
            begin
              st = Services.lstat(path)
              File.unlink(path) if st
            rescue StandardError
              results[name] = { 'state' => 'error', 'text' => 'the service plist could not be removed' }
              next
            end
            Services.clear_runner_crash_fields(home, name)
          end
          desired_names.sort.each do |name|
            spec = jobs[name]
            begin
              content = Services.render_plist(spec, root, home)
              path = File.join(dir, "#{Services::LABEL_PREFIX}#{name}.plist")
              old = Services.lstat(path)
              if old && (!old.file? || old.symlink? || old.uid != uid)
                results[name] = { 'state' => 'error', 'text' => plist_error }
                next
              end
              old_bytes = old ? File.open(path, 'rb') { |f| f.read } : nil
              if old_bytes && !managed_plist_content?(old_bytes, name, root, home)
                ownership_shared!
              end
              info = self.info(uid, name)
              if info['loaded'].nil?
                results[name] = { 'state' => 'error', 'text' => 'the launchd state could not be read' }
                next
              end
              loaded = info['loaded'] == true
              if loaded
                if info['path'].is_a?(String) && !info['path'].empty?
                  ownership_shared! unless File.expand_path(info['path']) == File.expand_path(path)
                end
                if info['program'].is_a?(String) && !info['program'].empty?
                  ownership_shared! unless info['program'] == '/usr/bin/ruby'
                end
                ownership_shared! if old_bytes.nil?
              end
              if old_bytes == content && loaded
                results[name] = { 'state' => 'ok', 'text' => 'unchanged' }
                next
              end
              begin
                Services.atomic_write(path, content, 0o644)
                if loaded
                  bootout_deadline, timeout = bootout_budget(bootout_deadline)
                  status = bootout(uid, name, timeout)
                  unless status == :absent
                    restore_plist(path, old_bytes, uid, false)
                    results[name] = { 'state' => 'error', 'text' => unload_text(status) }
                    next
                  end
                end
                enabled, = run('enable', target(uid, name))
                unless enabled
                  restore_plist(path, old_bytes, uid, loaded)
                  results[name] = { 'state' => 'error', 'text' => 'the service job could not be enabled' }
                  next
                end
                started = false
                tries = 5
                tries.times do
                  ok, = run('bootstrap', "user/#{uid}", path)
                  if ok
                    started = true
                    break
                  end
                  sleep 0.1
                end
                unless started
                  restore_plist(path, old_bytes, uid, loaded)
                  results[name] = { 'state' => 'error', 'text' => 'launchd did not load the service' }
                  next
                end
                results[name] = { 'state' => 'ok', 'text' => 'loaded' }
              rescue UG::Error
                raise
              rescue StandardError
                results[name] = { 'state' => 'error', 'text' => 'the service could not be written safely' }
              end
            rescue Unsafe, UG::Error
              raise
            rescue StandardError
              results[name] = { 'state' => 'error', 'text' => 'the service could not be written safely' }
            end
          end
          results
        end
      end

      def run_launchctl(*args)
        Launchd.run(*args)
      end

      def launch_target(uid, name)
        Launchd.target(uid, name)
      end

      def parse_launchctl(text)
        Launchd.parse(text)
      end

      def launchctl_service_state(uid, name)
        Launchd.state(uid, name)
      end

      def reconcile_owner(jobs, home)
        uid = owner_uid
        unless uid && Process.uid == uid
          raise UG::Error.new(77, 'services-unsafe', 'the service owner account does not match this process', 'run ug-sync as the account owner')
        end
        Launchd.reconcile(jobs, home, uid, @root, 'the service plist is not a plain owner file')
      rescue Launchd::Unsafe => e
        raise UG::Error.new(77, 'services-unsafe', e.message, 'check the home folder modes')
      end

      def reconcile_agent(jobs, home)
        request = {
          'format' => FORMAT, 'user' => @agent, 'owner' => @owner, 'home' => home,
          'root' => @root, 'store' => @store, 'action' => 'apply',
          'jobs' => {}
        }
        jobs.keys.sort.each do |name|
          spec = jobs[name]
          request['jobs'][name] = plist_filter(spec, home)
        end
        results = {}
        begin
          raw, code = Links.new(@config).call_receiver('ug-service', request)
        rescue UG::Error => e
          text = e.code == 69 ? 'the agent account did not answer' : 'the agent receiver refused the request'
          jobs.each_key { |name| results[name] = { 'state' => 'error', 'text' => text } }
          results['@agent'] = { 'state' => 'error', 'text' => text }
          return results
        end
        data = begin
          JSON.parse(raw.to_s)
        rescue StandardError
          nil
        end
        valid = code == 0 && data.is_a?(Hash) && data['format'] == FORMAT && data['ok'] == true && data['jobs'].is_a?(Hash)
        unless valid
          if data.is_a?(Hash) && data['reason'] == 'job_ownership'
            message = data['message'].is_a?(String) && !data['message'].empty? ? data['message'] : 'job ownership shared'
            action = data['action'].is_a?(String) && !data['action'].empty? ? data['action'] : 'separate managed and agent jobs'
            raise UG::Error.new(77, 'job_ownership', message, action)
          end
          jobs.each_key { |name| results[name] = { 'state' => 'error', 'text' => 'the agent receiver gave an unexpected answer' } }
          results['@agent'] = { 'state' => 'error', 'text' => 'the agent receiver gave an unexpected answer' }
          return results
        end
        data['jobs'].each do |name, item|
          next unless name.is_a?(String) && Services::NAME_RE =~ name && jobs.key?(name)
          if item.is_a?(Hash) && item['state'] == 'ok'
            results[name] = { 'state' => 'ok', 'text' => 'loaded' }
          else
            results[name] = { 'state' => 'error', 'text' => 'the service did not start' }
          end
        end
        jobs.keys.each do |name|
          results[name] ||= { 'state' => 'error', 'text' => 'the agent receiver gave no answer for the service' }
        end
        results
      end

      def agent_status(names, home)
        request = {
          'format' => FORMAT, 'user' => @agent, 'owner' => @owner, 'home' => home,
          'root' => @root, 'store' => @store, 'action' => 'status', 'names' => names
        }
        raw, code = Links.new(@config).call_receiver('ug-service', request)
        data = begin
          JSON.parse(raw.to_s)
        rescue StandardError
          nil
        end
        return nil unless code == 0 && data.is_a?(Hash) && data['format'] == FORMAT && data['ok'] == true && data['jobs'].is_a?(Hash)
        out = {}
        names.each do |name|
          next unless name.is_a?(String) && Services::NAME_RE =~ name
          item = data['jobs'][name]
          out[name] = Launchd.clean_status(item) if item.is_a?(Hash)
        end
        out
      rescue UG::Error
        nil
      end

      def owner_saved_state(home, name, uid)
        return [nil, false] if home.nil?
        path = File.join(home, STATE_DIR, "#{name}.json")
        st = Services.lstat(path)
        return [nil, false] unless st
        bad = st.symlink? || !st.file? || st.uid != uid || (st.mode & 0o022) != 0 || st.size > 65_536
        return [nil, true] if bad
        raw = begin
          File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.read(65_537) }
        rescue StandardError
          nil
        end
        return [nil, true] unless raw && raw.bytesize <= 65_536
        doc = begin
          JSON.parse(raw)
        rescue JSON::ParserError
          nil
        end
        return [nil, true] unless doc.is_a?(Hash)
        return [nil, true] unless doc['format'] == FORMAT && doc['name'] == name
        [Services.observe_intent(doc, home, name), false]
      end

      def append_status_facts(name, info, facts)
        return unless facts.is_a?(Array) && info.is_a?(Hash)
        if info['missed'].is_a?(Integer) && info['next_run'].is_a?(String) && !info['next_run'].empty?
          facts << { 'name' => "service #{name} missed slots", 'text' => info['missed'].to_s }
          facts << { 'name' => "service #{name} next run", 'text' => info['next_run'] }
        end
        if info['in_progress']
          facts << { 'name' => "service #{name} completion", 'text' => 'in progress' }
        end
        pending = info['pending']
        if pending.is_a?(Hash)
          last = if info['last_confirmed'].is_a?(String) && !info['last_confirmed'].empty?
                   info['last_confirmed']
                 elsif info['last_end'].is_a?(String) && !info['last_end'].empty?
                   exit_text = info['last_exit'].is_a?(Integer) ? "exit #{info['last_exit']}" : 'result unknown'
                   "#{exit_text} at #{info['last_end']}"
                 else
                   'none'
                 end
          effect = pending['effect'].is_a?(String) && !pending['effect'].empty? ? pending['effect'] : "service #{name}"
          facts << { 'name' => "service #{name} last confirmed result", 'text' => last }
          facts << { 'name' => "service #{name} uncertain effect", 'text' => effect }
          facts << { 'name' => "service #{name} attempts", 'text' => (info['attempts'].is_a?(Integer) ? info['attempts'] : 1).to_s }
          facts << { 'name' => "service #{name} next action", 'text' => 'reconcile receiver evidence before retrying' }
          facts << { 'name' => "service #{name} completion", 'text' => 'pending' }
        end
        if info['unready'] == true || info['crash_loop'] == true
          cause = info['cause'].is_a?(String) && !info['cause'].empty? ? info['cause'] : 'crash loop: restarts stopped'
          facts << { 'name' => "service #{name} unready", 'text' => cause }
          facts << { 'name' => "service #{name} attempts", 'text' => info['attempts'].to_s } if !pending.is_a?(Hash) && info['attempts'].is_a?(Integer)
          facts << { 'name' => "service #{name} next action", 'text' => 'stop restarting, inspect the crash cause and repair before retrying' }
        end
      end

      def collect_job_problems(desired, prev_jobs, owner_home, agent_home, known = {}, facts = nil)
        problems = []
        uid = owner_uid
        agent_names = desired.select { |_n, s| s['as'] == 'agent' }.keys.sort
        agent_info = agent_names.empty? ? nil : agent_status(agent_names, agent_home)
        desired.keys.sort.each do |name|
          spec = desired[name]
          on_call = spec['when_kind'] == 'on_call'
          next if known.is_a?(Hash) && known[name] == true
          info = nil
          if spec['as'] == 'owner'
            unless uid && Process.uid == uid
              problems << service_problem(name, 'its status could not be read')
              next
            end
            info = on_call ? {} : Launchd.clean_status(Launchd.info(uid, name))
            saved, saved_bad = owner_saved_state(owner_home, name, uid)
            if saved_bad
              problems << service_problem(name, 'its status could not be read')
              next
            end
            Launchd.with_saved(info, saved, false)
          elsif agent_info.is_a?(Hash)
            info = agent_info[name]
          end
          unless info.is_a?(Hash)
            problems << service_problem(name, 'its status could not be read')
            next
          end
          append_status_facts(name, info, facts)
          if info['pending'].is_a?(Hash)
            problems << service_problem(name, 'effect uncertain; reconcile receiver evidence before retrying')
          elsif on_call
            next
          elsif info['crash_loop'] == true || info['unready'] == true
            problems << service_problem(name, 'crash loop: restarts stopped; inspect the crash cause and repair before retrying')
          elsif info['start_failed'] == true
            problems << service_problem(name, 'the program could not start')
          elsif info['timeout'] == true
            problems << service_problem(name, 'it timed out')
          elsif info['failures'].is_a?(Integer) && info['failures'] >= 3
            problems << service_problem(name, 'it keeps crashing')
          elsif info['loaded'].nil?
            problems << service_problem(name, 'its status could not be read')
          elsif info['loaded'] == false
            problems << service_problem(name, 'it could not start')
          end
        end
        problems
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
        bin = Services.find_in_path('tailscale', ['/Applications/Tailscale.app/Contents/MacOS/Tailscale', '/opt/homebrew/bin/tailscale', '/usr/local/bin/tailscale'])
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
          next unless r.is_a?(Hash)
          name, path, upstream, port = r.values_at('name', 'path', 'upstream', 'port')
          next unless name.is_a?(String) && Services::NAME_RE =~ name && path.is_a?(String) && Services.valid_route?(path)
          next unless Services.valid_upstream?(upstream) && port.is_a?(Integer) && port.between?(1, 65_535)
          previous[[port, path]] = { 'name' => name, 'path' => path, 'upstream' => upstream, 'port' => port }
        end
        new_by_key = {}
        routes.each { |r| new_by_key[[r['port'], r['path']]] = r }
        removed = previous.keys.reject { |k| new_by_key.key?(k) }.sort
        changed = []
        routes.each do |route|
          key = [route['port'], route['path']]
          old = previous[key]
          changed << key unless old && old['upstream'] == route['upstream'] && old['name'] == route['name']
        end
        {
          'bin' => bin, 'routes' => routes, 'problems' => problems, 'previous' => previous,
          'new_by_key' => new_by_key, 'removed' => removed, 'changed' => changed
        }
      end

      def initial_route_state(plan)
        {
          'current' => plan['previous'].dup, 'withdrawn' => {}, 'failed' => {},
          'problems' => plan['problems'].dup
        }
      end

      def withdraw_routes(plan, keys, state)
        bin = plan['bin']
        keys.each do |key|
          next if state['withdrawn'].key?(key) || state['failed'].key?(key)
          old = plan['previous'][key]
          next unless old
          fail = lambda do |text|
            state['failed'][key] = old
            state['problems'] << route_problem(old['name'], text)
          end
          if bin.nil?
            fail.call("the route #{old['path']} could not be removed")
            next
          end
          current = state['current']
          checked, conflict = route_port_check(bin, key[0], current)
          if conflict
            fail.call(conflict)
            next
          end
          unless route_handler_at(checked, key[1])
            current.delete(key)
            state['withdrawn'][key] = old
            next
          end
          unless tailscale_run(bin, ['serve', '--bg', '--yes', "--https=#{key[0]}", "--set-path=#{key[1]}", 'off'])
            fail.call("the route #{old['path']} could not be removed")
            next
          end
          post, post_error = read_port_status(bin, key[0])
          if post_error
            fail.call("the route #{old['path']} could not be verified: #{post_error}")
            next
          end
          if route_handler_at(post, key[1])
            fail.call("the route #{old['path']} could not be removed")
            next
          end
          current.delete(key)
          state['withdrawn'][key] = old
          conflict = route_port_conflict(post, key[0], current.select { |k, _r| k[0] == key[0] }.values)
          state['problems'] << route_problem(old['name'], conflict) if conflict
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
            next
          end
          if !state['withdrawn'].key?(key) && old && old['upstream'] == route['upstream'] &&
             old['name'] == route['name'] && state['current'].key?(key)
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
              # An off command can succeed before its status check fails.
              set_keys << key
            end
          end
        end
        apply_route_sets(plan, state, new_by_key, set_keys, applied) if apply_sets
        applied.values_at(*new_by_key.keys, *removed).compact
      end

      def apply_route_sets(plan, state, new_by_key, set_keys, applied)
        set_keys.each do |key|
          route = new_by_key[key]
          old = plan['previous'][key]
          old_removed = !old.nil? && state['withdrawn'].key?(key)
          next if state['failed'].key?(key)
          bin = plan['bin']
          fail_set = lambda do |text|
            state['problems'] << route_problem(route['name'], text)
            applied[key] = old if old && !old_removed
          end
          if bin.nil?
            fail_set.call('the tailscale command was not found')
            next
          end
          current = state['current']
          checked, conflict = route_port_check(bin, route['port'], current)
          if conflict
            fail_set.call(conflict)
            next
          end
          ok = tailscale_run(bin, ['serve', '--bg', '--yes', "--https=#{route['port']}", "--set-path=#{route['path']}", route['upstream']])
          post, post_error = read_port_status(bin, route['port'])
          if post_error
            state['problems'] << route_problem(route['name'], "the route #{route['path']} could not be verified: #{post_error}")
            if ok
              applied[key] = route
              current[key] = route
            elsif old && !old_removed
              applied[key] = old
            end
            next
          end
          handler = route_handler_at(post, route['path'])
          if handler != :ambiguous && proxy_handler_matches?(handler, route['upstream'])
            applied[key] = route
            current[key] = route
            state['problems'] << route_problem(route['name'], "the route #{route['path']} could not be set") unless ok
            conflict = route_port_conflict(post, route['port'], current.select { |k, _r| k[0] == route['port'] }.values)
            if conflict
              if cleanup_route_after_conflict(bin, route)
                applied.delete(key)
                current.delete(key)
              end
              state['problems'] << route_problem(route['name'], conflict)
            end
          else
            fail_set.call("the route #{route['path']} could not be set")
          end
        end
      end

      def cleanup_route_after_conflict(bin, route)
        return false if bin.nil?
        return false unless tailscale_run(bin, ['serve', '--bg', '--yes', "--https=#{route['port']}", "--set-path=#{route['path']}", 'off'])
        post, error = read_port_status(bin, route['port'])
        return false if error
        route_handler_at(post, route['path']).nil?
      end

      def route_port_check(bin, port, current)
        state, error = read_port_status(bin, port)
        return [nil, error] if error
        [state, route_port_conflict(state, port, current.select { |k, _r| k[0] == port }.values)]
      end

      def read_port_status(bin, port)
        ok, out = tailscale_run(bin, ['serve', 'status', '--json'], true)
        return [nil, 'the tailscale serve status could not be read'] unless ok
        parse_port_status(out, port)
      end

      def tailscale_run(bin, args, capture = false)
        return capture ? [false, ''] : false if bin.nil?
        pid = nil
        out_r = out_w = nil
        out = ''.b
        ok = false
        begin
          Timeout.timeout(20) do
            out_r, out_w = IO.pipe if capture
            target = capture ? out_w : File::NULL
            # Without a shell, the macOS app can start its GUI instead of the CLI.
            pid = Process.spawn({ 'TAILSCALE_BE_CLI' => '1' }, bin, *args, in: File::NULL, out: target, err: File::NULL, pgroup: true)
            if capture
              out_w.close
              out_w = nil
              out = out_r.read(1_048_577).to_s
              raise 'oversize' if out.bytesize > 1_048_576
              out_r.close
              out_r = nil
            end
            _pid, status = Process.wait2(pid)
            pid = nil
            ok = status.success?
          end
        rescue StandardError
          if pid
            Process.kill('KILL', -pid) rescue nil
            Process.waitpid(pid) rescue nil
            pid = nil
          end
          ok = false
        ensure
          [out_r, out_w].each do |io|
            io.close if io && !io.closed? rescue nil
          end
        end
        capture ? [ok, out] : ok
      end

      def parse_port_status(text, port)
        bad = [nil, 'the tailscale serve status is malformed']
        doc = JSON.parse(text)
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
        return nil unless /\A[1-9][0-9]{0,4}\z/.match?(port_s)
        port = port_s.to_i
        port.between?(1, 65_535) ? port : nil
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
        found = nil
        (state['web'] || []).each do |handlers|
          next unless handlers.key?(path)
          return :ambiguous if found
          found = handlers[path]
        end
        found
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

      def live_job_loaded?(name, as)
        if as == 'owner'
          uid = owner_uid
          return nil unless uid && Process.uid == uid
          state = launchctl_service_state(uid, name)
          return true if state == :loaded
          return false if state == :absent
          return nil
        end
        home = agent_home
        return nil if home.nil?
        status = agent_status([name], home)
        return nil unless status.is_a?(Hash) && status[name].is_a?(Hash)
        loaded = status[name]['loaded']
        return true if loaded == true
        return false if loaded == false
        nil
      end

      def live_job_info(name, as)
        if as == 'owner'
          uid = owner_uid
          return Launchd.missing(nil) unless uid && Process.uid == uid
          Launchd.clean_status(Launchd.info(uid, name))
        else
          home = agent_home
          return Launchd.missing(nil) if home.nil?
          status = agent_status([name], home)
          return Launchd.missing(nil) unless status.is_a?(Hash) && status[name].is_a?(Hash)
          status[name]
        end
      end

      def saved_job_state(name, as)
        if as == 'owner'
          home = owner_home
          doc = home ? Services.read_json(File.join(home, Services::STATE_DIR, "#{name}.json"), 65_536) : nil
          doc.is_a?(Hash) ? doc : {}
        else
          home = agent_home
          status = home ? agent_status([name], home) : nil
          status && status[name].is_a?(Hash) ? status[name] : {}
        end
      end

      def job_status(name, commit = nil)
        applied = read_applied
        spec = applied['jobs'][name]
        return { 'state' => 'off' } unless spec.is_a?(Hash)
        home = spec['as'] == 'owner' ? owner_home : agent_home
        if spec['as'] == 'owner'
          uid = owner_uid
          if uid && Process.uid == uid
            info = Launchd.clean_status(Launchd.info(uid, name))
            saved, saved_bad = owner_saved_state(home, name, uid)
            saved = nil if saved_bad
          else
            info = Launchd.missing(nil)
            saved = nil
          end
          Launchd.with_saved(info, saved, true)
        else
          status = agent_status([name], home)
          status && status[name].is_a?(Hash) ? status[name] : Launchd.missing(nil)
        end
      end
    end

    class Receiver
      class Refused < StandardError
        attr_reader :reason, :action

        def initialize(reason, text = nil, action = nil)
          @reason = reason
          @action = action
          super(text || reason)
        end
      end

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

      def initialize(raw)
        @raw = raw
        @home = nil
        @root = nil
        @uid = nil
      end

      def run
        req = parse_request(@raw)
        verify_request(req)
        case req['action']
        when 'apply' then apply_jobs(req['jobs'])
        when 'status' then status_jobs(req['names'])
        else raise Refused.new('bad_request')
        end
      end

      private

      def parse_request(raw)
        raise Refused.new('bad_request') unless raw.is_a?(String) && !raw.empty? && raw.bytesize <= MAX_REQUEST
        begin
          req = JSON.parse(raw)
        rescue JSON::ParserError, EncodingError
          raise Refused.new('bad_request')
        end
        raise Refused.new('bad_request') unless req.is_a?(Hash) && req['format'] == FORMAT
        %w[user owner home root store action].each do |key|
          raise Refused.new('bad_request') unless req[key].is_a?(String)
        end
        raise Refused.new('bad_request') unless %w[apply status].include?(req['action'])
        req
      end

      def verify_request(req)
        user = req['user']
        owner = req['owner']
        home = req['home']
        root = req['root']
        store = req['store']
        ok = Links.valid_user?(user) && Links.valid_user?(owner) && owner != user &&
             Links.safe_root?(home) && Links.safe_root?(root) && store == File.join(root, 'config')
        raise Refused.new('bad_request') unless ok
        raise Refused.new('identity') unless Process.uid == Process.euid && Process.uid != 0
        pw = begin
          Etc.getpwuid(Process.uid)
        rescue StandardError
          nil
        end
        raise Refused.new('identity') unless pw && pw.name == user && pw.dir == home
        agent = begin
          Etc.getpwnam(user)
        rescue StandardError
          nil
        end
        raise Refused.new('identity') unless agent && agent.name == user && agent.uid.is_a?(Integer) && agent.dir == home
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
        return false unless name.is_a?(String) && NAME_RE =~ name && spec.is_a?(Hash)
        return false unless spec['name'] == name
        kind = spec['when_kind']
        return false unless %w[always every at].include?(kind)
        if kind == 'every'
          return false unless spec['interval'].is_a?(Integer) && spec['interval'].between?(1, 86_400)
        elsif !spec['interval'].nil?
          return false
        end
        if kind == 'always'
          return false unless spec['job_digest'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(spec['job_digest'])
        elsif !spec['job_digest'].nil?
          return false
        end
        if kind == 'at'
          cal = spec['calendar']
          return false unless cal.is_a?(Array) && cal.length == 2 &&
                              cal[0].is_a?(Integer) && cal[1].is_a?(Integer) &&
                              cal[0].between?(0, 23) && cal[1].between?(0, 59)
        end
        log = spec['log']
        base = File.join(@home, STATE_DIR)
        return false unless log.is_a?(String) && log.start_with?(base + '/')
        rel = log[(base.length + 1)..-1]
        return false unless rel.is_a?(String) && Links.relative_path?(rel) && rel.end_with?('.log')
        true
      end

      def launchctl(*args)
        Engine::Launchd.run(*args)
      end

      def parse_launchctl(text)
        Engine::Launchd.parse(text)
      end

      def apply_jobs(jobs)
        raise Refused.new('bad_request') unless jobs.is_a?(Hash) && jobs.length <= 200
        jobs.each do |name, spec|
          raise Refused.new('unsafe_job') unless valid_spec?(name, spec)
        end
        begin
          results = Engine::Launchd.reconcile(jobs, @home, @uid, @root, 'the service plist is not a plain agent file')
        rescue Engine::Launchd::Unsafe
          raise Refused.new('unsafe_home')
        rescue UG::Error => e
          raise e unless e.message == 'job ownership shared'
          raise Refused.new('job_ownership', e.message, e.action)
        end
        { 'format' => FORMAT, 'ok' => true, 'jobs' => results }
      end

      def status_jobs(names)
        raise Refused.new('bad_request') unless names.is_a?(Array) && names.length <= 200 &&
                                                      names.all? { |n| n.is_a?(String) && NAME_RE =~ n }
        results = {}
        names.each do |name|
          info = Engine::Launchd.info(@uid, name)
          state_path = File.join(@home, STATE_DIR, "#{name}.json")
          saved = Services.read_json(state_path, 65_536)
          Engine::Launchd.with_saved(info, Services.observe_intent(saved, @home, name), true)
          results[name] = info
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

      CODE_SEARCH_ENV = %w[
        PATH NODE_PATH NODE_OPTIONS RUBYLIB RUBYOPT PYTHONPATH PYTHONHOME
        PERL5LIB PERL5OPT LD_LIBRARY_PATH LD_PRELOAD DYLD_LIBRARY_PATH
        DYLD_FALLBACK_LIBRARY_PATH DYLD_FRAMEWORK_PATH DYLD_INSERT_LIBRARIES
        BASH_ENV ENV
      ].freeze
      CODE_SEARCH_KEYS = %w[
        extensions extension plugins plugin addons addon native_addons natives
        code_paths code_path code_search_paths code_search_path load_paths
        load_path search_paths search_path
      ].freeze
      SYSTEM_PATH_DIRS = %w[/usr/bin /bin /usr/sbin /sbin].freeze

      def self.load_manifest(root, role)
        file = role == 'owner' ? 'services.json' : 'services-agent.json'
        doc = Services.read_json(File.join(root, 'config', file), 2_097_152)
        unless doc.is_a?(Hash) && doc['format'] == FORMAT && doc['services'].is_a?(Array) &&
               doc['account'].is_a?(Hash) && doc['account']['folder'] == root
          raise UG::Error.new(78, 'services-manifest', 'the service list is missing or invalid', 'run ug-sync and try again')
        end
        doc
      end

      def find(name)
        raise UG::Error.new(2, 'service-refused', 'no such service is allowed for this account', 'check the service name') unless NAME_RE =~ name.to_s
        entry = @manifest['services'].find { |s| s.is_a?(Hash) && s['name'] == name }
        raise UG::Error.new(2, 'service-refused', 'no such service is allowed for this account', 'check the service name') unless entry
        entry
      end

      def guard_config
        account = @manifest['account'].is_a?(Hash) ? @manifest['account'] : {}
        {
          'account' => {
            'name' => account['name'].to_s, 'owner' => account['owner'].to_s,
            'folder' => account['folder'].to_s
          },
          'modules' => [], 'guard_extra' => nil
        }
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
          doc,
          home: home,
          protected: Array(@manifest['protected']).select { |p| p.is_a?(String) },
          protected_roots: writable_protected_roots,
          uid: Process.uid
        )
        tools = Array(entry['argv']).map { |arg| tool_name(arg) }.compact.uniq
        check_package_redirects!(doc, home) if @role == 'agent'
        return empty if tools.empty?
        boundary.validate_layout!(tools: tools)
      end

      def check_package_redirects!(doc, home)
        roots = []
        tools_dir = File.join(@root, 'tools')
        begin
          Dir.children(tools_dir).sort.each do |name|
            dir = File.join(tools_dir, name)
            entries = begin
              Dir.children(dir).sort
            rescue SystemCallError
              next
            end
            entries.each do |entry|
              next if entry == 'current' || entry == '.lifecycle.json'
              path = File.join(dir, entry)
              st = Services.lstat(path)
              roots << File.realpath(path) if st && st.directory? && !st.symlink?
            end
          end
        rescue SystemCallError
          nil
        end
        current = File.join(@root, 'config', 'current')
        begin
          real = File.realpath(current)
          roots << real if File.directory?(real)
        rescue SystemCallError
          nil
        end
        owner = File.join(@root, 'owner')
        roots << File.realpath(owner) if File.directory?(owner)
        roots = roots.map do |path|
          begin
            File.realpath(path)
          rescue SystemCallError
            path
          end
        end.uniq
        return if roots.empty?
        paths = []
        %w[state cache].each { |kind| paths.concat(Array(doc[kind])) }
        Array(doc['writes']).each do |write|
          paths << write['path'] if write.is_a?(Hash) && write['path'].is_a?(String)
        end
        paths.each do |rel|
          next unless rel.is_a?(String) && !rel.empty?
          path = rel.start_with?('/') ? rel : File.join(home, rel)
          real = begin
            File.realpath(path)
          rescue SystemCallError
            next
          end
          if roots.any? { |root| real == root || real.start_with?(root + '/') }
            raise UG::Error.new(77, 'service-confinement', 'data path inside verified package',
                                'keep agent data outside the verified package')
          end
        end
      end

      def writable_check!(entry, home)
        return true unless @role == 'agent'
        writable_layout!(entry, home)
        true
      end

      def primary_tool(entry, tools)
        name = tool_name(Array(entry['argv']).first)
        return name if name
        tools.length == 1 ? tools[0] : nil
      end

      def confinement_for(entry, home)
        return nil unless @role == 'agent'
        layout = writable_layout!(entry, home)
        tools = Array(entry['argv']).map { |arg| tool_name(arg) }.compact.uniq
        roots = (layout['state'] + layout['cache']).uniq
        sandbox = Confinement.check_sandbox!
        profile = Confinement.profile(home, roots)
        env = Confinement.redirect_env(home, layout, primary_tool(entry, tools))
        { 'sandbox' => sandbox, 'profile' => profile, 'env' => env }
      end

      def writable_protected_roots
        %w[config owner tools bin lib wish logs].map { |name| File.join(@root, name) }
      end

      def tool_name(arg)
        prefix = File.join(@root, 'tools') + '/'
        return nil unless arg.is_a?(String) && arg.start_with?(prefix)
        rest = arg[prefix.length..-1]
        name, child = rest.split('/', 2)
        return nil if name.nil? || name.empty? || child.nil? || child.empty?
        return nil unless /\A[a-z0-9][a-z0-9._-]{0,63}\z/.match?(name)
        name
      end

      def check_role!(entry)
        if entry['as'] != @role
          raise UG::Error.new(2, 'service-refused', 'this service runs in another account', 'ask the owner or the other account to run it')
        end
      end

      def check_enabled!(entry)
        unless entry['enabled'] == true
          raise UG::Error.new(2, 'service-refused', "service #{entry['name']} is off", "the owner runs: ug-switch --config <host.yml> on #{entry['name']}")
        end
      end

      def check_args!(entry, args)
        raise UG::Error.new(2, 'service-refused', 'too many arguments', 'use at most 50 short arguments') if args.length > 50
        allowed = Array(entry['allowed_args'])
        args.each do |arg|
          unless arg.is_a?(String) && PRINTABLE_RE =~ arg && arg.length <= 200
            raise UG::Error.new(2, 'service-refused', 'argument is not allowed', 'check the allowed arguments in services.yml')
          end
          ok = allowed.any? do |pat|
            begin
              Regexp.new("\\A(?:#{pat})\\z").match?(arg)
            rescue RegexpError
              false
            end
          end
          unless ok
            raise UG::Error.new(2, 'service-refused', 'argument is not allowed', 'check the allowed arguments in services.yml')
          end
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
            real = begin
              File.realpath(candidate)
            rescue SystemCallError
              candidate
            end
            pair = [File.expand_path(candidate), real]
            roots << pair unless roots.include?(pair)
          end
        end
        roots
      end

      def inside_release?(value, roots, home)
        return false unless value.is_a?(String) && !value.empty?
        return false if value.include?("\0") || value.start_with?('~')
        expanded = if value.start_with?('/')
                     File.expand_path(value)
                   else
                     File.expand_path(value, home)
                   end
        real = begin
          File.realpath(expanded)
        rescue SystemCallError, ArgumentError
          nil
        end
        roots.any? do |lex, root_real|
          next false unless expanded == lex || expanded.start_with?(lex + '/')
          real.nil? || real == root_real || real.start_with?(root_real + '/')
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
            if %w[env environment].include?(name) && value.is_a?(Hash)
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
        st = Services.lstat(path)
        return unless st && st.file? && !st.symlink? && st.size <= 1_048_576
        raw = File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.read(1_048_577) }.to_s
        return if raw.bytesize > 1_048_576
        text = raw.dup.force_encoding('UTF-8')
        return unless text.valid_encoding?
        doc = begin
          if text.lstrip.start_with?('{', '[')
            JSON.parse(text, max_nesting: 64)
          else
            YAML.safe_load(text, permitted_classes: [], permitted_symbols: [], aliases: false)
          end
        rescue StandardError
          begin
            YAML.safe_load(text, permitted_classes: [], permitted_symbols: [], aliases: false)
          rescue StandardError
            nil
          end
        end
        scan_native_settings!(doc, roots, home) if doc
      rescue SystemCallError
        nil
      end

      def path_like_token?(token)
        token.start_with?('/', '.', '~') || token.include?('/')
      end

      def check_env_value!(name, value, roots, home)
        return unless value.is_a?(String) && !value.empty?
        case name
        when 'PATH'
          value.split(':', -1).each do |part|
            next if part.empty? || SYSTEM_PATH_DIRS.include?(part)
            code_search_unsafe! unless inside_release?(part, roots, home)
          end
        when 'NODE_OPTIONS', 'RUBYOPT', 'PERL5OPT'
          tokens = begin
            Shellwords.shellsplit(value)
          rescue StandardError
            value.split(/\s+/)
          end
          expect_path = false
          tokens.each do |token|
            if expect_path
              code_search_unsafe! unless inside_release?(token, roots, home)
              expect_path = false
              next
            end
            if %w[-I -r --require --import --loader].include?(token)
              expect_path = true
              next
            end
            if token.start_with?('-I') && token.length > 2
              code_search_unsafe! unless inside_release?(token[2..-1], roots, home)
            elsif token.start_with?('--require=', '--loader=', '--import=')
              candidate = token.sub(/\A--(?:require|loader|import)=/, '')
              code_search_unsafe! unless inside_release?(candidate, roots, home)
            elsif path_like_token?(token)
              code_search_unsafe! unless inside_release?(token, roots, home)
            end
          end
        when 'LD_PRELOAD'
          value.split(/[\s:]+/).each do |token|
            next if token.empty?
            code_search_unsafe! unless inside_release?(token, roots, home)
          end
        when 'BASH_ENV', 'ENV'
          code_search_unsafe! unless inside_release?(value, roots, home)
        else
          value.split(':', -1).each do |part|
            next if part.empty?
            code_search_unsafe! unless inside_release?(part, roots, home)
          end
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

      def log_file(home)
        if @role == 'owner'
          File.join(@root, 'owner', 'log.jsonl')
        else
          File.join(home, LOG_PATH)
        end
      end

      def archived_tool_for(program)
        return nil unless program.is_a?(String)
        prefix = File.join(@root, 'tools') + '/'
        return nil unless program.start_with?(prefix)
        name = program[prefix.length..-1].split('/').first
        return nil unless name.is_a?(String) && NAME_RE.match?(name)
        marker = UG::Tools.tool_state_path(@root, name)
        st = Services.lstat(marker)
        return nil unless st && st.file? && !st.symlink? && st.size <= 4096
        raw = File.open(marker, File::RDONLY | File::NOFOLLOW) { |file| file.read(4097) }
        return nil unless raw.is_a?(String) && raw.bytesize <= 4096
        doc = JSON.parse(raw)
        doc.is_a?(Hash) && doc['state'] == 'archived' ? name : nil
      rescue SystemCallError, JSON::ParserError
        nil
      end

      def spawn_child(entry, home, env, argv, program, confine, opts)
        if confine
          command = [[confine['sandbox'], confine['sandbox']], '-p', confine['profile'], program, *argv.drop(1)]
          Process.spawn(env, *command, opts)
        else
          Process.spawn(env, [program, program], *argv.drop(1), opts)
        end
      rescue SystemCallError
        clear_pending(entry, home)
        raise UG::Error.new(2, 'service-start', 'the program could not be started', 'check the program path and permissions')
      end

      def wait_child(pid, limit)
        status = nil
        timed_out = false
        deadline = limit ? Process.clock_gettime(Process::CLOCK_MONOTONIC) + limit : nil
        loop do
          done, status = Process.waitpid2(pid, Process::WNOHANG)
          break if done
          if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            timed_out = true
            begin
              Process.kill('TERM', -pid)
            rescue StandardError
              nil
            end
            grace = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
            loop do
              done, status = Process.waitpid2(pid, Process::WNOHANG)
              break if done
              break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= grace
              sleep 0.05
            end
            break
          end
          sleep 0.05
        end
        [status, timed_out]
      end

      def execute(entry, extra, home, capture, job: false)
        with_service_lock(entry, home) do
          execute_locked(entry, extra, home, capture, job: job)
        end
      end

      def execute_locked(entry, extra, home, capture, job: false)
        started = Services.now_iso
        begin
          execute_attempt(entry, extra, home, capture, job, started)
        rescue UG::Error => e
          if job && !START_FAILURE_IGNORED_IDS.include?(e.id)
            record_start_failure(entry, home, started, e.code)
          end
          raise
        end
      end

      def lock_tool_writers(entry, argv, locks)
        names = argv.map { |arg| tool_name(arg) }.compact.uniq
        required = entry['requires']
        if required.is_a?(Hash)
          name = required['name']
          unless UG::Tools.valid_name?(name)
            raise UG::Error.new(78, 'service-settings', 'invalid required tool', 'run ug-sync')
          end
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
        if argv.empty? || !argv.all? { |a| a.is_a?(String) && PRINTABLE_RE =~ a }
          raise UG::Error.new(78, 'service-settings', 'the service command is missing or invalid', 'run ug-sync and try again')
        end
        argv = argv + extra
        program = argv[0]
        archived = archived_tool_for(program)
        if archived
          raise UG::Error.new(2, 'archived',
                              "the archived tool #{archived} cannot start; reactivate it before starting",
                              'reactivate the tool and try again')
        end
        raise UG::Error.new(2, 'service-start', 'the program could not be started', 'check the program path and permissions') unless File.file?(program) && File.executable?(program)
        locks = []
        argv = lock_tool_writers(entry, argv, locks)
        program = argv.first
        state = load_runner_state(entry, home)
        ensure_no_pending!(entry, state)
        state = clear_or_refuse_crash!(entry, home, state)
        decision = schedule_decision(entry, state, Time.now.utc)
        if decision && decision['run'] == false
          skip_state = state.merge(decision['updates'])
          skip_state['format'] = FORMAT
          skip_state['name'] = entry['name']
          write_runner_state(entry, home, skip_state)
          missed = decision['updates']['missed'].to_i
          unless decision['quiet']
            Services.append_log(log_file(home), entry['name'], 'info',
                                "service #{entry['name']} skipped #{missed} missed scheduled runs",
                                (state['runs'].is_a?(Integer) ? state['runs'] : 0).to_s)
          end
          return { 'runner_exit' => 0, 'child_exit' => 0, 'stdout' => '', 'stderr' => '', 'timed_out' => false, 'skipped' => true }
        end
        guard_check!(entry)
        confine = confinement_for(entry, home)
        limit = entry['limit'].is_a?(Integer) ? entry['limit'] : nil
        env = { 'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME' => home, 'LC_ALL' => 'C', 'LANG' => 'C' }
        if entry['env'].is_a?(Hash)
          entry['env'].each do |key, value|
            next unless key.is_a?(String) && /\A[A-Za-z_][A-Za-z0-9_]*\z/.match?(key)
            next unless value.is_a?(String) && PRINTABLE_RE =~ value
            env[key] = value
          end
        end
        env = env.merge(confine['env']) if confine
        check_launch_code_search!(entry, argv, env, home)
        dir = Dir.mktmpdir('ug-run.') if capture
        out_path = capture ? File.join(dir, 'out') : nil
        err_path = capture ? File.join(dir, 'err') : nil
        pending = record_intent(entry, home, started, decision ? decision['updates'] : nil)
        if pending
          env['UG_RUN_ACTION'] = pending['id']
          env['UG_RUN_GENERATION'] = pending['generation'].to_s
        end
        if decision && decision['updates']['missed'].to_i > 0
          Services.append_log(log_file(home), entry['name'], 'info',
                              "service #{entry['name']} coalesced #{decision['updates']['missed']} missed scheduled runs",
                              (state['runs'].is_a?(Integer) ? state['runs'] + 1 : 1).to_s)
        end
        opts = { chdir: home, pgroup: true, unsetenv_others: true }
        opts[:in] = File::NULL if job
        if capture
          opts[:out] = out_path
          opts[:err] = err_path
        else
          opts[:out] = STDOUT
          opts[:err] = STDERR
        end
        pid = nil
        status = nil
        timed_out = false
        begin
          pid = spawn_child(entry, home, env, argv, program, confine, opts)
          record_start(entry, home, started) if entry['when_kind'] == 'always'
          status, timed_out = wait_child(pid, limit)
        ensure
          if pid
            begin
              Process.kill('KILL', -pid)
            rescue StandardError
              nil
            end
            begin
              Process.waitpid(pid)
            rescue StandardError
              nil
            end
          end
        end
        child_exit = if timed_out
                       124
                     elsif status && status.exitstatus
                       status.exitstatus
                     elsif status && status.termsig
                       128 + status.termsig
                     else
                       1
                     end
        out_text = capture ? File.binread(out_path, 1_048_576).to_s.force_encoding('UTF-8').scrub(' ') : ''
        err_text = capture ? File.binread(err_path, 1_048_576).to_s.force_encoding('UTF-8').scrub(' ') : ''
        signaled = !!(status && status.termsig)
        record_state(entry, home, started, child_exit, timed_out, limit, signaled: signaled)
        { 'runner_exit' => timed_out ? 124 : 0, 'child_exit' => child_exit, 'stdout' => out_text, 'stderr' => err_text, 'timed_out' => timed_out }
      ensure
        locks&.each(&:close)
        FileUtils.rm_rf(dir) if defined?(dir) && dir && File.directory?(dir)
      end

      START_FAILURE_IGNORED_IDS = %w[
        service-busy effect-uncertain crash-loop service-backoff service-state service-unsafe service-refused
      ].freeze
      CRASH_LIMIT = 3
      CRASH_BACKOFF = [5, 10].freeze
      RAPID_EXIT_SECONDS = 10
      RECONCILE_ACTION = 'reconcile receiver evidence before retrying'.freeze
      CRASH_MESSAGE = 'crash loop: restarts stopped'.freeze
      CRASH_ACTION = 'stop restarting, inspect the crash cause and repair before retrying'.freeze

      def with_service_lock(entry, home)
        name = entry['name']
        sdir = File.join(home, STATE_DIR)
        FileUtils.mkdir_p(sdir, mode: 0o700)
        path = File.join(sdir, "#{name}.lock")
        st = Services.lstat(path)
        if st && (st.symlink? || !st.file? || st.uid != Process.uid || (st.mode & 0o022) != 0)
          raise UG::Error.new(77, 'service-unsafe', 'the service lock file is not safe', 'check the service state folder')
        end
        file = File.open(path, File::RDWR | File::CREAT | File::NOFOLLOW, 0o600)
        begin
          fst = file.stat
          if !fst.file? || fst.uid != Process.uid || (fst.mode & 0o022) != 0
            raise UG::Error.new(77, 'service-unsafe', 'the service lock file is not safe', 'check the service state folder')
          end
          unless file.flock(File::LOCK_EX | File::LOCK_NB)
            raise UG::Error.new(75, 'service-busy', "service #{name} is busy: already running", 'wait for the running service to finish and try again')
          end
          yield
        ensure
          begin
            file.close
          rescue StandardError
            nil
          end
        end
      end

      def load_runner_state(entry, home)
        name = entry['name']
        path = File.join(home, STATE_DIR, "#{name}.json")
        st = Services.lstat(path)
        return {} unless st
        unless st.file? && !st.symlink? && st.size <= 65_536 &&
               st.uid == Process.uid && (st.mode & 0o022) == 0
          raise UG::Error.new(77, 'service-state', 'the service state file is not safe', 'check the service state folder')
        end
        raw = File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.read(65_537) }
        unless raw && raw.bytesize <= 65_536
          raise UG::Error.new(77, 'service-state', 'the service state file is unreadable', 'check the service state folder')
        end
        doc = JSON.parse(raw)
        unless doc.is_a?(Hash) && (doc['name'].nil? || doc['name'] == name) &&
               (doc['format'].nil? || doc['format'] == FORMAT)
          raise UG::Error.new(77, 'service-state', 'the service state file is unreadable', 'check the service state folder')
        end
        doc
      rescue UG::Error
        raise
      rescue StandardError
        raise UG::Error.new(77, 'service-state', 'the service state file is unreadable', 'check the service state folder')
      end

      def write_runner_state(entry, home, state)
        name = entry['name']
        sdir = File.join(home, STATE_DIR)
        FileUtils.mkdir_p(sdir, mode: 0o700)
        path = File.join(sdir, "#{name}.json")
        st = Services.lstat(path)
        if st && (st.symlink? || !st.file? || st.uid != Process.uid || (st.mode & 0o022) != 0)
          raise UG::Error.new(77, 'service-state', 'the service state file is not safe', 'check the service state folder')
        end
        Services.atomic_write(path, JSON.generate(state) + "\n", 0o600)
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

      def parse_iso_time(value)
        return nil unless value.is_a?(String) && !value.empty?
        Time.iso8601(value).utc
      rescue StandardError
        nil
      end

      def definition_digest(entry)
        value = entry['definition_digest']
        return value if value.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(value)
        fields = %w[name as when_kind interval calendar argv paths limit allowed_args requires route upstream env missed].sort
        data = fields.map { |key| [key, entry[key]] }.reject { |_key, value| value.nil? }
        job = entry['job_digest']
        payload = if entry['when_kind'] == 'always' && job.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(job)
                    { 'definition' => data, 'job' => job }
                  else
                    data
                  end
        Digest::SHA256.hexdigest(JSON.generate(payload))
      end

      def clear_or_refuse_crash!(entry, home, state)
        return state unless entry['when_kind'] == 'always'
        if state['crash_loop'] == true
          if state['definition'].is_a?(String) && state['definition'] != definition_digest(entry)
            cleared = state.dup
            %w[crash_loop unready cause restart_after rapid_exits failures].each { |key| cleared.delete(key) }
            write_runner_state(entry, home, cleared)
            return cleared
          end
          raise UG::Error.new(77, 'crash-loop', CRASH_MESSAGE, CRASH_ACTION)
        end
        at = parse_iso_time(state['restart_after'])
        if at && Time.now.utc < at
          raise UG::Error.new(75, 'service-backoff', "service #{entry['name']} is waiting to retry", 'wait for the retry backoff before starting it again')
        end
        state
      end

      def next_calendar_occurrence(calendar, from)
        hour, minute = calendar
        local = from.getlocal
        date = Date.new(local.year, local.month, local.day)
        candidate = Time.local(date.year, date.month, date.day, hour, minute, 0)
        while candidate <= from
          date += 1
          candidate = Time.local(date.year, date.month, date.day, hour, minute, 0)
        end
        candidate.utc
      end

      def previous_calendar_occurrence(calendar, from)
        hour, minute = calendar
        local = from.getlocal
        date = Date.new(local.year, local.month, local.day)
        candidate = Time.local(date.year, date.month, date.day, hour, minute, 0)
        while candidate > from
          date -= 1
          candidate = Time.local(date.year, date.month, date.day, hour, minute, 0)
        end
        candidate.utc
      end

      def next_schedule_time(entry, now)
        if entry['when_kind'] == 'every'
          Time.at(now.to_f.floor + entry['interval'].to_i).utc
        else
          next_calendar_occurrence(entry['calendar'], now)
        end
      end

      def schedule_signature(entry)
        if entry['when_kind'] == 'every'
          "every:#{entry['interval']}"
        else
          calendar = entry['calendar']
          "at:#{calendar[0]}:#{calendar[1]}"
        end
      end

      def schedule_decision(entry, state, now)
        kind = entry['when_kind']
        return nil unless %w[every at].include?(kind)
        if kind == 'every'
          interval = entry['interval']
          return nil unless interval.is_a?(Integer) && interval.between?(1, 86_400)
          step = interval.to_f
        else
          calendar = entry['calendar']
          return nil unless calendar.is_a?(Array) && calendar.length == 2 &&
                            calendar[0].is_a?(Integer) && calendar[0].between?(0, 23) &&
                            calendar[1].is_a?(Integer) && calendar[1].between?(0, 59)
        end
        now = Time.at(now.to_f.floor).utc if kind == 'every'
        policy = %w[skip coalesce].include?(entry['missed']) ? entry['missed'] : 'skip'
        total = state['missed_total'].is_a?(Integer) ? state['missed_total'] : 0
        signature = schedule_signature(entry)
        base = { 'missed_policy' => policy, 'schedule' => signature }
        prev = state['schedule'] == signature ? parse_iso_time(state['next_run']) : nil
        prev = Time.at(prev.to_f.floor).utc if prev && kind == 'every'
        if prev.nil?
          if kind == 'at'
            previous = previous_calendar_occurrence(entry['calendar'], now)
            if previous && (now - previous) < 60.0
              next_at = next_calendar_occurrence(entry['calendar'], previous)
              return { 'run' => true, 'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => Services.iso(next_at)) }
            end
            next_at = next_schedule_time(entry, now)
            return { 'run' => false, 'quiet' => true,
                     'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => Services.iso(next_at)) }
          end
          next_at = next_schedule_time(entry, now)
          return { 'run' => true, 'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => Services.iso(next_at)) }
        end
        if now < prev
          if state['missed'].to_i > 0
            return { 'run' => false, 'quiet' => true, 'updates' => base.merge('missed' => state['missed'].to_i, 'missed_total' => total, 'next_run' => state['next_run']) }
          end
          if kind == 'every'
            early_grace = [30.0, step * 0.25].min
            if prev - now <= early_grace
              next_at = Time.at(prev.to_f + step).utc
              return { 'run' => true, 'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => Services.iso(next_at)) }
            end
          end
          return { 'run' => false, 'quiet' => true, 'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => state['next_run']) }
        end
        if kind == 'every'
          due = ((now - prev) / step).floor + 1
          latest = prev + (due - 1) * step
          grace = [30.0, step * 0.25].min
        else
          due = 0
          latest = prev
          cur = prev
          guard = 0
          while cur <= now && guard < 10_000
            due += 1
            latest = cur
            cur = next_calendar_occurrence(entry['calendar'], cur)
            guard += 1
          end
          grace = 60.0
        end
        near = kind == 'at' ? (now - latest) < grace : (now - latest) <= grace
        missed = near ? due - 1 : due
        missed = 0 if missed < 0
        if missed > 0
          new_total = total + missed
          if near
            next_at = if kind == 'every'
                        Time.at(latest.to_f + step).utc
                      else
                        next_calendar_occurrence(entry['calendar'], latest)
                      end
            return { 'run' => true, 'updates' => base.merge('missed' => missed, 'missed_total' => new_total, 'next_run' => Services.iso(next_at)) }
          end
          if policy == 'skip'
            next_at = next_schedule_time(entry, now)
            return { 'run' => false, 'updates' => base.merge('missed' => missed, 'missed_total' => new_total, 'next_run' => Services.iso(next_at)) }
          end
          next_at = next_schedule_time(entry, now)
          return { 'run' => true, 'updates' => base.merge('missed' => missed, 'missed_total' => new_total, 'next_run' => Services.iso(next_at)) }
        end
        next_at = if kind == 'every'
                    Time.at(latest.to_f + step).utc
                  else
                    next_calendar_occurrence(entry['calendar'], latest)
                  end
        { 'run' => true, 'updates' => base.merge('missed' => 0, 'missed_total' => total, 'next_run' => Services.iso(next_at)) }
      end

      def record_intent(entry, home, started, schedule_updates = nil)
        name = entry['name']
        prev = load_runner_state(entry, home)
        attempts = prev['attempts'].is_a?(Integer) ? prev['attempts'] + 1 : 1
        id = SecureRandom.hex(16)
        state = prev.dup
        state['format'] = FORMAT
        state['name'] = name
        state['commit'] = entry['commit']
        state['last_start'] = started
        state['last_end'] = prev['last_end'] if prev['last_end'].is_a?(String)
        state['last_exit'] = prev['last_exit'] if prev['last_exit'].is_a?(Integer)
        state['timeout'] = prev['timeout'] == true
        state['limit'] = entry['limit']
        state['runs'] = prev['runs'].is_a?(Integer) ? prev['runs'] : 0
        state['failures'] = prev['failures'].is_a?(Integer) ? prev['failures'] : 0
        state['start_failed'] = false
        state['attempts'] = attempts
        state['definition'] = definition_digest(entry)
        if entry['when_kind'] == 'always'
          state.delete('pending')
          schedule_updates.each { |key, value| state[key] = value } if schedule_updates.is_a?(Hash)
          write_runner_state(entry, home, state)
          return nil
        end
        generation = prev['generation'].is_a?(Integer) ? prev['generation'] + 1 : 1
        state['generation'] = generation
        state['pending'] = {
          'state' => 'uncertain', 'id' => id, 'attempt' => attempts, 'generation' => generation,
          'started' => started, 'effect' => "service #{name} started work", 'next' => RECONCILE_ACTION
        }
        schedule_updates.each { |key, value| state[key] = value } if schedule_updates.is_a?(Hash)
        write_runner_state(entry, home, state)
        { 'id' => id, 'generation' => generation }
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

      def owner_uid
        account = @manifest.is_a?(Hash) && @manifest['account'].is_a?(Hash) ? @manifest['account'] : {}
        name = account['owner'].to_s
        return nil if name.empty?
        pw = Etc.getpwnam(name)
        pw && pw.uid.is_a?(Integer) ? pw.uid : nil
      rescue StandardError
        nil
      end

      def read_receipt(entry, pending)
        name = entry['name']
        owner = owner_uid
        unless owner
          raise UG::Error.new(77, 'service-unsafe', 'the receipt owner account is unknown', 'check the account settings')
        end
        agent = entry['as'] != 'owner'
        root_path = File.expand_path(@root)
        root_st = Services.lstat(root_path)
        unless root_st && root_st.directory? && !root_st.symlink? &&
               (root_st.uid == 0 || root_st.uid == owner) && (root_st.mode & 0o022) == 0
          raise UG::Error.new(77, 'service-unsafe', 'the protected root is not trusted for receipts', 'fix the protected folder ownership and modes')
        end
        cur = root_path
        parts = agent ? %w[config receipts] : %w[owner receipts]
        parts.each do |part|
          cur = File.join(cur, part)
          st = Services.lstat(cur)
          unless st
            raise UG::Error.new(76, 'effect-uncertain', 'effect uncertain', RECONCILE_ACTION)
          end
          unless st.directory? && !st.symlink? &&
                 (st.uid == 0 || st.uid == owner) && (st.mode & 0o022) == 0
            raise UG::Error.new(77, 'service-unsafe', 'the receipt folder is not trusted', 'fix the receipt folder ownership and modes')
          end
          if !agent && (st.mode & 0o077) != 0
            raise UG::Error.new(77, 'service-unsafe', 'the owner receipt folder is not owner-only', 'restrict the receipt folder to the owner')
          end
        end
        path = File.join(cur, "#{name}.receipt.json")
        st = Services.lstat(path)
        unless st
          raise UG::Error.new(76, 'effect-uncertain', 'effect uncertain', RECONCILE_ACTION)
        end
        unless st.file? && !st.symlink? && st.nlink == 1 &&
               (st.uid == owner || st.uid == 0) && (st.mode & 0o022) == 0 && st.size <= 4096
          raise UG::Error.new(77, 'service-unsafe', 'the receipt is not a trusted plain owner file', 'write one plain receipt file owned by the account owner')
        end
        if !agent && (st.mode & 0o077) != 0
          raise UG::Error.new(77, 'service-unsafe', 'the owner receipt is not owner-only', 'restrict the receipt file to the owner')
        end
        begin
          real = File.realpath(path)
          real_root = File.realpath(root_path)
        rescue StandardError
          raise UG::Error.new(76, 'effect-uncertain', 'effect uncertain', RECONCILE_ACTION)
        end
        unless real.start_with?(real_root + '/')
          raise UG::Error.new(77, 'service-unsafe', 'the receipt is outside the protected root', 'place the receipt in its fixed trusted folder')
        end
        raw = begin
          File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
            fst = file.stat
            unless fst.file? && fst.nlink == 1 &&
                   (fst.uid == owner || fst.uid == 0) && (fst.mode & 0o022) == 0 &&
                   fst.size <= 4096 && fst.ino == st.ino && fst.dev == st.dev
              raise UG::Error.new(77, 'service-unsafe', 'the receipt changed while reading',
                                  'write one plain receipt file owned by the account owner')
            end
            if !agent && (fst.mode & 0o077) != 0
              raise UG::Error.new(77, 'service-unsafe', 'the owner receipt is not owner-only',
                                  'restrict the receipt file to the owner')
            end
            file.read(4097)
          end
        rescue UG::Error
          raise
        rescue SystemCallError, IOError
          raise UG::Error.new(76, 'effect-uncertain', 'effect uncertain', RECONCILE_ACTION)
        end
        unless raw && raw.bytesize <= 4096
          raise UG::Error.new(76, 'effect-uncertain', 'effect uncertain', RECONCILE_ACTION)
        end
        doc = begin
          JSON.parse(raw)
        rescue JSON::ParserError, EncodingError
          raise UG::Error.new(76, 'effect-uncertain', 'effect uncertain', RECONCILE_ACTION)
        end
        fields = %w[format service action generation outcome]
        unless doc.is_a?(Hash) && doc.keys.sort == fields.sort &&
               doc['format'] == FORMAT && doc['service'] == name &&
               doc['action'] == pending['id'] && doc['generation'] == pending['generation'] &&
               %w[confirmed absent].include?(doc['outcome'])
          raise UG::Error.new(76, 'effect-uncertain', 'effect uncertain', RECONCILE_ACTION)
        end
        doc['outcome']
      end

      def reconcile(entry, home)
        name = entry['name']
        state = load_runner_state(entry, home)
        pending = state['pending']
        unless pending.is_a?(Hash) && pending['id'].is_a?(String) && !pending['id'].empty? &&
               pending['generation'].is_a?(Integer)
          raise UG::Error.new(2, 'service-refused', "service #{name} has no uncertain effect to reconcile", 'nothing to reconcile')
        end
        outcome = read_receipt(entry, pending)
        state = state.dup
        state.delete('pending')
        state['last_reconcile'] = outcome
        if outcome == 'confirmed'
          state['last_end'] = Services.now_iso
          state['last_exit'] = 0
          state['timeout'] = false
          state['start_failed'] = false
          state['failures'] = 0
          unless %w[timeout signal].include?(pending['reason'])
            state['runs'] = state['runs'].is_a?(Integer) ? state['runs'] + 1 : 1
          end
          write_runner_state(entry, home, state)
          Services.append_log(log_file(home), name, 'info',
                              "service #{name} confirmed the pending effect after restart", state['runs'].to_s)
        else
          write_runner_state(entry, home, state)
          Services.append_log(log_file(home), name, 'warning',
                              "service #{name} proved the pending effect absent; retry allowed",
                              (state['runs'].is_a?(Integer) ? state['runs'] : 0).to_s)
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

      def record_start(entry, home, started)
        name = entry['name']
        prev = load_runner_state(entry, home)
        state = prev.dup
        state['format'] = FORMAT
        state['name'] = name
        state['commit'] = entry['commit']
        state['last_start'] = started
        state['last_end'] = prev['last_end'].is_a?(String) ? prev['last_end'] : nil
        state['last_exit'] = prev['last_exit'].is_a?(Integer) ? prev['last_exit'] : nil
        state['timeout'] = prev['timeout'] == true
        state['limit'] = entry['limit']
        state['runs'] = prev['runs'].is_a?(Integer) ? prev['runs'] : 0
        state['failures'] = prev['failures'].is_a?(Integer) ? prev['failures'] : 0
        state['start_failed'] = false
        state['start_pid'] = Process.pid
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
        state = prev.dup
        state['format'] = FORMAT
        state['name'] = name
        state['commit'] = entry['commit']
        state['last_start'] = started
        state['timeout'] = timed_out
        state['limit'] = limit
        state['runs'] = runs
        state['failures'] = failures
        state['start_failed'] = start_failed
        state['definition'] = definition_digest(entry)
        uncertain = entry['when_kind'] != 'always' && !start_failed && (timed_out || signaled)
        if uncertain
          pending = prev['pending'].is_a?(Hash) ? prev['pending'].dup : nil
          if pending
            pending['reason'] = timed_out ? 'timeout' : 'signal'
            pending['exit'] = code
            pending['next'] = RECONCILE_ACTION
            state['pending'] = pending
          end
          state['last_end'] = prev['last_end'] if prev['last_end'].is_a?(String)
          state['last_exit'] = prev['last_exit'] if prev['last_exit'].is_a?(Integer)
          write_runner_state(entry, home, state)
          level = timed_out ? 'warning' : 'error'
          text = timed_out ? "service #{name} timed out" : "service #{name} exited #{code}"
          Services.append_log(log_file(home), name, level, text, runs.to_s)
          return true
        end
        state['last_end'] = Services.now_iso
        state['last_exit'] = code
        state.delete('pending')
        if entry['when_kind'] == 'always' && !start_failed
          started_at = parse_iso_time(started)
          elapsed = started_at ? now - started_at : 0.0
          rapid = prev['rapid_exits'].is_a?(Integer) ? prev['rapid_exits'] : 0
          rapid = elapsed <= RAPID_EXIT_SECONDS ? rapid + 1 : 0
          state['rapid_exits'] = rapid
          if code == 0 && rapid >= CRASH_LIMIT
            failures = 0
            state['failures'] = 0
          end
          if code != 0 || rapid >= CRASH_LIMIT
            if failures >= CRASH_LIMIT || rapid >= CRASH_LIMIT
              state['crash_loop'] = true
              state['unready'] = true
              state['cause'] = "service exited immediately after each start (exit #{code})"
              state.delete('restart_after')
            else
              level = [failures, rapid].max
              index = level - 1
              index = 0 if index < 0
              index = CRASH_BACKOFF.length - 1 if index >= CRASH_BACKOFF.length
              delay = CRASH_BACKOFF[index]
              state['restart_after'] = Services.iso(now + delay)
              state.delete('crash_loop')
              state.delete('unready')
              state.delete('cause')
            end
          else
            state.delete('crash_loop')
            state.delete('unready')
            state.delete('cause')
            state.delete('restart_after')
          end
        end
        write_runner_state(entry, home, state)
        level = code == 0 ? 'info' : (timed_out ? 'warning' : 'error')
        text = if start_failed
                 "service #{name} did not start (exit #{code})"
               elsif timed_out
                 "service #{name} timed out"
               elsif code == 0
                 "service #{name} exited 0"
               else
                 "service #{name} exited #{code}"
               end
        Services.append_log(log_file(home), name, level, text, runs.to_s)
        true
      rescue StandardError
        nil
      end
    end
  end
end
