require 'digest'
require 'json'
require_relative 'files'
require_relative 'paths'

module UG
  module Snapshot
    MAX_STATE = 4 * 1024 * 1024
    MAX_PAIR_JSON = 8 * 1024 * 1024
    MAX_FILE = 64 * 1024 * 1024
    MAX_TOOL_FILE = 512 * 1024 * 1024
    MAX_TOTAL = 1024 * 1024 * 1024
    READ_CHUNK = 65_536
    JOURNAL_RE = /-(?:journal|wal|shm)\z/.freeze
    MASTER_JOURNAL_RE = /-mj [0-9A-Fa-f]{8}\z/.freeze
    VERSION_RE = /\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/.freeze
    ENTRY_MODE = ->(entry) { entry['mode'] }.freeze

    def sha256_file(path, max_bytes: MAX_FILE)
      error = lambda do |reason, at, _st|
        raise unsafe!("#{at} is too large", 'use a smaller data set') if reason == :large
        raise unsafe!("snapshot verification: #{at} changed while reading", 'keep the live pair and retry')
      end
      Paths.checked_stream(path, max_bytes: max_bytes, error: error).last
    end

    def ensure_no_data_executable!(st, rel)
      return unless st.file?
      raise unsafe!("executable in data boundary: #{rel}") if (st.mode & 0o111) != 0
    end

    def ensure_no_open_journal!(st, rel, name)
      return unless st.file? && st.size > 0
      sidecar = JOURNAL_RE.match?(name) || MASTER_JOURNAL_RE.match?(name)
      return unless sidecar
      raise UG::Error.new(2, 'consistent',
                          "consistent: #{rel} is an open journal; stop writers and retake the snapshot",
                          'stop writers and retake the snapshot')
    end

    def entry_for(path, rel, st, max_bytes: MAX_FILE)
      size = st.file? ? st.size : 0
      raise unsafe!("#{rel} is too large", 'use a smaller data set') if size > max_bytes
      sha = st.file? ? sha256_file(path, max_bytes: max_bytes) : nil
      {
        'path' => rel,
        'type' => st.directory? ? 'dir' : 'file',
        'size' => size,
        'mode' => st.mode & 0o7777,
        'uid' => st.uid,
        'gid' => st.gid,
        'sha256' => sha
      }
    end

    def digest_entries(entries)
      Digest::SHA256.hexdigest(JSON.generate(entries))
    end

    def content_entries(entries)
      entries.map { |e| e.slice('path', 'type', 'size', 'sha256') }
    end

    def checked_account_entries(entries, roots)
      total = 0
      valid = entries.is_a?(Array) && entries.all? do |entry|
        path = entry.is_a?(Hash) && entry['path']
        next false unless Paths.plain_relative?(path) && roots.any? { |root| path == root || path.start_with?(root + '/') }
        size = entry.is_a?(Hash) && entry['size']
        next false unless size.is_a?(Integer) && size.between?(0, MAX_FILE)
        total += size
        next false if total > MAX_TOTAL
        (entry['type'] == 'dir' && size.zero? && entry['sha256'].nil?) ||
          (entry['type'] == 'file' && entry['sha256'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(entry['sha256']))
      end
      raise unsafe!('the account helper returned an invalid data boundary') unless valid
      entries
    end

    def walk_home_entries(rel_paths)
      return walk_data_entries(@home, rel_paths, false) if account_context?
      checked_account_entries(run_as_account { walk_data_entries(@home, rel_paths, false) }, rel_paths)
    end

    def walk_home_entries_in!(base, rel_paths)
      return walk_data_entries(base, rel_paths, true) if account_context?
      checked_account_entries(run_as_account { walk_data_entries(base, rel_paths, true) }, rel_paths)
    end

    def check_data_node!(st, rel, where, owner_text, hard_text)
      raise unsafe!("symlink in the #{where} at #{rel}; replace it with a real path") if st.symlink?
      raise unsafe!("#{rel} is not a plain file or folder") unless st.directory? || st.file?
      raise unsafe!("#{rel} #{owner_text}") unless st.uid == @account_uid
      return unless st.file?
      raise unsafe!("#{rel} #{hard_text}") if st.nlink > 1
      ensure_no_data_executable!(st, rel)
      ensure_no_open_journal!(st, rel, File.basename(rel))
      nil
    end

    def walk_data_entries(base, rel_paths, trial)
      where = trial ? 'trial data' : 'data boundary'
      owner_text = trial ? 'in the trial data must belong to the tool account' : 'must belong to the tool account'
      hard_text = trial ? 'is a hard link in the trial data' : 'is a hard link'
      nested_owner = trial ? 'in the trial folder must belong to the tool account' : owner_text
      nested_hard = trial ? 'is a hard link in the trial folder' : hard_text
      entries = []
      total = 0
      add_size = lambda do |size|
        total += size
        raise unsafe!('the data set is too large', 'use a smaller data set') if total > MAX_TOTAL
      end
      rel_paths.sort.each do |rel|
        check_home_paths!(rel) unless trial
        abs = File.join(base, rel)
        st = Files.lstat(abs)
        next unless st
        check_data_node!(st, rel, where, owner_text, hard_text)
        add_size.call(st.size) if st.file?
        entries << entry_for(abs, rel, st)
        next unless st.directory?
        error = lambda do |reason, path, _st|
          child = "#{rel}/#{path.delete_prefix("#{abs}/")}"
          raise unsafe!("symlink in the #{where} at #{child}; replace it with a real path") if reason == :link
          raise Errno::ENOENT, path if reason == :missing
          raise unsafe!("#{child} is not a plain file or folder")
        end
        validate = lambda do |child_rel, _path, child_st|
          check_data_node!(child_st, "#{rel}/#{child_rel}", where, nested_owner, nested_hard)
          add_size.call(child_st.size) if child_st.file?
          nil
        end
        Paths.walk(abs, validate: validate, error: error) do |child_rel, path, child_st|
          entries << entry_for(path, "#{rel}/#{child_rel}", child_st)
        end
      end
      entries.sort_by { |e| e['path'] }
    end

    def scan_entries(root, max_bytes:, hardlink: false, validate: nil, error: nil)
      entries = []
      Paths.walk(root, hardlink: hardlink, validate: validate, error: error) do |rel, path, st|
        entries << entry_for(path, rel, st, max_bytes: max_bytes)
      end
      entries.sort_by { |e| e['path'] }
    end

    def tree_entries!(root, max_bytes: MAX_FILE)
      rst = Files.lstat(root)
      raise snapshot_bad!("snapshot verification: #{root} is missing", 77) unless rst
      raise snapshot_bad!("snapshot verification: #{root} is not a plain folder", 77) unless rst.directory? && !rst.symlink?
      error = lambda do |reason, path, _st|
        rel = path.delete_prefix("#{root}/")
        raise snapshot_bad!("snapshot verification: #{rel} is a link", 77) if reason == :link
        raise unsafe!("the protected pair contains the hard link #{rel}") if reason == :hardlink
        raise Errno::ENOENT, path if reason == :missing
        raise snapshot_bad!("snapshot verification: #{rel} is a special file", 77)
      end
      scan_entries(root, max_bytes: max_bytes, hardlink: true, error: error)
    end

    def tool_entries_for(version, tool_name = @tool)
      dir = File.join(@root, 'tools', tool_name, version)
      protected_folder!(dir, "#{dir} is not a protected version folder")
      owner = @root_mode ? 'root' : 'its owner'
      validate = lambda do |rel, _path, st|
        raise unsafe!("#{rel} is not protected from group or others") if (st.mode & 0o022) != 0
        raise unsafe!("#{rel} must belong to #{owner}") unless st.uid == trusted_uid
        raise unsafe!("the tool version contains the hard link #{rel}") if st.file? && st.nlink > 1
        nil
      end
      error = lambda do |reason, path, _st|
        rel = path.delete_prefix("#{dir}/")
        raise unsafe!("the tool version contains the link #{rel}") if reason == :link
        raise unsafe!("the tool version is missing #{rel}") if reason == :missing
        raise unsafe!("the tool version contains the special file #{rel}")
      end
      scan_entries(dir, max_bytes: MAX_TOOL_FILE, validate: validate, error: error)
    end

    def data_tree_entries!(root, entries)
      recorded = {}
      ancestors = {}
      entries.each do |entry|
        path = entry['path'].to_s
        recorded[path] = true
        parts = path.split('/')
        (1...parts.length).each { |i| ancestors[parts[0...i].join('/')] = true }
      end
      skip = ancestors.reject { |path, _| recorded[path] }.keys
      tree_entries!(root).reject { |entry| skip.include?(entry['path']) }
    end

    def pair_digest_for(record)
      fields = %w[
        tool version tool_digest data_digest config_commit dependencies
        external_plan_digest access tool_entries data_entries stateless
      ]
      Digest::SHA256.hexdigest(JSON.generate(fields.map { |key| record[key] }))
    end

    def pair_path(slot, tool_name)
      File.join(pairs_dir, tool_name, slot)
    end

    def pair_bad!(slot, detail)
      raise snapshot_bad!("snapshot verification: pair #{slot} #{detail}", 77)
    end

    def verify_pair!(slot, tool_name)
      dir = pair_path(slot, tool_name)
      pair_bad!(slot, 'is missing') unless Files.lstat(dir)
      dst = File.lstat(dir)
      pair_bad!(slot, 'is not a plain folder') unless dst.directory? && !dst.symlink?
      jpath = File.join(dir, 'pair.json')
      raw = Files.read(jpath, MAX_PAIR_JSON)
      pair_bad!(slot, 'has no readable manifest') if raw.nil?
      record = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        pair_bad!(slot, 'manifest is not valid JSON')
      end
      valid = record.is_a?(Hash) && record['format'] == 1 && record['tool'] == tool_name &&
              record['version'].is_a?(String) && VERSION_RE.match?(record['version']) &&
              record['tool_entries'].is_a?(Array) && record['data_entries'].is_a?(Array) &&
              record['tool_digest'].is_a?(String) && record['data_digest'].is_a?(String) &&
              record['pair_digest'].is_a?(String)
      pair_bad!(slot, 'manifest is incomplete') unless valid
      pair_bad!(slot, 'manifest digest does not match') unless record['pair_digest'] == pair_digest_for(record)
      unless record['tool_digest'] == digest_entries(record['tool_entries']) &&
             record['data_digest'] == digest_entries(record['data_entries'])
        pair_bad!(slot, 'record digest does not match')
      end
      tool_actual = tree_entries!(File.join(dir, 'tool'), max_bytes: MAX_TOOL_FILE)
      data_actual = data_tree_entries!(File.join(dir, 'data'), record['data_entries'])
      unless content_entries(tool_actual) == content_entries(record['tool_entries']) &&
             content_entries(data_actual) == content_entries(record['data_entries'])
        raise snapshot_bad!("snapshot verification: pair #{slot} does not match its manifest", 77)
      end
      record
    end

    def seal_tree!(root)
      entries = []
      Paths.walk(root) { |_rel, path, st| entries << [path, st] }
      entries.reverse_each do |path, st|
        File.chmod(st.directory? ? 0o500 : ((st.mode & 0o111) != 0 ? 0o500 : 0o400), path)
      end
      File.chmod(0o500, root)
    end

    def dir_size(dir)
      error = lambda do |reason, path, _st|
        raise unsafe!("symlink in the data boundary at #{path}; replace it with a real path") if reason == :link
        raise unsafe!("#{path} is not a plain file or folder")
      end
      total = 0
      Paths.walk(dir, error: error) { |_rel, _path, st| total += st.size if st.file? }
      total
    end

    def check_space!(decls, tool, version)
      measure = lambda do
        decls[:rel_paths].sum do |rel|
          abs = File.join(@home, rel)
          st = Files.lstat(abs)
          st ? (st.directory? ? dir_size(abs) : st.size) : 0
        end
      end
      need = 4096
      need += account_context? ? measure.call : run_as_account { measure.call } unless decls[:stateless]
      cdir = File.join(@root, 'tools', tool, version)
      cst = Files.lstat(cdir)
      need += cst.directory? ? dir_size(cdir) : 0
      need *= 2
      free = @free_override.nil? ? Files.available_bytes(@root) : @free_override
      if free.nil? || free < need
        raise UG::Error.new(1, 'recovery-space',
                            "recovery space: #{need} bytes are needed but only #{free || 'an unknown number'} are available",
                            'free space and retry')
      end
    end

    def verify_live_matches_accepted!(tool, ts, pending)
      accepted = ts['accepted']
      raise snapshot_bad!('snapshot verification: the accepted record is missing', 1) unless accepted.is_a?(Hash)
      current = current_version(tool)
      raise snapshot_bad!('snapshot verification: the live version does not match the accepted version', 77) unless current == accepted['version']
      entries = tool_entries_for(accepted['version'], tool)
      raise snapshot_bad!('snapshot verification: the live tool does not match the accepted record', 77) unless digest_entries(entries) == accepted['tool_digest']
      return if pending['stateless']
      paths = accepted.dig('access', 'paths') || pending['rel_paths'] || []
      check_live_data!(paths, accepted['data_digest'],
                       'snapshot verification: the live data does not match the accepted record', 77)
    end

    def check_live_data!(paths, expected, message, code = 77, stateless: false)
      live = stateless ? [] : walk_home_entries(paths || [])
      raise snapshot_bad!(message, code) unless digest_entries(live) == expected
    end

    def verify_live_data_matches_snapshot!(pair_record, pending)
      return if pending['stateless'] || pair_record['stateless'] == true
      access = pair_record['access']
      paths = access.is_a?(Hash) ? access['paths'] : nil
      paths = pending['rel_paths'] unless paths.is_a?(Array)
      live = walk_home_entries(paths || [])
      unless digest_entries(live) == pair_record['data_digest']
        raise snapshot_bad!(
          'data mismatch: the live data changed after the protected snapshot; keep starts blocked and report the failed step',
          77
        )
      end
    end

    def copy_error!(error_code, written: false)
      lambda do |reason, path, _st|
        raise unsafe!('the data is too large', 'use a smaller data set') if reason == :large
        if reason == :missing || reason == :not_file
          raise snapshot_bad!("snapshot verification: #{path} is not a plain file", error_code)
        end
        if written && ![:changed, :size, :sha].include?(reason)
          raise snapshot_bad!("snapshot verification: #{path} cannot be written", error_code)
        end
        raise snapshot_bad!("snapshot verification: #{path} changed while copying", error_code)
      end
    end

    def prepare_copy_target(dest_root, ordered, rel_paths)
      if rel_paths
        rel_paths.sort.each do |rel|
          check_home_paths!(rel, include_leaf: false)
          dest = File.join(dest_root, rel)
          st = Files.lstat(dest)
          if st
            raise unsafe!("symlink in the data boundary at #{rel}; replace it with a real path") if st.symlink?
            validate_no_symlinks!(dest, rel)
            Files.remove_tree(dest)
          end
          mkdir_parents_for_account!(File.dirname(rel)) unless Files.lstat(File.dirname(dest))
        end
      end
      error = lambda do |_reason, path, _st|
        raise unsafe!("#{path} must be a plain folder", 'check the protected paths')
      end
      ordered.each do |entry|
        dst = File.join(dest_root, entry['path'])
        if entry['type'] == 'dir'
          Paths.make_copy_parents(dest_root, entry['path'], true, error) if rel_paths.nil?
        else
          dst = File.dirname(dst)
          next if Files.lstat(dst)
          Paths.make_copy_parents(dest_root, entry['path'], true, error) if rel_paths.nil?
        end
        Dir.mkdir(dst) unless Files.lstat(dst)
        File.chmod(0o700, dst)
      end
    end

    def finish_copy_dirs(dest_root, ordered, dir_mode)
      ordered.select { |e| e['type'] == 'dir' }.reverse.each do |entry|
        File.chmod(dir_mode.call(entry), File.join(dest_root, entry['path']))
      end
    end

    def copy_tree_local(source_root, ordered, dest_root, rel_paths:, file_mode:, dir_mode:,
                        max_bytes:, after_file:, account_target:, error_code:)
      prepare_copy_target(dest_root, ordered, rel_paths)
      ordered.each do |entry|
        next unless entry['type'] == 'file'
        check_entry_target!(entry, account_target)
        dst = File.join(dest_root, entry['path'])
        Paths.copy_file(File.join(source_root, entry['path']), dst, mode: file_mode.call(entry),
                        expected_sha: entry['sha256'], expected_size: entry['size'],
                        max_bytes: max_bytes, error: copy_error!(error_code, written: true))
        after_file.call(entry) if after_file
      end
      finish_copy_dirs(dest_root, ordered, dir_mode) if dir_mode
    end

    def copy_tree(source_root, entries, dest_root, rel_paths: nil, reader: :local, writer: :local,
                  file_mode:, dir_mode: nil, max_bytes: MAX_FILE, after_file: nil, account_target: false, error_code: 1)
      ordered = entries.sort_by { |e| [e['path'].split('/').length, e['path']] }
      ordered.each do |entry|
        next unless entry['type'] == 'file'
        check_entry_target!(entry, account_target)
      end
      reader = :local unless @root_mode
      writer = :local unless @root_mode
      options = { rel_paths: rel_paths, file_mode: file_mode, dir_mode: dir_mode, max_bytes: max_bytes,
                  account_target: account_target, error_code: error_code }
      if reader == :account
        copy_tree_account(source_root, ordered, dest_root, reader: true, **options, after_file: after_file)
      elsif writer == :account
        copy_tree_account(source_root, ordered, dest_root, reader: false, **options)
      else
        copy_tree_local(source_root, ordered, dest_root, **options, after_file: after_file)
      end
    end

    def check_entry_target!(entry, account_target)
      return unless account_target
      return if entry['uid'] == @account_uid && entry['gid'] == @account_gid
      raise unsafe!("the snapshot entry #{entry['path']} belongs to another user")
    end

    def close_io(*ios)
      ios.each do |io|
        io.close unless io.closed?
      rescue StandardError
        nil
      end
    end

    def stream_files!(source_root, files, out, max_bytes, error_code)
      files.each do |entry|
        source = File.join(source_root, entry['path'])
        Paths.checked_stream(source, expected_size: entry['size'], expected_sha: entry['sha256'],
                             max_bytes: max_bytes, error: copy_error!(error_code)) { |bytes| out.write(bytes) }
      rescue Errno::EPIPE, IOError
        raise snapshot_bad!("snapshot verification: #{source} copy ended early", error_code)
      end
    end

    def receive_files!(inp, dest_root, files, file_mode, account_target, error_code, after_file = nil)
      files.each do |entry|
        check_entry_target!(entry, account_target)
        dst = File.join(dest_root, entry['path'])
        mode = file_mode.call(entry)
        digest = Digest::SHA256.new
        remaining = entry['size'].to_i
        begin
          File.open(dst, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600) do |out|
            while remaining > 0
              chunk = inp.read([READ_CHUNK, remaining].min)
              raise snapshot_bad!("snapshot verification: #{dst} copy ended early", error_code) if chunk.nil? || chunk.empty?
              out.write(chunk)
              digest.update(chunk)
              remaining -= chunk.bytesize
            end
            out.flush
            out.fsync
          end
          if digest.hexdigest != entry['sha256']
            raise snapshot_bad!("snapshot verification: #{dst} does not match the recorded digest", error_code)
          end
          File.chmod(mode, dst)
        rescue Errno::EPIPE, IOError
          raise snapshot_bad!("snapshot verification: #{dst} copy ended early", error_code)
        end
        after_file.call(entry) if after_file
      end
    end

    def account_child_error(ctl_r)
      message = read_account_message(ctl_r)
      return nil if message[0] == 'done'
      begin
        raise_account_payload(message)
      rescue UG::Error => error
        error
      end
    rescue UG::Error
      nil
    end

    def copy_tree_account(source_root, ordered, dest_root, reader:, rel_paths:, file_mode:, dir_mode:,
                          max_bytes:, account_target:, error_code:, after_file: nil)
      files = ordered.select { |e| e['type'] == 'file' }
      ctl_r, ctl_w = IO.pipe
      data_r, data_w = IO.pipe
      prepare_copy_target(dest_root, ordered, rel_paths) if reader
      pid = fork_account(ctl_w, drop: [ctl_r, reader ? data_r : data_w], keep: [reader ? data_w : data_r]) do
        if reader
          stream_files!(source_root, files, data_w, max_bytes, error_code)
        else
          prepare_copy_target(dest_root, ordered, rel_paths)
          ctl_w.puts(JSON.generate([:ready]))
          receive_files!(data_r, dest_root, files, file_mode, account_target, error_code)
          finish_copy_dirs(dest_root, ordered, dir_mode) if dir_mode
        end
        ctl_w.puts(JSON.generate([:done]))
      end
      data_parent = reader ? data_r : data_w
      close_io(reader ? data_w : data_r, ctl_w)
      begin
        if reader
          receive_files!(data_r, dest_root, files, file_mode, account_target, error_code, after_file)
          finish_copy_dirs(dest_root, ordered, dir_mode) if dir_mode
        else
          message = read_account_message(ctl_r)
          raise_account_payload(message) unless message[0] == 'ready'
          stream_files!(source_root, files, data_w, max_bytes, error_code)
        end
        message = read_account_message(ctl_r)
        raise_account_payload(message) unless message[0] == 'done'
      rescue StandardError => parent_error
        close_io(data_parent)
        child_error = account_child_error(ctl_r)
        failure = reader ? parent_error.message.include?('copy ended early') :
          (parent_error.is_a?(SystemCallError) || parent_error.is_a?(IOError))
        raise child_error if child_error && failure
        raise parent_error
      ensure
        close_io(data_parent, ctl_r)
        Process.wait2(pid) rescue nil
      end
    end

    def copy_tool_tree!(source, entries, dest, mismatch = nil, file_mode: nil, dir_mode: nil, seal: false)
      copy_tree(source, entries, dest,
                file_mode: file_mode || ->(entry) { (entry['mode'] & 0o111) != 0 ? 0o500 : 0o400 },
                dir_mode: dir_mode, max_bytes: MAX_TOOL_FILE, error_code: 1)
      return unless mismatch
      actual = tree_entries!(dest, max_bytes: MAX_TOOL_FILE)
      raise mismatch.call unless content_entries(actual) == content_entries(entries)
      seal_tree!(dest) if seal
      actual
    end

    def remember_slot!(ts, key, slot)
      list = ts[key].is_a?(Array) ? ts[key] : []
      list << yield unless list.any? { |item| item.is_a?(Hash) && item['slot'] == slot }
      ts[key] = list
    end

    def snapshot_bundle!(tool, version, parent, prefix, name, source_root:, data_entries:, file_mode:,
                         digest:, conflict:, extra:, dir_mode: nil, after_file: nil, verify: nil)
      Dir.mkdir(parent, 0o700) unless Files.lstat(parent)
      File.chmod(0o700, parent)
      partial = File.join(parent, ".partial-#{Process.pid}-#{rand(1_000_000)}")
      Dir.mkdir(partial, 0o700)
      begin
        tool_entries = tool_entries_for(version, tool)
        tool_dst = File.join(partial, 'tool')
        Dir.mkdir(tool_dst, 0o700)
        copy_tool_tree!(File.join(@root, 'tools', tool, version), tool_entries, tool_dst)
        data_dst = File.join(partial, 'data')
        Dir.mkdir(data_dst, 0o700)
        if data_entries.empty?
          after_file.call(nil) if after_file
        else
          copy_tree(source_root, data_entries, data_dst, reader: :account, writer: :local,
                    file_mode: file_mode, dir_mode: dir_mode, max_bytes: MAX_FILE,
                    after_file: after_file, error_code: 1)
        end
        verify.call(data_entries) if verify
        actual_tool = tree_entries!(tool_dst, max_bytes: MAX_TOOL_FILE)
        unless content_entries(actual_tool) == content_entries(tool_entries)
          raise snapshot_bad!('snapshot verification: the snapshot tool copy is incomplete', 1)
        end
        actual_data = data_tree_entries!(data_dst, data_entries)
        unless content_entries(actual_data) == content_entries(data_entries)
          raise snapshot_bad!('snapshot verification: the snapshot data copy is incomplete', 1)
        end
        record = {
          'format' => 1,
          'tool' => tool,
          'version' => version,
          'tool_digest' => digest_entries(tool_entries),
          'data_digest' => digest_entries(data_entries),
          'tool_entries' => tool_entries,
          'data_entries' => data_entries
        }.merge(extra)
        value = digest.call(record)
        record["#{name}_digest"] = value
        Files.write(File.join(partial, "#{name}.json"), JSON.generate(record) + "\n", 0o400)
        seal_tree!(partial)
        slot = "#{prefix}-#{version}-#{value[0, 12]}"
        final = File.join(parent, slot)
        if Files.lstat(final)
          if conflict.call(slot, value)
            Files.remove_tree(partial, cleanup: true) if Files.lstat(partial)
            return slot
          end
          slot = "#{slot}-#{rand(1_000_000)}"
          final = File.join(parent, slot)
        end
        File.rename(partial, final)
        slot
      rescue UG::Error, SystemCallError
        remove_managed_tree!(partial) if Files.lstat(partial)
        raise
      end
    end

    def create_pair!(tool, ts, _pending, decls, accepted)
      @tool = tool
      version = accepted['version']
      stop_after = lambda do |_entry = nil|
        test_stop!('snapshot')
      end
      extra = {
        'config_commit' => decls[:config_commit],
        'config_digest' => decls[:config_digest],
        'external_plan_digest' => decls[:external_plan_digest],
        'dependencies' => decls[:deps],
        'access' => accepted['access'],
        'stateless' => decls[:stateless],
        'verified_at' => iso
      }
      verify = lambda do |entries|
        next if decls[:stateless]
        again = walk_home_entries(decls[:rel_paths])
        unless content_entries(again) == content_entries(entries)
          raise snapshot_bad!('snapshot verification: the live data changed during the snapshot', 1)
        end
      end
      slot = begin
        data_entries = decls[:stateless] ? [] : walk_home_entries(decls[:rel_paths])
        snapshot_bundle!(
          tool, version, File.join(pairs_dir, tool), 'pair', 'pair',
          source_root: @home, data_entries: data_entries, file_mode: ->(_entry) { 0o400 },
          digest: ->(record) { pair_digest_for(record) },
          conflict: ->(slot_name, digest) { verify_pair!(slot_name, tool)['pair_digest'] == digest },
          extra: extra, after_file: stop_after, verify: verify
        )
      rescue SystemCallError => e
        raise snapshot_bad!("snapshot verification: #{e.message}", 1)
      end
      verified = verify_pair!(slot, tool)
      remember_slot!(ts, 'pairs', slot) do
        { 'version' => version, 'slot' => slot, 'pair_digest' => verified['pair_digest'],
          'tool_digest' => verified['tool_digest'], 'data_digest' => verified['data_digest'],
          'created_at' => iso }
      end
      { 'slot' => slot, 'pair_digest' => verified['pair_digest'] }
    end

    def preserve_failed!(tool, pending, ts, _state)
      version = pending['version']
      trial_dir = File.join(trial_root, tool, version)
      return unless Files.lstat(trial_dir)
      @tool = tool
      data_entries = []
      unless pending['stateless']
        begin
          data_entries = walk_home_entries_in!(File.join(trial_dir, 'data'), pending['rel_paths'] || [])
        rescue UG::Error => e
          if e.code == 2 && e.message.start_with?('consistent:')
            remove_trial_dir!(trial_dir) if Files.lstat(trial_dir)
            return
          end
          raise
        end
      end
      slot = begin
        snapshot_bundle!(
          tool, version, File.join(failed_dir, tool), 'failed', 'failed',
          source_root: File.join(trial_dir, 'data'), data_entries: data_entries,
          file_mode: ENTRY_MODE, dir_mode: ENTRY_MODE,
          digest: ->(record) { Digest::SHA256.hexdigest(JSON.generate(record.values_at('tool', 'version', 'tool_digest', 'data_digest'))) },
          conflict: ->(_slot, _digest) { true },
          extra: { 'rejected_at' => iso, 'trial_digest' => pending['trial_digest'] }
        )
      rescue SystemCallError => e
        raise unsafe!("preserve failed trial work: #{e.message}; the previous pair was not changed")
      end
      remember_slot!(ts, 'failed', slot) do
        { 'version' => version, 'slot' => slot, 'at' => iso, 'trial_digest' => pending['trial_digest'] }
      end
      remove_trial_dir!(trial_dir) if Files.lstat(trial_dir)
    end

    def restore_tool_version!(tool, record, pair_slot)
      version = record['version']
      dir = File.join(@root, 'tools', tool)
      protected_folder!(dir, "#{dir} must be a protected tool folder")
      target = File.join(dir, version)
      existing = Files.lstat(target)
      if existing && existing.directory? && !existing.symlink?
        begin
          return if digest_entries(tool_entries_for(version, tool)) == record['tool_digest']
        rescue UG::Error
          nil
        end
      end
      remove_managed_tree!(target) if Files.lstat(target)
      staged = File.join(dir, ".restore-#{version}-#{Process.pid}-#{rand(1_000_000)}")
      Dir.mkdir(staged, 0o700)
      begin
        copy_tool_tree!(File.join(pair_path(pair_slot, tool), 'tool'), record['tool_entries'], staged,
                        -> { snapshot_bad!('snapshot verification: restored tool bytes do not match the protected pair', 77) },
                        file_mode: ENTRY_MODE, dir_mode: ENTRY_MODE)
        File.rename(staged, target)
        staged = nil
      ensure
        remove_managed_tree!(staged) if staged && Files.lstat(staged)
      end
      actual = tool_entries_for(version, tool)
      unless digest_entries(actual) == record['tool_digest']
        raise snapshot_bad!('snapshot verification: restored tool does not match the protected pair', 77)
      end
    end

    def deploy_data_entries!(rel_paths, source_root, entries)
      canonical = entries.sort_by { |e| e['path'] }
      copy_tree(source_root, entries, @home,
                rel_paths: rel_paths, reader: :local, writer: :account,
                file_mode: ENTRY_MODE, dir_mode: ENTRY_MODE,
                max_bytes: MAX_FILE, account_target: true, error_code: 1)
      live = walk_home_entries(rel_paths)
      unless digest_entries(live) == digest_entries(canonical)
        raise snapshot_bad!('data mismatch: the restored data does not match the protected pair', 77)
      end
      live
    end
  end
end
