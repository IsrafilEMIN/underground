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

    def self.digest_file(path, lst: nil, max_bytes: nil, error: nil)
      problem = lambda do |reason, at|
        error ? error.call(reason, at, nil) : raise(Files::Unsafe, "#{reason}: #{at}")
      end
      lst ||= File.lstat(path)
      problem.call(:large, path) if max_bytes && lst.size > max_bytes
      digest = Digest::SHA256.new
      size = 0
      File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
        file.binmode
        st = file.stat
        problem.call(:changed, path) unless st.file? && st.dev == lst.dev && st.ino == lst.ino && st.size == lst.size
        buf = String.new
        while file.read(READ_CHUNK, buf)
          size += buf.bytesize
          problem.call(:large, path) if max_bytes && size > max_bytes
          digest.update(buf)
        end
      end
      after = File.lstat(path)
      problem.call(:changed, path) unless after.dev == lst.dev && after.ino == lst.ino && after.size == size
      [size, digest.hexdigest]
    end

    def self.copy_stream(source, out_io, expected_size:, expected_sha: nil, max_bytes: nil,
                         src_uid: nil, src_gid: nil, src_mode: nil, error: nil)
      problem = lambda do |reason, at, st|
        error ? error.call(reason, at, st) : raise(Files::Unsafe, "#{reason}: #{at}")
      end
      before = Files.lstat(source)
      problem.call(:missing, source, nil) unless before
      problem.call(:not_file, source, before) if before.symlink? || !before.file?
      problem.call(:owner, source, before) if src_uid && before.uid != src_uid
      problem.call(:owner, source, before) if src_gid && before.gid != src_gid
      problem.call(:mode, source, before) if src_mode && (before.mode & 0o777) != src_mode
      digest = Digest::SHA256.new
      size = 0
      File.open(source, File::RDONLY | File::NOFOLLOW) do |inp|
        st = inp.stat
        unless st.file? && st.dev == before.dev && st.ino == before.ino && st.size == before.size
          problem.call(:changed, source, before)
        end
        inp.binmode
        buf = String.new
        while inp.read(READ_CHUNK, buf)
          size += buf.bytesize
          problem.call(:size, source, before) if expected_size && size > expected_size
          problem.call(:large, source, before) if max_bytes && size > max_bytes
          digest.update(buf)
          out_io.write(buf)
        end
      end
      after = Files.lstat(source)
      unchanged = after && after.file? && !after.symlink? && after.dev == before.dev && after.ino == before.ino &&
                  after.size == size && before.size == size
      problem.call(:changed, source, before) unless unchanged
      if src_uid
        problem.call(:owner, source, after) unless after.uid == src_uid
      end
      if src_gid
        problem.call(:owner, source, after) unless after.gid == src_gid
      end
      if src_mode
        problem.call(:mode, source, after) unless (after.mode & 0o777) == src_mode
      end
      problem.call(:size, source, before) if expected_size && size != expected_size
      problem.call(:sha, source, before) if expected_sha && digest.hexdigest != expected_sha
      size
    end

    def self.scan_tree(category, root, error: nil)
      problem = lambda do |reason, detail, path|
        error ? error.call(reason, detail, path) : raise(Files::Unsafe, "#{reason}: #{path}")
      end
      st = begin
        File.lstat(root)
      rescue SystemCallError
        nil
      end
      problem.call(:incomplete, nil, root) unless st && st.directory? && !st.symlink?
      items = []
      utf8 = lambda do |value, what|
        text = value.dup.force_encoding(Encoding::UTF_8)
        problem.call(:text, what, root) unless text.valid_encoding?
        text
      end
      mode = lambda { |mst| format('%04o', mst.mode & 0o7777) }
      walk = lambda do |dir, rel|
        children = begin
          Dir.children(dir)
        rescue SystemCallError
          problem.call(:unreadable, nil, dir)
        end
        names = children.map { |child| utf8.call(child, 'name') }.sort
        names.each do |name|
          full = File.join(dir, name)
          relative = rel.empty? ? name : "#{rel}/#{name}"
          ist = begin
            File.lstat(full)
          rescue SystemCallError
            problem.call(:unreadable, nil, full)
          end
          if ist.symlink?
            target = begin
              File.readlink(full)
            rescue SystemCallError
              problem.call(:unreadable, nil, full)
            end
            target = utf8.call(target, 'link target')
            items << {
              'category' => category, 'name' => relative, 'kind' => 'symlink',
              'bytes' => target.bytesize, 'sha256' => Digest::SHA256.hexdigest(target),
              'mode' => mode.call(ist), 'uid' => ist.uid, 'gid' => ist.gid, 'target' => target,
              'dev' => ist.dev, 'ino' => ist.ino
            }
          elsif ist.directory?
            items << {
              'category' => category, 'name' => relative, 'kind' => 'dir',
              'bytes' => 0, 'sha256' => Digest::SHA256.hexdigest(''),
              'mode' => mode.call(ist), 'uid' => ist.uid, 'gid' => ist.gid,
              'dev' => ist.dev, 'ino' => ist.ino
            }
            walk.call(full, relative)
          elsif ist.file?
            digest_error = lambda do |reason, _at, _st|
              problem.call(reason == :large ? :changed : reason, nil, full)
            end
            bytes, sha = begin
              digest_file(full, lst: ist, error: digest_error)
            rescue SystemCallError
              problem.call(:unreadable, nil, full)
            end
            items << {
              'category' => category, 'name' => relative, 'kind' => 'file',
              'bytes' => bytes, 'sha256' => sha,
              'mode' => mode.call(ist), 'uid' => ist.uid, 'gid' => ist.gid,
              'dev' => ist.dev, 'ino' => ist.ino
            }
          else
            problem.call(:unsafe, nil, full)
          end
        end
      end
      walk.call(root, '')
      items
    end

    def self.ensure_target_absent!(target, error: nil)
      problem = lambda { |reason, path| error ? error.call(reason, path, nil) : raise(Files::Unsafe, "#{reason}: #{path}") }
      st = begin
        File.lstat(target)
      rescue Errno::ENOENT
        nil
      rescue SystemCallError
        problem.call(:io, target)
        nil
      end
      problem.call(:exists, target) if st
      true
    end

    def self.staging_sibling(target, error: nil)
      problem = lambda { |reason, path| error ? error.call(reason, path, nil) : raise(Files::Unsafe, "#{reason}: #{path}") }
      parent = File.dirname(target)
      base = File.basename(target)
      n = 0
      loop do
        candidate = File.join(parent, ".#{base}.ug-restore.#{Process.pid}.#{n}")
        begin
          Dir.mkdir(candidate, 0o700)
          return candidate
        rescue Errno::EEXIST
          n += 1
        rescue SystemCallError
          problem.call(:io, target)
        end
      end
    end

    def self.remove_tree_node(path)
      st = File.lstat(path)
      if st.directory? && !st.symlink?
        begin
          File.chmod(0o700, path)
        rescue SystemCallError
          nil
        end
        Dir.children(path).each { |name| remove_tree_node(File.join(path, name)) }
        Dir.rmdir(path)
      else
        File.unlink(path)
      end
    rescue SystemCallError
      nil
    end

    def self.publish_tree(target, error: nil)
      ensure_target_absent!(target, error: error)
      stage = staging_sibling(target, error: error)
      renamed = false
      begin
        yield stage
        ensure_target_absent!(target, error: error)
        begin
          File.rename(stage, target)
        rescue Errno::EEXIST, Errno::ENOTEMPTY
          error ? error.call(:exists, target, nil) : raise(Files::Unsafe, "exists: #{target}")
        rescue SystemCallError
          error ? error.call(:io, target, nil) : raise(Files::Unsafe, "io: #{target}")
        end
        renamed = true
      ensure
        remove_tree_node(stage) unless renamed
      end
      target
    end

    def self.publish_file(target, error: nil)
      ensure_target_absent!(target, error: error)
      problem = lambda { |reason, path| error ? error.call(reason, path, nil) : raise(Files::Unsafe, "#{reason}: #{path}") }
      parent = File.dirname(target)
      base = File.basename(target)
      n = 0
      path = nil
      io = nil
      loop do
        candidate = File.join(parent, ".#{base}.ug-compact.#{Process.pid}.#{n}")
        begin
          io = File.open(candidate, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600)
          path = candidate
          break
        rescue Errno::EEXIST
          n += 1
        rescue SystemCallError
          problem.call(:io, target)
        end
      end
      renamed = false
      begin
        yield path, io
        ensure_target_absent!(target, error: error)
        begin
          File.rename(path, target)
        rescue Errno::EEXIST, Errno::ENOTEMPTY
          error ? error.call(:exists, target, nil) : raise(Files::Unsafe, "exists: #{target}")
        rescue SystemCallError
          error ? error.call(:io, target, nil) : raise(Files::Unsafe, "io: #{target}")
        end
        renamed = true
      ensure
        begin
          io.close unless io.closed?
        rescue StandardError
          nil
        end
        if !renamed && path && Files.lstat(path)
          begin
            File.unlink(path)
          rescue SystemCallError
            nil
          end
        end
      end
      target
    end

    def self.apply_tree_metadata(root, entries, owner: nil, error: nil)
      problem = lambda do |_reason, path|
        error ? error.call(:metadata, path, nil) : raise(Files::Unsafe, "metadata: #{path}")
      end
      set_owner = lambda do |path, uid, gid|
        st = Files.lstat(path)
        File.lchown(uid, gid, path) unless st && st.uid == uid && st.gid == gid
      rescue SystemCallError
        problem.call(:owner, path)
      end
      set_mode = lambda do |path, mode|
        File.chmod(mode, path)
      rescue SystemCallError
        problem.call(:mode, path)
      end
      set_owner.call(root, owner[0], owner[1]) if owner
      entries.each do |entry|
        path = File.join(root, entry['path'])
        uid, gid = owner || [entry['uid'], entry['gid']]
        set_owner.call(path, uid, gid)
      end
      entries.each do |entry|
        next unless entry['kind'] == 'file'
        set_mode.call(File.join(root, entry['path']), entry['mode'].to_i(8))
      end
      entries.select { |entry| entry['kind'] == 'dir' }
             .sort_by { |entry| [-entry['path'].count('/'), entry['path']] }
             .each do |entry|
        set_mode.call(File.join(root, entry['path']), entry['mode'].to_i(8))
      end
      true
    end

    def self.copy_checked_file(item, source, target, error: nil)
      copy_error = lambda do |reason, path, _st|
        if reason == :exists || path == target
          error ? error.call(:target, path, nil) : raise(Files::Unsafe, "target: #{path}")
        else
          error ? error.call(:source, path, nil) : raise(Files::Unsafe, "source: #{path}")
        end
      end
      begin
        Paths.copy_file(source, target, mode: 0o600,
                        expected_sha: item['sha256'], expected_size: item['bytes'],
                        src_uid: item['uid'], src_gid: item['gid'],
                        src_mode: item['mode'].to_i(8), error: copy_error)
      rescue SystemCallError
        error ? error.call(:target, target, nil) : raise(Files::Unsafe, "target: #{target}")
      end
      after = Files.lstat(source)
      bad = Paths.file_problem(source, after, uid: item['uid'], mode: item['mode'].to_i(8))
      unless bad.nil? && after.gid == item['gid'] && after.size == item['bytes']
        error ? error.call(:source, source, nil) : raise(Files::Unsafe, "source: #{source}")
      end
      true
    end

    def sha256_file(path, max_bytes: MAX_FILE)
      error = lambda do |reason, at, _st|
        if reason == :large
          raise unsafe!("#{at} is too large", 'use a smaller data set')
        else
          raise unsafe!("snapshot verification: #{at} changed while reading", 'keep the live pair and retry')
        end
      end
      _size, sha = Snapshot.digest_file(path, max_bytes: max_bytes, error: error)
      sha
    end

    def ensure_no_data_executable!(st, rel)
      return unless st.file?
      raise unsafe!("executable in data boundary: #{rel}") if (st.mode & 0o111) != 0
    end

    def journal_sidecar?(name)
      JOURNAL_RE.match?(name) || MASTER_JOURNAL_RE.match?(name)
    end

    def ensure_no_open_journal!(st, rel, name)
      return unless st.file? && st.size > 0 && journal_sidecar?(name)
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
      entries.map { |e| { 'path' => e['path'], 'type' => e['type'], 'size' => e['size'], 'sha256' => e['sha256'] } }
    end

    def checked_account_entries(entries, roots)
      total = 0
      valid = entries.is_a?(Array) && entries.all? do |entry|
        next false unless entry.is_a?(Hash)
        path = entry['path']
        next false unless Paths.plain_relative?(path) && roots.any? { |root| path == root || path.start_with?(root + '/') }
        size = entry['size']
        next false unless size.is_a?(Integer) && size.between?(0, MAX_FILE)
        total += size
        next false if total > MAX_TOTAL
        case entry['type']
        when 'dir' then size.zero? && entry['sha256'].nil?
        when 'file' then entry['sha256'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(entry['sha256'])
        else false
        end
      end
      raise unsafe!('the account helper returned an invalid data boundary') unless valid
      entries
    end

    def walk_home_entries(rel_paths)
      return walk_home_entries_local(rel_paths) if account_context?
      checked_account_entries(run_as_account { walk_home_entries_local(rel_paths) }, rel_paths)
    end

    def walk_home_entries_local(rel_paths)
      entries = []
      total = 0
      rel_paths.sort.each do |rel|
        check_home_paths!(rel)
        abs = File.join(@home, rel)
        st = Files.lstat(abs)
        next unless st
        raise unsafe!("symlink in the data boundary at #{rel}; replace it with a real path") if st.symlink?
        raise unsafe!("#{rel} is not a plain file or folder") unless st.directory? || st.file?
        raise unsafe!("#{rel} must belong to the tool account") unless st.uid == @account_uid
        if st.file?
          raise unsafe!("#{rel} is a hard link") if st.nlink > 1
          ensure_no_data_executable!(st, rel)
          ensure_no_open_journal!(st, rel, File.basename(rel))
          total += st.size
          raise unsafe!('the data set is too large', 'use a smaller data set') if total > MAX_TOTAL
          entries << entry_for(abs, rel, st)
        else
          entries << entry_for(abs, rel, st)
          walk_home_dir!(abs, rel, entries) do |file_size|
            total += file_size
            raise unsafe!('the data set is too large', 'use a smaller data set') if total > MAX_TOTAL
          end
        end
      end
      entries.sort_by { |e| e['path'] }
    end

    def walk_home_dir!(abs_dir, rel_dir, entries, &block)
      Dir.children(abs_dir).sort.each do |name|
        path = File.join(abs_dir, name)
        rel = rel_dir + '/' + name
        st = File.lstat(path)
        raise unsafe!("symlink in the data boundary at #{rel}; replace it with a real path") if st.symlink?
        raise unsafe!("#{rel} is not a plain file or folder") unless st.directory? || st.file?
        raise unsafe!("#{rel} must belong to the tool account") unless st.uid == @account_uid
        if st.file?
          raise unsafe!("#{rel} is a hard link") if st.nlink > 1
          ensure_no_data_executable!(st, rel)
          ensure_no_open_journal!(st, rel, name)
          block.call(st.size) if block
          entries << entry_for(path, rel, st)
        else
          entries << entry_for(path, rel, st)
          walk_home_dir!(path, rel, entries, &block)
        end
      end
    end

    def tool_entries_for(version, tool_name = @tool)
      dir = File.join(@root, 'tools', tool_name, version)
      fst = Files.lstat(dir)
      raise unsafe!("#{dir} is not a protected version folder") unless fst && protected_dir?(fst, dir)
      entries = []
      walk_tool_dir!(dir, '', entries)
      entries.sort_by { |e| e['path'] }
    end

    def walk_tool_dir!(dir, rel_dir, entries)
      Dir.children(dir).sort.each do |name|
        path = File.join(dir, name)
        rel = rel_dir.empty? ? name : rel_dir + '/' + name
        st = File.lstat(path)
        raise unsafe!("the tool version contains the link #{rel}") if st.symlink?
        raise unsafe!("the tool version contains the special file #{rel}") unless st.directory? || st.file?
        raise unsafe!("#{rel} is not protected from group or others") if (st.mode & 0o022) != 0
        raise unsafe!("#{rel} must belong to #{@root_mode ? 'root' : 'its owner'}") unless st.uid == trusted_uid
        if st.file?
          raise unsafe!("the tool version contains the hard link #{rel}") if st.nlink > 1
          entries << entry_for(path, rel, st, max_bytes: MAX_TOOL_FILE)
        else
          entries << entry_for(path, rel, st, max_bytes: MAX_TOOL_FILE)
          walk_tool_dir!(path, rel, entries)
        end
      end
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
      tree_entries!(root).select do |entry|
        path = entry['path']
        recorded[path] || !ancestors[path]
      end
    end

    def tree_entries!(root, max_bytes: MAX_FILE)
      raise snapshot_bad!("snapshot verification: #{root} is missing", 77) unless Files.lstat(root)
      rst = File.lstat(root)
      raise snapshot_bad!("snapshot verification: #{root} is not a plain folder", 77) unless rst.directory? && !rst.symlink?
      entries = []
      walk = lambda do |dir, rel_dir|
        Dir.children(dir).sort.each do |name|
          path = File.join(dir, name)
          rel = rel_dir.empty? ? name : rel_dir + '/' + name
          st = File.lstat(path)
          raise snapshot_bad!("snapshot verification: #{rel} is a link", 77) if st.symlink?
          raise snapshot_bad!("snapshot verification: #{rel} is a special file", 77) unless st.directory? || st.file?
          if st.file?
            raise unsafe!("the protected pair contains the hard link #{rel}") if st.nlink > 1
            entries << entry_for(path, rel, st, max_bytes: max_bytes)
          else
            entries << entry_for(path, rel, st, max_bytes: max_bytes)
            walk.call(path, rel)
          end
        end
      end
      walk.call(root, '')
      entries.sort_by { |e| e['path'] }
    end

    def pair_digest_for(record)
      fields = %w[tool version tool_digest data_digest config_commit dependencies external_plan_digest access tool_entries data_entries stateless]
      Digest::SHA256.hexdigest(JSON.generate(fields.map { |key| record[key] }))
    end

    def pair_path(slot, tool_name)
      File.join(pairs_dir, tool_name, slot)
    end

    def verify_pair!(slot, tool_name)
      dir = pair_path(slot, tool_name)
      raise snapshot_bad!("snapshot verification: pair #{slot} is missing", 77) unless Files.lstat(dir)
      dst = File.lstat(dir)
      raise snapshot_bad!("snapshot verification: pair #{slot} is not a plain folder", 77) unless dst.directory? && !dst.symlink?
      jpath = File.join(dir, 'pair.json')
      raw = Files.read(jpath, MAX_PAIR_JSON)
      raise snapshot_bad!("snapshot verification: pair #{slot} has no readable manifest", 77) if raw.nil?
      record = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        raise snapshot_bad!("snapshot verification: pair #{slot} manifest is not valid JSON", 77)
      end
      unless record.is_a?(Hash) && record['format'] == 1 && record['tool'] == tool_name &&
             record['version'].is_a?(String) && VERSION_RE.match?(record['version']) &&
             record['tool_entries'].is_a?(Array) && record['data_entries'].is_a?(Array) &&
             record['tool_digest'].is_a?(String) && record['data_digest'].is_a?(String) &&
             record['pair_digest'].is_a?(String)
        raise snapshot_bad!("snapshot verification: pair #{slot} manifest is incomplete", 77)
      end
      unless record['pair_digest'] == pair_digest_for(record)
        raise snapshot_bad!("snapshot verification: pair #{slot} manifest digest does not match", 77)
      end
      unless record['tool_digest'] == digest_entries(record['tool_entries']) &&
             record['data_digest'] == digest_entries(record['data_entries'])
        raise snapshot_bad!("snapshot verification: pair #{slot} record digest does not match", 77)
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
      walk = lambda do |path|
        st = File.lstat(path)
        if st.directory? && !st.symlink?
          Dir.children(path).sort.each { |child| walk.call(File.join(path, child)) }
          File.chmod(0o500, path)
        else
          File.chmod((st.mode & 0o111) != 0 ? 0o500 : 0o400, path)
        end
      end
      walk.call(root)
    end

    def dir_size(dir)
      total = 0
      Dir.children(dir).each do |child|
        path = File.join(dir, child)
        st = File.lstat(path)
        if st.symlink?
          raise unsafe!("symlink in the data boundary at #{path}; replace it with a real path")
        elsif st.directory?
          total += dir_size(path)
        elsif st.file?
          total += st.size
        end
      end
      total
    end

    def home_data_bytes(rel_paths)
      measure = lambda do
        total = 0
        rel_paths.each do |rel|
          abs = File.join(@home, rel)
          st = Files.lstat(abs)
          next unless st
          total += st.directory? ? dir_size(abs) : st.size
        end
        total
      end
      account_context? ? measure.call : run_as_account { measure.call }
    end

    def check_space!(decls, tool, version)
      need = 4096
      need += home_data_bytes(decls[:rel_paths]) unless decls[:stateless]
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

    def walk_home_entries_in!(base, rel_paths)
      return walk_home_entries_in_local!(base, rel_paths) if account_context?
      checked_account_entries(run_as_account { walk_home_entries_in_local!(base, rel_paths) }, rel_paths)
    end

    def walk_home_entries_in_local!(base, rel_paths)
      entries = []
      rel_paths.sort.each do |rel|
        abs = File.join(base, rel)
        st = Files.lstat(abs)
        next unless st
        raise unsafe!("symlink in the trial data at #{rel}") if st.symlink?
        raise unsafe!("#{rel} is not a plain file or folder") unless st.directory? || st.file?
        raise unsafe!("#{rel} in the trial data must belong to the tool account") unless st.uid == @account_uid
        if st.file?
          raise unsafe!("#{rel} is a hard link in the trial data") if st.nlink > 1
          ensure_no_data_executable!(st, rel)
          ensure_no_open_journal!(st, rel, File.basename(rel))
          entries << entry_for(abs, rel, st)
        else
          entries << entry_for(abs, rel, st)
          walk_trial_dir!(abs, rel, entries)
        end
      end
      entries.sort_by { |e| e['path'] }
    end

    def walk_trial_dir!(dir, rel_dir, entries)
      Dir.children(dir).sort.each do |name|
        path = File.join(dir, name)
        rel = rel_dir + '/' + name
        st = File.lstat(path)
        raise unsafe!("symlink in the trial data at #{rel}") if st.symlink?
        raise unsafe!("#{rel} is not a plain file or folder") unless st.directory? || st.file?
        raise unsafe!("#{rel} in the trial folder must belong to the tool account") unless st.uid == @account_uid
        if st.file?
          raise unsafe!("#{rel} is a hard link in the trial folder") if st.nlink > 1
          ensure_no_data_executable!(st, rel)
          ensure_no_open_journal!(st, rel, name)
          entries << entry_for(path, rel, st)
        else
          entries << entry_for(path, rel, st)
          walk_trial_dir!(path, rel, entries)
        end
      end
    end

    def verify_live_matches_accepted!(tool, ts, pending)
      accepted = ts['accepted']
      raise snapshot_bad!('snapshot verification: the accepted record is missing', 1) unless accepted.is_a?(Hash)
      current = current_version(tool)
      unless current == accepted['version']
        raise snapshot_bad!('snapshot verification: the live version does not match the accepted version', 77)
      end
      entries = tool_entries_for(accepted['version'], tool)
      unless digest_entries(entries) == accepted['tool_digest']
        raise snapshot_bad!('snapshot verification: the live tool does not match the accepted record', 77)
      end
      return if pending['stateless']
      paths = accepted.dig('access', 'paths') || pending['rel_paths'] || []
      live = walk_home_entries(paths)
      unless digest_entries(live) == accepted['data_digest']
        raise snapshot_bad!('snapshot verification: the live data does not match the accepted record', 77)
      end
    end

    def verify_live_data_matches_snapshot!(pair_record, pending)
      return if pending['stateless'] || pair_record['stateless'] == true
      access = pair_record['access']
      paths = access.is_a?(Hash) ? access['paths'] : nil
      paths = pending['rel_paths'] unless paths.is_a?(Array)
      live = walk_home_entries(paths || [])
      unless digest_entries(live) == pair_record['data_digest']
        raise snapshot_bad!('data mismatch: the live data changed after the protected snapshot; keep starts blocked and report the failed step', 77)
      end
    end

    def copy_file_validated!(source, dst, entry, mode, max_bytes, error_code)
      error = lambda do |reason, path, _st|
        case reason
        when :large
          raise unsafe!('the data is too large', 'use a smaller data set')
        when :missing, :not_file
          raise snapshot_bad!("snapshot verification: #{path} is not a plain file", error_code)
        when :changed, :size, :sha
          raise snapshot_bad!("snapshot verification: #{path} changed while copying", error_code)
        else
          raise snapshot_bad!("snapshot verification: #{path} cannot be written", error_code)
        end
      end
      Paths.copy_file(source, dst, mode: mode, expected_sha: entry['sha256'], expected_size: entry['size'],
                      max_bytes: max_bytes, error: error)
    end

    def make_target_parents!(root, rel_path, mode = 0o700)
      parts = File.dirname(rel_path).split('/')
      return if parts == ['.']
      current = root
      parts.each do |part|
        current = File.join(current, part)
        st = Files.lstat(current)
        if st
          raise unsafe!("#{current} must be a plain folder", 'check the protected paths') if st.symlink? || !st.directory?
        else
          Dir.mkdir(current, mode)
          File.chmod(mode, current)
        end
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
            remove_any!(dest)
          end
          parent = File.dirname(dest)
          mkdir_parents_for_account!(File.dirname(rel)) unless Files.lstat(parent)
        end
      end
      ordered.each do |entry|
        next unless entry['type'] == 'dir'
        dst = File.join(dest_root, entry['path'])
        make_target_parents!(dest_root, entry['path']) if rel_paths.nil?
        Dir.mkdir(dst) unless Files.lstat(dst)
        File.chmod(0o700, dst)
      end
      ordered.each do |entry|
        next unless entry['type'] == 'file'
        dst = File.join(dest_root, entry['path'])
        parent = File.dirname(dst)
        next if Files.lstat(parent)
        if rel_paths
          Dir.mkdir(parent)
          File.chmod(0o700, parent)
        else
          make_target_parents!(dest_root, entry['path'])
          Dir.mkdir(parent) unless Files.lstat(parent)
          File.chmod(0o700, parent)
        end
      end
    end

    def finish_copy_dirs(dest_root, ordered, dir_mode)
      ordered.select { |e| e['type'] == 'dir' }.reverse.each do |entry|
        File.chmod(dir_mode.call(entry), File.join(dest_root, entry['path']))
      end
    end

    def copy_tree_local(source_root, ordered, dest_root, rel_paths:, file_mode:, dir_mode:, max_bytes:, after_file:, account_target:, error_code:)
      prepare_copy_target(dest_root, ordered, rel_paths)
      ordered.each do |entry|
        next unless entry['type'] == 'file'
        if account_target && (entry['uid'] != @account_uid || entry['gid'] != @account_gid)
          raise unsafe!("the snapshot entry #{entry['path']} belongs to another user")
        end
        dst = File.join(dest_root, entry['path'])
        copy_file_validated!(File.join(source_root, entry['path']), dst, entry, file_mode.call(entry), max_bytes, error_code)
        after_file.call(entry) if after_file
      end
      finish_copy_dirs(dest_root, ordered, dir_mode) if dir_mode
    end

    def copy_tree(source_root, entries, dest_root, rel_paths: nil, reader: :local, writer: :local,
                  file_mode:, dir_mode: nil, max_bytes: MAX_FILE, after_file: nil, account_target: false, error_code: 1)
      ordered = entries.sort_by { |e| [e['path'].split('/').length, e['path']] }
      reader = :local unless @root_mode
      writer = :local unless @root_mode
      if reader == :account && writer == :local
        copy_tree_account_reader(source_root, ordered, dest_root, rel_paths: rel_paths, file_mode: file_mode,
                                 dir_mode: dir_mode, max_bytes: max_bytes, after_file: after_file,
                                 account_target: account_target, error_code: error_code)
      elsif reader == :local && writer == :account
        copy_tree_account_writer(source_root, ordered, dest_root, rel_paths: rel_paths, file_mode: file_mode,
                                 dir_mode: dir_mode, max_bytes: max_bytes, account_target: account_target,
                                 error_code: error_code)
      elsif reader == :account && writer == :account
        run_as_account do
          copy_tree_local(source_root, ordered, dest_root, rel_paths: rel_paths, file_mode: file_mode,
                          dir_mode: dir_mode, max_bytes: max_bytes, after_file: nil,
                          account_target: account_target, error_code: error_code)
        end
      else
        copy_tree_local(source_root, ordered, dest_root, rel_paths: rel_paths, file_mode: file_mode,
                        dir_mode: dir_mode, max_bytes: max_bytes, after_file: after_file,
                        account_target: account_target, error_code: error_code)
      end
    end

    def stream_entry_from_source!(source, entry, out_io, max_bytes, error_code)
      error = lambda do |reason, path, _st|
        if reason == :large
          raise unsafe!('the data is too large', 'use a smaller data set')
        elsif reason == :missing || reason == :not_file
          raise snapshot_bad!("snapshot verification: #{path} is not a plain file", error_code)
        else
          raise snapshot_bad!("snapshot verification: #{path} changed while copying", error_code)
        end
      end
      Snapshot.copy_stream(source, out_io, expected_size: entry['size'], expected_sha: entry['sha256'],
                           max_bytes: max_bytes, error: error)
    rescue Errno::EPIPE, IOError
      raise snapshot_bad!("snapshot verification: #{source} copy ended early", error_code)
    end

    def receive_entry_to_file!(inp, dst, entry, mode, error_code)
      digest = Digest::SHA256.new
      remaining = entry['size'].to_i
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
      true
    rescue Errno::EPIPE, IOError
      raise snapshot_bad!("snapshot verification: #{dst} copy ended early", error_code)
    end

    def copy_tree_account_reader(source_root, ordered, dest_root, rel_paths:, file_mode:, dir_mode:, max_bytes:, after_file:, account_target:, error_code:)
      prepare_copy_target(dest_root, ordered, rel_paths)
      ctl_r, ctl_w = IO.pipe
      data_r, data_w = IO.pipe
      pid = fork do
        data_r.close
        ctl_r.close
        begin
          prepare_account_child!
          ordered.select { |e| e['type'] == 'file' }.each do |entry|
            stream_entry_from_source!(File.join(source_root, entry['path']), entry, data_w, max_bytes, error_code)
          end
          ctl_w.puts(JSON.generate([:done]))
        rescue Exception => error
          begin
            ctl_w.puts(JSON.generate(account_error_payload(error)))
          rescue StandardError
            nil
          end
        ensure
          [data_w, ctl_w].each do |io|
            begin
              io.close
            rescue StandardError
              nil
            end
          end
        end
        exit!(0)
      end
      data_w.close
      ctl_w.close
      begin
        ordered.select { |e| e['type'] == 'file' }.each do |entry|
          if account_target && (entry['uid'] != @account_uid || entry['gid'] != @account_gid)
            raise unsafe!("the snapshot entry #{entry['path']} belongs to another user")
          end
          dst = File.join(dest_root, entry['path'])
          receive_entry_to_file!(data_r, dst, entry, file_mode.call(entry), error_code)
          after_file.call(entry) if after_file
        end
        finish_copy_dirs(dest_root, ordered, dir_mode) if dir_mode
        message = read_account_message(ctl_r)
        raise_account_payload(message) unless message[0] == 'done'
      rescue StandardError => parent_error
        begin
          data_r.close unless data_r.closed?
        rescue StandardError
          nil
        end
        child_error = nil
        begin
          message = read_account_message(ctl_r)
          unless message[0] == 'done'
            begin
              raise_account_payload(message)
            rescue UG::Error => e
              child_error = e
            end
          end
        rescue UG::Error
          nil
        end
        raise child_error if child_error && parent_error.message.include?('copy ended early')
        raise parent_error
      ensure
        [data_r, ctl_r].each do |io|
          begin
            io.close
          rescue StandardError
            nil
          end
        end
        begin
          Process.wait2(pid)
        rescue StandardError
          nil
        end
      end
    end

    def copy_tree_account_writer(source_root, ordered, dest_root, rel_paths:, file_mode:, dir_mode:, max_bytes:, account_target:, error_code:)
      ctl_r, ctl_w = IO.pipe
      data_r, data_w = IO.pipe
      pid = fork do
        data_w.close
        ctl_r.close
        begin
          prepare_account_child!
          prepare_copy_target(dest_root, ordered, rel_paths)
          ctl_w.puts(JSON.generate([:ready]))
          ordered.select { |e| e['type'] == 'file' }.each do |entry|
            if account_target && (entry['uid'] != @account_uid || entry['gid'] != @account_gid)
              raise unsafe!("the snapshot entry #{entry['path']} belongs to another user")
            end
            dst = File.join(dest_root, entry['path'])
            receive_entry_to_file!(data_r, dst, entry, file_mode.call(entry), error_code)
          end
          finish_copy_dirs(dest_root, ordered, dir_mode) if dir_mode
          ctl_w.puts(JSON.generate([:done]))
        rescue Exception => error
          begin
            ctl_w.puts(JSON.generate(account_error_payload(error)))
          rescue StandardError
            nil
          end
        ensure
          [data_r, ctl_w].each do |io|
            begin
              io.close
            rescue StandardError
              nil
            end
          end
        end
        exit!(0)
      end
      data_r.close
      ctl_w.close
      begin
        message = read_account_message(ctl_r)
        raise_account_payload(message) unless message[0] == 'ready'
        ordered.select { |e| e['type'] == 'file' }.each do |entry|
          stream_entry_from_source!(File.join(source_root, entry['path']), entry, data_w, max_bytes, error_code)
        end
        message = read_account_message(ctl_r)
        raise_account_payload(message) unless message[0] == 'done'
      rescue StandardError => parent_error
        begin
          data_w.close unless data_w.closed?
        rescue StandardError
          nil
        end
        child_error = nil
        begin
          message = read_account_message(ctl_r)
          unless message[0] == 'done'
            begin
              raise_account_payload(message)
            rescue UG::Error => e
              child_error = e
            end
          end
        rescue UG::Error
          nil
        end
        if child_error && (parent_error.is_a?(SystemCallError) || parent_error.is_a?(IOError))
          raise child_error
        end
        raise parent_error
      ensure
        begin
          data_w.close unless data_w.closed?
        rescue StandardError
          nil
        end
        [ctl_r, data_r].each do |io|
          begin
            io.close
          rescue StandardError
            nil
          end
        end
        begin
          Process.wait2(pid)
        rescue StandardError
          nil
        end
      end
    end

    def create_pair!(tool, ts, _pending, decls, accepted)
      @tool = tool
      version = accepted['version']
      pairs_tool_dir = File.join(pairs_dir, tool)
      Dir.mkdir(pairs_tool_dir, 0o700) unless Files.lstat(pairs_tool_dir)
      File.chmod(0o700, pairs_tool_dir)
      partial = File.join(pairs_tool_dir, ".partial-#{Process.pid}-#{rand(1_000_000)}")
      Dir.mkdir(partial, 0o700)
      begin
        tool_source = File.join(@root, 'tools', tool, version)
        tool_entries = tool_entries_for(version, tool)
        tool_dst = File.join(partial, 'tool')
        Dir.mkdir(tool_dst, 0o700)
        copy_tree(tool_source, tool_entries, tool_dst,
                  file_mode: ->(entry) { (entry['mode'] & 0o111) != 0 ? 0o500 : 0o400 },
                  max_bytes: MAX_TOOL_FILE)
        stopped = false
        stop_after = lambda do |_entry = nil|
          if (@stop_at == 'snapshot' || @pause_at == 'snapshot') && !stopped
            stopped = true
            test_stop!('snapshot')
          end
        end
        data_entries = []
        data_dst = File.join(partial, 'data')
        Dir.mkdir(data_dst, 0o700)
        if decls[:stateless]
          stop_after.call
        else
          data_entries = walk_home_entries(decls[:rel_paths])
          copy_tree(@home, data_entries, data_dst,
                    reader: :account, writer: :local,
                    file_mode: ->(_entry) { 0o400 },
                    max_bytes: MAX_FILE, after_file: stop_after, error_code: 1)
          again = walk_home_entries(decls[:rel_paths])
          unless content_entries(again) == content_entries(data_entries)
            raise snapshot_bad!('snapshot verification: the live data changed during the snapshot', 1)
          end
        end
        actual_tool = tree_entries!(File.join(partial, 'tool'), max_bytes: MAX_TOOL_FILE)
        unless content_entries(actual_tool) == content_entries(tool_entries)
          raise snapshot_bad!('snapshot verification: the snapshot tool copy is incomplete', 1)
        end
        actual_data = data_tree_entries!(File.join(partial, 'data'), data_entries)
        unless content_entries(actual_data) == content_entries(data_entries)
          raise snapshot_bad!('snapshot verification: the snapshot data copy is incomplete', 1)
        end
        record = {
          'format' => 1,
          'tool' => tool,
          'version' => version,
          'tool_digest' => digest_entries(tool_entries),
          'data_digest' => digest_entries(data_entries),
          'config_commit' => decls[:config_commit],
          'config_digest' => decls[:config_digest],
          'external_plan_digest' => decls[:external_plan_digest],
          'dependencies' => decls[:deps],
          'access' => accepted['access'],
          'tool_entries' => tool_entries,
          'data_entries' => data_entries,
          'stateless' => decls[:stateless],
          'verified_at' => iso
        }
        digest = pair_digest_for(record)
        record['pair_digest'] = digest
        Files.write(File.join(partial, 'pair.json'), JSON.generate(record) + "\n", 0o400)
        seal_tree!(partial)
        slot = "pair-#{version}-#{digest[0, 12]}"
        final = File.join(pairs_tool_dir, slot)
        if Files.lstat(final)
          existing = verify_pair!(slot, tool)
          if existing['pair_digest'] == digest
            begin
              remove_managed_tree!(partial)
            rescue UG::Error
              nil
            end
          else
            slot = "#{slot}-#{rand(1_000_000)}"
            final = File.join(pairs_tool_dir, slot)
            File.rename(partial, final)
          end
        else
          File.rename(partial, final)
        end
        partial = nil
        verified = verify_pair!(slot, tool)
        pairs = ts['pairs'].is_a?(Array) ? ts['pairs'] : []
        unless pairs.any? { |p| p.is_a?(Hash) && p['slot'] == slot }
          pairs << {
            'version' => version,
            'slot' => slot,
            'pair_digest' => verified['pair_digest'],
            'tool_digest' => verified['tool_digest'],
            'data_digest' => verified['data_digest'],
            'created_at' => iso
          }
        end
        ts['pairs'] = pairs
        { 'slot' => slot, 'pair_digest' => verified['pair_digest'] }
      rescue UG::Error
        remove_managed_tree!(partial) if partial && Files.lstat(partial)
        raise
      rescue SystemCallError => e
        remove_managed_tree!(partial) if partial && Files.lstat(partial)
        raise snapshot_bad!("snapshot verification: #{e.message}", 1)
      end
    end

    def preserve_failed!(tool, pending, ts, _state)
      version = pending['version']
      trial_dir = File.join(trial_root, tool, version)
      return unless Files.lstat(trial_dir)
      @tool = tool
      tool_entries = tool_entries_for(version, tool)
      data_entries = if pending['stateless']
                       []
                     else
                       begin
                         walk_home_entries_in!(File.join(trial_dir, 'data'), pending['rel_paths'] || [])
                       rescue UG::Error => e
                         if e.code == 2 && e.message.start_with?('consistent:')
                           remove_trial_dir!(trial_dir) if Files.lstat(trial_dir)
                           return
                         end
                         raise
                       end
                     end
      parent = File.join(failed_dir, tool)
      Dir.mkdir(parent, 0o700) unless Files.lstat(parent)
      File.chmod(0o700, parent)
      partial = File.join(parent, ".partial-#{Process.pid}-#{rand(1_000_000)}")
      Dir.mkdir(partial, 0o700)
      begin
        tool_dst = File.join(partial, 'tool')
        Dir.mkdir(tool_dst, 0o700)
        copy_tree(File.join(@root, 'tools', tool, version), tool_entries, tool_dst,
                  file_mode: ->(entry) { (entry['mode'] & 0o111) != 0 ? 0o500 : 0o400 },
                  max_bytes: MAX_TOOL_FILE)
        data_dst = File.join(partial, 'data')
        Dir.mkdir(data_dst, 0o700)
        unless pending['stateless']
          copy_tree(File.join(trial_dir, 'data'), data_entries, data_dst,
                    reader: :account, writer: :local,
                    file_mode: ->(entry) { entry['mode'] },
                    dir_mode: ->(entry) { entry['mode'] },
                    max_bytes: MAX_FILE, error_code: 1)
        end
        record = {
          'format' => 1,
          'tool' => tool,
          'version' => version,
          'tool_digest' => digest_entries(tool_entries),
          'data_digest' => digest_entries(data_entries),
          'tool_entries' => tool_entries,
          'data_entries' => data_entries,
          'rejected_at' => iso,
          'trial_digest' => pending['trial_digest']
        }
        digest = Digest::SHA256.hexdigest(JSON.generate(record.values_at('tool', 'version', 'tool_digest', 'data_digest')))
        record['failed_digest'] = digest
        Files.write(File.join(partial, 'failed.json'), JSON.generate(record) + "\n", 0o400)
        seal_tree!(partial)
        slot = "failed-#{version}-#{digest[0, 12]}"
        final = File.join(parent, slot)
        if Files.lstat(final)
          begin
            remove_managed_tree!(partial)
          rescue UG::Error
            nil
          end
        else
          File.rename(partial, final)
        end
        partial = nil
        failed = ts['failed'].is_a?(Array) ? ts['failed'] : []
        unless failed.any? { |f| f.is_a?(Hash) && f['slot'] == slot }
          failed << { 'version' => version, 'slot' => slot, 'at' => iso, 'trial_digest' => pending['trial_digest'] }
        end
        ts['failed'] = failed
        remove_trial_dir!(trial_dir) if Files.lstat(trial_dir)
      rescue UG::Error
        remove_managed_tree!(partial) if partial && Files.lstat(partial)
        raise
      rescue SystemCallError => e
        remove_managed_tree!(partial) if partial && Files.lstat(partial)
        raise unsafe!("preserve failed trial work: #{e.message}; the previous pair was not changed")
      end
    end

    def restore_tool_version!(tool, record, pair_slot)
      version = record['version']
      dir = File.join(@root, 'tools', tool)
      fst = Files.lstat(dir)
      raise unsafe!("#{dir} must be a protected tool folder") unless fst && protected_dir?(fst, dir)
      target = File.join(dir, version)
      existing = Files.lstat(target)
      if existing && existing.directory? && !existing.symlink?
        begin
          entries = tool_entries_for(version, tool)
          return if digest_entries(entries) == record['tool_digest']
        rescue UG::Error
          nil
        end
      end
      remove_managed_tree!(target) if Files.lstat(target)
      staged = File.join(dir, ".restore-#{version}-#{Process.pid}-#{rand(1_000_000)}")
      Dir.mkdir(staged, 0o700)
      begin
        copy_tree(File.join(pair_path(pair_slot, tool), 'tool'), record['tool_entries'], staged,
                  file_mode: ->(entry) { entry['mode'] },
                  dir_mode: ->(entry) { entry['mode'] },
                  max_bytes: MAX_TOOL_FILE, error_code: 1)
        staged_entries = tree_entries!(staged, max_bytes: MAX_TOOL_FILE)
        unless content_entries(staged_entries) == content_entries(record['tool_entries'])
          raise snapshot_bad!('snapshot verification: restored tool bytes do not match the protected pair', 77)
        end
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
      ordered = entries.sort_by { |e| [e['path'].split('/').length, e['path']] }
      copy_tree(source_root, ordered, @home,
                rel_paths: rel_paths, reader: :local, writer: :account,
                file_mode: ->(entry) { entry['mode'] },
                dir_mode: ->(entry) { entry['mode'] },
                max_bytes: MAX_FILE, account_target: true, error_code: 1)
      live = walk_home_entries(rel_paths)
      unless digest_entries(live) == digest_entries(canonical)
        raise snapshot_bad!('data mismatch: the restored data does not match the protected pair', 77)
      end
    end
  end
end
